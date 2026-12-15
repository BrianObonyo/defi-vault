"""Randomised property tests.

Hypothesis builds random blocks: a layer of random "noise" swaps plus up to three PLANTED sandwiches
with random parameters. Some plants are valid and some are deliberately broken (unprofitable, off
the leg tolerance, or with no same-direction victim). The detector is then checked against what each
plant is expected to be, computed here from the plant's own numbers.

A first version of these tests used only random noise. It passed, but a measurement showed that
random amounts produced ZERO sandwiches in 2,000 examples, so the tests were checking rules against
empty results. Planting is the fix, and `test_the_generator_really_produces_sandwiches` guards
against the problem coming back.

Written by Brian Obonyo (https://github.com/BrianObonyo).
"""

from hypothesis import HealthCheck, find, given, settings
from hypothesis import strategies as st

from sandwich_detector import detect_sandwiches
from sandwich_detector.models import Swap

SENDERS = ["0x" + f"{i:02x}" * 20 for i in range(1, 5)]
TARGETS = [None, "0x" + "c0" * 20, "0x" + "c1" * 20, "0xe592427a0aece92de3edee1f18e0157c05861564"]
POOLS = ["0x" + "aa" * 20, "0x" + "bb" * 20]
AMOUNT = st.integers(min_value=-1_000, max_value=1_000)

# These mirror the detector's default tolerance (10%). If the default ever changes, update here.
TOLERANCE_BPS = 1_000
PROFILE = settings(max_examples=300, deadline=None, suppress_health_check=[HealthCheck.too_slow])


@st.composite
def noise_swaps(draw, unique_senders=False):
    """Random swaps spread over a few transactions. Each transaction has one sender and target."""
    n_tx = draw(st.integers(min_value=1, max_value=8))
    txs = []
    for index in range(n_tx):
        sender = (
            "0x" + f"{0xE0 + index:02x}" * 20 if unique_senders else draw(st.sampled_from(SENDERS))
        )
        target = None if unique_senders else draw(st.sampled_from(TARGETS))
        txs.append((index, sender, target))

    swaps = []
    for log_index in range(draw(st.integers(min_value=0, max_value=14))):
        index, sender, target = draw(st.sampled_from(txs))
        swaps.append(
            Swap(
                block_number=1, tx_index=index, log_index=log_index, tx_hash=f"0xtx{index}",
                pool=draw(st.sampled_from(POOLS)), tx_from=sender, tx_to=target,
                amount0=draw(AMOUNT), amount1=draw(AMOUNT),
            )
        )
    return swaps


def _swap(idx, tx_index, sender, direction, amount_in, amount_out, name, pool):
    """direction +1: the trader pays token0 and receives token1. -1: the reverse."""
    amount0, amount1 = (amount_in, -amount_out) if direction == 1 else (-amount_out, amount_in)
    return Swap(
        block_number=1, tx_index=tx_index, log_index=tx_index, tx_hash=f"0xp{idx}_{name}",
        pool=pool, tx_from=sender, tx_to=None, amount0=amount0, amount1=amount1,
    )


@st.composite
def planted(draw, idx):
    """One sandwich-shaped group on its own pool with its own accounts, valid or deliberately not."""
    attacker = "0x" + f"{0xD0 + idx:02x}" * 20
    pool = "0x" + f"{0x70 + idx:02x}" * 20
    direction = draw(st.sampled_from([1, -1]))

    spent = draw(st.integers(10, 1_000))
    bought = draw(st.integers(10, 1_000))
    received = max(1, spent + draw(st.integers(-20, 60)))  # often a loss
    sold = max(1, bought + draw(st.integers(-(bought // 4), bought // 4)))  # often off tolerance
    victim_directions = draw(st.lists(st.sampled_from([1, -1]), min_size=0, max_size=3))

    base = 100 * (idx + 1)
    swaps = [_swap(idx, base, attacker, direction, spent, bought, "front", pool)]
    for k, victim_direction in enumerate(victim_directions):
        sender = "0x" + f"{0x80 + idx * 5 + k:02x}" * 20
        swaps.append(
            _swap(idx, base + 1 + k, sender, victim_direction, 50 + k, 30 + k, f"victim{k}", pool)
        )
    back_index = base + 1 + len(victim_directions)
    swaps.append(_swap(idx, back_index, attacker, -direction, sold, received, "back", pool))

    same_direction_victims = [
        f"0xp{idx}_victim{k}" for k, d in enumerate(victim_directions) if d == direction
    ]
    # The expectation, written out independently of the detector's code.
    valid = (
        received - spent > 0
        and abs(sold - bought) * 10_000 <= bought * TOLERANCE_BPS
        and len(same_direction_victims) > 0
    )
    return {
        "idx": idx, "swaps": swaps, "valid": valid, "attacker": attacker, "pool": pool,
        "profit": received - spent, "spent": spent, "quote_index": 0 if direction == 1 else 1,
        "victims": tuple(same_direction_victims),
        "front": f"0xp{idx}_front", "back": f"0xp{idx}_back",
    }


@st.composite
def mixed_blocks(draw, max_planted=3):
    noise = draw(noise_swaps())
    specs = [draw(planted(i)) for i in range(draw(st.integers(0, max_planted)))]
    return noise + [s for spec in specs for s in spec["swaps"]], specs


# ---- the planted sandwiches are found exactly when they are valid -----------------------------


@PROFILE
@given(block=mixed_blocks(), data=st.data())
def test_planted_sandwiches_are_found_exactly_when_valid(block, data):
    swaps, specs = block
    found = detect_sandwiches(data.draw(st.permutations(swaps)))  # input order must not matter
    by_front = {f.front_tx_hash: f for f in found}

    for spec in specs:
        if not spec["valid"]:
            assert spec["front"] not in by_front, f"false positive on plant {spec['idx']}"
            continue
        assert spec["front"] in by_front, f"missed a valid plant {spec['idx']}"
        got = by_front[spec["front"]]
        assert got.back_tx_hash == spec["back"]
        assert got.pool == spec["pool"] and got.attacker == spec["attacker"]
        assert got.profit_raw == spec["profit"] and got.spent_raw == spec["spent"]
        assert got.profit_token_index == spec["quote_index"]
        assert got.victim_tx_hashes == spec["victims"]


# ---- properties of the output, for any input --------------------------------------------------


@PROFILE
@given(block=mixed_blocks(), data=st.data())
def test_result_does_not_depend_on_input_order(block, data):
    swaps, _ = block
    assert detect_sandwiches(data.draw(st.permutations(swaps))) == detect_sandwiches(swaps)


@PROFILE
@given(block=mixed_blocks())
def test_every_detection_satisfies_the_definition(block):
    swaps, _ = block
    by_tx = {s.tx_hash: s for s in swaps}
    for found in detect_sandwiches(swaps):
        assert found.profit_raw > 0 and found.spent_raw > 0
        assert found.victim_count >= 1
        assert found.front_tx_hash != found.back_tx_hash
        for victim_hash in found.victim_tx_hashes:
            # Rule 1: strictly between front and back. And a victim is someone else.
            assert found.front_tx_index < by_tx[victim_hash].tx_index < found.back_tx_index
            assert by_tx[victim_hash].tx_from != found.attacker
        assert found.attacker == by_tx[found.front_tx_hash].tx_from


@PROFILE
@given(block=mixed_blocks())
def test_no_transaction_is_used_in_two_sandwiches_on_the_same_pool(block):
    swaps, _ = block
    seen = set()
    for found in detect_sandwiches(swaps):
        for tx_hash in (found.front_tx_hash, found.back_tx_hash):
            assert (found.pool, tx_hash) not in seen
            seen.add((found.pool, tx_hash))


@PROFILE
@given(swaps=noise_swaps(unique_senders=True))
def test_with_no_repeat_actors_there_can_be_no_sandwich(swaps):
    # Every transaction has its own sender and no shared contract, so nobody can be both the
    # front-runner and the back-runner.
    assert detect_sandwiches(swaps) == []


# ---- guard against vacuous tests --------------------------------------------------------------


def test_the_generator_really_produces_sandwiches():
    """If the random inputs stop producing detections, the properties above prove nothing."""
    find(mixed_blocks(), lambda b: any(s["valid"] for s in b[1]), settings=settings(max_examples=500))
    find(mixed_blocks(), lambda b: any(s["valid"] and len(s["victims"]) > 1 for s in b[1]),
         settings=settings(max_examples=2_000))
    find(mixed_blocks(), lambda b: any(not s["valid"] for s in b[1]), settings=settings(max_examples=500))
    find(mixed_blocks(), lambda b: sum(s["valid"] for s in b[1]) >= 2, settings=settings(max_examples=3_000))
