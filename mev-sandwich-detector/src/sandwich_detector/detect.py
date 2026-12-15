"""Sandwich-attack detection.

WHAT COUNTS AS A SANDWICH
For one pool in one block, a sandwich is a FRONT swap and a BACK swap by the same actor with at
least one VICTIM swap in between:

  1. Order:      front is in an earlier transaction than every victim, and every victim is in an
                 earlier transaction than back.
  2. Same actor: front and back come from the same account (`tx_from`), or from the same bot
                 contract (`tx_to`) when that contract is not a public router.
  3. Reversal:   front and back trade in opposite directions on the pool: the actor buys one
                 token in front and sells it back behind.
  4. Victim:     a victim is a swap by someone else, in the SAME direction as front, so the
                 front-run pushes the price against the victim.
  5. Round trip: the actor sells back roughly the amount it bought. The two legs of the
                 other token must match within `leg_tolerance_bps`.
  6. Profit:     the actor ends with more of the token it started with than it spent. Measured in
                 raw token units, BEFORE gas.

This is a heuristic, not a proof. It can flag an arbitrage bot that happened to trade around
someone else, and it misses sandwiches that span several pools or use several unrelated
accounts. docs/DESIGN.md lists the known failure modes. Its accuracy has to be measured against
labelled data, which is what validate.py is for.

Written by Brian Obonyo (https://github.com/BrianObonyo).
"""

from __future__ import annotations

from collections import defaultdict
from dataclasses import dataclass
from typing import Iterable

from .models import Sandwich, Swap

# Public routers that many unrelated users call. Matching two transactions on "same tx_to" would
# wrongly link strangers who both used the same router, so these are excluded from that rule.
# Verified against Uniswap's published Ethereum mainnet deployments. The V2 router, newer
# Universal Router versions and aggregators are NOT listed: check each on Etherscan and add it
# through `DetectorConfig.ignored_tx_to` before running on real data.
DEFAULT_IGNORED_TX_TO = frozenset(
    {
        "0xe592427a0aece92de3edee1f18e0157c05861564",  # Uniswap V3 SwapRouter
        "0x68b3465833fb72a70ecdf485e0e4c7bd8665fc45",  # Uniswap SwapRouter02
        "0x3fc91a3afd70395cd496c647d5a6cc9d4b2b7fad",  # Uniswap Universal Router (original)
    }
)

_BPS = 10_000


@dataclass(frozen=True)
class DetectorConfig:
    """Tunable parameters. The defaults are a starting point to be tuned against labelled data."""

    ignored_tx_to: frozenset[str] = DEFAULT_IGNORED_TX_TO
    match_on_tx_to: bool = True
    # How far the back-run's sold amount may differ from the front-run's bought amount, in basis
    # points of the bought amount (1000 = 10%).
    leg_tolerance_bps: int = 1_000

    def __post_init__(self) -> None:
        object.__setattr__(self, "ignored_tx_to", frozenset(a.lower() for a in self.ignored_tx_to))
        if self.leg_tolerance_bps < 0:
            raise ValueError("leg_tolerance_bps must not be negative")


def _same_actor(a: Swap, b: Swap, cfg: DetectorConfig) -> bool:
    """Rule 2: do these two swaps come from the same actor?"""
    if a.tx_from == b.tx_from:
        return True
    return (
        cfg.match_on_tx_to
        and a.tx_to is not None
        and a.tx_to == b.tx_to
        and a.tx_to not in cfg.ignored_tx_to
    )


def _direction(swap: Swap) -> int:
    """+1 if the trader paid token0 and received token1, -1 for the reverse, 0 if neither.

    A swap that does not have exactly one token in and one out (a flash swap, a zero amount)
    has no clear direction, and is never used as a front, back or victim.
    """
    if swap.amount0 > 0 and swap.amount1 < 0:
        return 1
    if swap.amount1 > 0 and swap.amount0 < 0:
        return -1
    return 0


def _evaluate(
    front: Swap, back: Swap, between: list[Swap], cfg: DetectorConfig
) -> Sandwich | None:
    """Check rules 3 to 6 for one candidate pair. Rules 1 and 2 are checked by the caller."""
    direction = _direction(front)
    if direction == 0 or _direction(back) != -direction:  # rule 3: opposite directions
        return None

    # Rule 4: victims are other people trading the same way as the front-run.
    victims: list[Swap] = []
    seen: set[str] = set()
    for swap in between:
        if (
            _direction(swap) == direction
            and not _same_actor(front, swap, cfg)
            and not _same_actor(back, swap, cfg)
            and swap.tx_hash not in seen
        ):
            seen.add(swap.tx_hash)
            victims.append(swap)
    if not victims:
        return None

    # Measure the round trip in the token the actor started with ("quote").
    if direction == 1:  # paid token0, bought token1, then sold token1 for token0
        quote_index = 0
        spent, received = front.amount0, -back.amount0
        bought, sold = -front.amount1, back.amount1
    else:  # paid token1, bought token0, then sold token0 for token1
        quote_index = 1
        spent, received = front.amount1, -back.amount1
        bought, sold = -front.amount0, back.amount0

    profit = received - spent
    if profit <= 0:  # rule 6
        return None
    if abs(sold - bought) * _BPS > bought * cfg.leg_tolerance_bps:  # rule 5
        return None

    return Sandwich(
        block_number=front.block_number,
        pool=front.pool,
        front_tx_hash=front.tx_hash,
        back_tx_hash=back.tx_hash,
        front_tx_index=front.tx_index,
        back_tx_index=back.tx_index,
        victim_tx_hashes=tuple(v.tx_hash for v in victims),
        attacker=front.tx_from,
        profit_token_index=quote_index,
        spent_raw=spent,
        profit_raw=profit,
    )


def detect_sandwiches(
    swaps: Iterable[Swap], config: DetectorConfig | None = None
) -> list[Sandwich]:
    """Find sandwiches in a collection of swaps.

    The input can be in any order and can span many blocks and pools. The result is sorted by
    block and position, and does not depend on the order of the input.

    Each transaction is used in at most one sandwich per pool. For a given front-run, the
    NEAREST later swap that completes a valid sandwich is chosen.
    """
    cfg = config or DetectorConfig()

    groups: dict[tuple[int, str], list[Swap]] = defaultdict(list)
    for swap in swaps:
        groups[(swap.block_number, swap.pool)].append(swap)

    found: list[Sandwich] = []
    for group in groups.values():
        group.sort(key=lambda s: (s.tx_index, s.log_index, s.tx_hash))
        used: set[str] = set()

        for i, front in enumerate(group):
            if front.tx_hash in used:
                continue
            for j in range(i + 1, len(group)):
                back = group[j]
                if back.tx_index <= front.tx_index:  # rule 1: must be a LATER transaction
                    continue
                if back.tx_hash in used:
                    continue
                if not _same_actor(front, back, cfg):  # rule 2
                    continue
                between = [s for s in group[i + 1 : j] if front.tx_index < s.tx_index < back.tx_index]
                sandwich = _evaluate(front, back, between, cfg)
                if sandwich is not None:
                    found.append(sandwich)
                    used.update((front.tx_hash, back.tx_hash))
                    break

    found.sort(key=lambda s: (s.block_number, s.front_tx_index, s.pool, s.front_tx_hash))
    return found
