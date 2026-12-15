"""Plain data types shared by the decoder, the detector and (later) storage and the API.

Written by Brian Obonyo (https://github.com/BrianObonyo).
"""

from __future__ import annotations

from dataclasses import dataclass


@dataclass(frozen=True, slots=True)
class Swap:
    """One swap on one pool, normalised so V2 and V3 look the same.

    Amounts are signed and seen from the POOL's side:
      positive = tokens flowed INTO the pool (the trader paid this token),
      negative = tokens flowed OUT of the pool (the trader received this token).
    A normal swap has one positive and one negative amount.

    Which token is "token0" and which is "token1" is the pool's own ordering. The detector
    never needs the token addresses, only the direction and the sizes.
    """

    block_number: int
    tx_index: int  # position of the transaction inside its block
    log_index: int  # position of the event inside its block
    tx_hash: str
    pool: str
    tx_from: str  # the account that sent the transaction
    tx_to: str | None  # the contract it called (a router or an attacker's bot contract)
    amount0: int
    amount1: int
    protocol: str = "v2"  # "v2" or "v3"

    def __post_init__(self) -> None:
        # Addresses are compared as lowercase strings, so normalise once here.
        object.__setattr__(self, "pool", self.pool.lower())
        object.__setattr__(self, "tx_from", self.tx_from.lower())
        if self.tx_to is not None:
            object.__setattr__(self, "tx_to", self.tx_to.lower())


@dataclass(frozen=True, slots=True)
class Sandwich:
    """A detected sandwich: a front-run and a back-run around one or more victim swaps."""

    block_number: int
    pool: str
    front_tx_hash: str
    back_tx_hash: str
    front_tx_index: int
    back_tx_index: int
    victim_tx_hashes: tuple[str, ...]
    attacker: str  # tx_from of the front-run
    profit_token_index: int  # 0 or 1: which of the pool's tokens the profit is measured in
    spent_raw: int  # raw units of that token the attacker paid in the front-run
    profit_raw: int  # raw units of that token gained, BEFORE gas (always > 0)

    @property
    def victim_count(self) -> int:
        return len(self.victim_tx_hashes)
