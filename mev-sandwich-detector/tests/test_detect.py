"""One test per rule of the sandwich definition, plus the edge cases around them.

Written by Brian Obonyo (https://github.com/BrianObonyo).
"""

import pytest
from helpers import (
    ATTACKER, ATTACKER_2, BOT, POOL, POOL_B, ROUTER, VICTIM, VICTIM_2, classic, swap,
)

from sandwich_detector import DetectorConfig, detect_sandwiches

# ---- the textbook case -----------------------------------------------------------------------


def test_classic_sandwich_is_detected_with_correct_numbers():
    [found] = detect_sandwiches(classic())
    assert found.block_number == 100
    assert found.pool == POOL
    assert found.front_tx_hash == "0xtx100_1" and found.back_tx_hash == "0xtx100_3"
    assert found.front_tx_index == 1 and found.back_tx_index == 3
    assert found.victim_tx_hashes == ("0xtx100_2",)
    assert found.attacker == ATTACKER
    assert (found.profit_token_index, found.spent_raw, found.profit_raw) == (0, 100, 8)
    assert found.victim_count == 1


def test_reverse_direction_is_measured_in_token1():
    # Attacker pays token1 first. Mirror image of the classic case.
    swaps = [
        swap(1, ATTACKER, -50, 100),
        swap(2, VICTIM, -90, 200),
        swap(3, ATTACKER, 50, -108),
    ]
    [found] = detect_sandwiches(swaps)
    assert (found.profit_token_index, found.spent_raw, found.profit_raw) == (1, 100, 8)


def test_no_swaps_no_sandwiches():
    assert detect_sandwiches([]) == []


# ---- rule 1: order ---------------------------------------------------------------------------


def test_victim_before_the_front_run_is_not_a_victim():
    swaps = [swap(1, VICTIM, 200, -90), swap(2, ATTACKER, 100, -50), swap(3, ATTACKER, -108, 50)]
    assert detect_sandwiches(swaps) == []


def test_victim_after_the_back_run_is_not_a_victim():
    swaps = [swap(1, ATTACKER, 100, -50), swap(2, ATTACKER, -108, 50), swap(3, VICTIM, 200, -90)]
    assert detect_sandwiches(swaps) == []


def test_front_and_back_in_the_same_transaction_is_not_a_sandwich():
    swaps = [
        swap(1, ATTACKER, 100, -50, log_index=1, tx_hash="0xsame"),
        swap(2, VICTIM, 200, -90),
        swap(1, ATTACKER, -108, 50, log_index=5, tx_hash="0xsame"),
    ]
    assert detect_sandwiches(swaps) == []


# ---- rule 2: same actor ----------------------------------------------------------------------


def test_different_accounts_are_not_the_same_actor():
    swaps = [swap(1, ATTACKER, 100, -50), swap(2, VICTIM, 200, -90), swap(3, ATTACKER_2, -108, 50)]
    assert detect_sandwiches(swaps) == []


def test_same_bot_contract_links_different_sender_accounts():
    swaps = [
        swap(1, ATTACKER, 100, -50, tx_to=BOT),
        swap(2, VICTIM, 200, -90, tx_to=ROUTER),
        swap(3, ATTACKER_2, -108, 50, tx_to=BOT),
    ]
    [found] = detect_sandwiches(swaps)
    assert found.front_tx_hash == "0xtx100_1"


def test_public_router_does_not_link_strangers():
    # Two unrelated accounts both used the same public router. That proves nothing.
    swaps = [
        swap(1, ATTACKER, 100, -50, tx_to=ROUTER),
        swap(2, VICTIM, 200, -90, tx_to=ROUTER),
        swap(3, ATTACKER_2, -108, 50, tx_to=ROUTER),
    ]
    assert detect_sandwiches(swaps) == []


def test_tx_to_matching_can_be_switched_off():
    swaps = [
        swap(1, ATTACKER, 100, -50, tx_to=BOT),
        swap(2, VICTIM, 200, -90),
        swap(3, ATTACKER_2, -108, 50, tx_to=BOT),
    ]
    assert detect_sandwiches(swaps, DetectorConfig(match_on_tx_to=False)) == []


def test_extra_ignored_contracts_can_be_configured_and_are_case_insensitive():
    swaps = [
        swap(1, ATTACKER, 100, -50, tx_to=BOT),
        swap(2, VICTIM, 200, -90),
        swap(3, ATTACKER_2, -108, 50, tx_to=BOT),
    ]
    cfg = DetectorConfig(ignored_tx_to=frozenset({BOT.upper()}))
    assert detect_sandwiches(swaps, cfg) == []


def test_missing_tx_to_never_links_two_swaps():
    swaps = [
        swap(1, ATTACKER, 100, -50, tx_to=None),
        swap(2, VICTIM, 200, -90),
        swap(3, ATTACKER_2, -108, 50, tx_to=None),
    ]
    assert detect_sandwiches(swaps) == []


# ---- rule 3: reversal ------------------------------------------------------------------------


def test_same_direction_front_and_back_is_not_a_reversal():
    swaps = [swap(1, ATTACKER, 100, -50), swap(2, VICTIM, 200, -90), swap(3, ATTACKER, 100, -50)]
    assert detect_sandwiches(swaps) == []


# ---- rule 4: victim --------------------------------------------------------------------------


def test_no_swap_in_between_is_a_plain_round_trip_not_a_sandwich():
    assert detect_sandwiches([swap(1, ATTACKER, 100, -50), swap(2, ATTACKER, -108, 50)]) == []


def test_victim_trading_the_opposite_way_is_not_a_victim():
    swaps = [swap(1, ATTACKER, 100, -50), swap(2, VICTIM, -90, 200), swap(3, ATTACKER, -108, 50)]
    assert detect_sandwiches(swaps) == []


def test_the_attackers_own_other_transaction_is_not_a_victim():
    swaps = [swap(1, ATTACKER, 100, -50), swap(2, ATTACKER, 30, -14), swap(3, ATTACKER, -108, 50)]
    assert detect_sandwiches(swaps) == []


def test_bot_contract_transaction_in_between_is_not_a_victim():
    swaps = [
        swap(1, ATTACKER, 100, -50, tx_to=BOT),
        swap(2, ATTACKER_2, 30, -14, tx_to=BOT),
        swap(3, ATTACKER, -108, 50, tx_to=BOT),
    ]
    assert detect_sandwiches(swaps) == []


def test_all_victims_are_listed_in_order():
    swaps = [
        swap(1, ATTACKER, 100, -50),
        swap(2, VICTIM, 200, -90),
        swap(3, VICTIM_2, 150, -65),
        swap(4, ATTACKER, -108, 50),
    ]
    [found] = detect_sandwiches(swaps)
    assert found.victim_tx_hashes == ("0xtx100_2", "0xtx100_3")


def test_a_victim_with_two_swaps_in_one_transaction_is_listed_once():
    swaps = [
        swap(1, ATTACKER, 100, -50),
        swap(2, VICTIM, 100, -45, log_index=20, tx_hash="0xvv"),
        swap(2, VICTIM, 100, -45, log_index=21, tx_hash="0xvv"),
        swap(3, ATTACKER, -108, 50),
    ]
    [found] = detect_sandwiches(swaps)
    assert found.victim_tx_hashes == ("0xvv",)


# ---- rule 5: round trip (leg tolerance) ------------------------------------------------------


@pytest.mark.parametrize(
    "sold,expected",
    [
        (50, True),  # exactly what was bought
        (54, True),  # 8% over: inside the default 10%
        (55, True),  # exactly 10%: the boundary is inclusive
        (56, False),  # 12% over
        (46, True),  # 8% under
        (45, True),  # exactly -10%
        (44, False),  # 12% under
    ],
)
def test_leg_tolerance_boundaries(sold, expected):
    swaps = [swap(1, ATTACKER, 100, -50), swap(2, VICTIM, 200, -90), swap(3, ATTACKER, -108, sold)]
    assert bool(detect_sandwiches(swaps)) is expected


def test_zero_tolerance_requires_an_exact_match():
    cfg = DetectorConfig(leg_tolerance_bps=0)
    exact = [swap(1, ATTACKER, 100, -50), swap(2, VICTIM, 200, -90), swap(3, ATTACKER, -108, 50)]
    off_by_one = [swap(1, ATTACKER, 100, -50), swap(2, VICTIM, 200, -90), swap(3, ATTACKER, -108, 51)]
    assert len(detect_sandwiches(exact, cfg)) == 1
    assert detect_sandwiches(off_by_one, cfg) == []


def test_negative_tolerance_is_rejected():
    with pytest.raises(ValueError):
        DetectorConfig(leg_tolerance_bps=-1)


# ---- rule 6: profit --------------------------------------------------------------------------


@pytest.mark.parametrize("received,expected", [(108, True), (101, True), (100, False), (95, False)])
def test_only_profitable_round_trips_count(received, expected):
    swaps = [swap(1, ATTACKER, 100, -50), swap(2, VICTIM, 200, -90), swap(3, ATTACKER, -received, 50)]
    assert bool(detect_sandwiches(swaps)) is expected


# ---- unusual swaps and scoping ----------------------------------------------------------------


def test_swaps_without_a_clear_direction_are_ignored():
    # Both amounts positive (or a zero): not a normal one-in-one-out swap.
    swaps = [swap(1, ATTACKER, 100, 50), swap(2, VICTIM, 200, -90), swap(3, ATTACKER, -108, 50)]
    assert detect_sandwiches(swaps) == []
    swaps = [swap(1, ATTACKER, 100, -50), swap(2, VICTIM, 200, 0), swap(3, ATTACKER, -108, 50)]
    assert detect_sandwiches(swaps) == []


def test_front_and_back_on_different_pools_do_not_pair_up():
    swaps = [
        swap(1, ATTACKER, 100, -50, pool=POOL),
        swap(2, VICTIM, 200, -90, pool=POOL),
        swap(3, ATTACKER, -108, 50, pool=POOL_B),
    ]
    assert detect_sandwiches(swaps) == []


def test_a_victim_on_another_pool_does_not_count():
    swaps = [
        swap(1, ATTACKER, 100, -50, pool=POOL),
        swap(2, VICTIM, 200, -90, pool=POOL_B),
        swap(3, ATTACKER, -108, 50, pool=POOL),
    ]
    assert detect_sandwiches(swaps) == []


def test_same_positions_in_a_different_block_do_not_pair_up():
    swaps = [
        swap(1, ATTACKER, 100, -50, block=100),
        swap(2, VICTIM, 200, -90, block=100),
        swap(3, ATTACKER, -108, 50, block=101),
    ]
    assert detect_sandwiches(swaps) == []


def test_addresses_are_compared_case_insensitively():
    swaps = [
        swap(1, ATTACKER.upper(), 100, -50),
        swap(2, VICTIM, 200, -90),
        swap(3, ATTACKER.lower(), -108, 50),
    ]
    assert len(detect_sandwiches(swaps)) == 1


def test_huge_amounts_are_exact():
    big = 10**30
    swaps = [
        swap(1, ATTACKER, 100 * big, -50 * big),
        swap(2, VICTIM, 200 * big, -90 * big),
        swap(3, ATTACKER, -108 * big, 50 * big),
    ]
    [found] = detect_sandwiches(swaps)
    assert found.profit_raw == 8 * big


# ---- several sandwiches and picking the right back-run ----------------------------------------


def test_nearest_valid_back_run_is_chosen():
    swaps = [
        swap(1, ATTACKER, 100, -50),
        swap(2, VICTIM, 200, -90),
        swap(3, ATTACKER, -108, 50),
        swap(4, VICTIM_2, 200, -90),
        swap(5, ATTACKER, -110, 50),
    ]
    [found] = detect_sandwiches(swaps)
    assert found.back_tx_hash == "0xtx100_3"


def test_a_transaction_is_never_used_in_two_sandwiches():
    # front1, front2 (same direction), victim, back. Only one sandwich can be formed.
    swaps = [
        swap(1, ATTACKER, 100, -50),
        swap(2, ATTACKER, 100, -50),
        swap(3, VICTIM, 200, -90),
        swap(4, ATTACKER, -108, 50),
    ]
    [found] = detect_sandwiches(swaps)
    assert found.front_tx_hash == "0xtx100_1" and found.back_tx_hash == "0xtx100_4"


def test_two_independent_attackers_in_one_block_are_both_found():
    swaps = [
        swap(1, ATTACKER, 100, -50),
        swap(2, ATTACKER_2, 100, -50),
        swap(3, VICTIM, 200, -90),
        swap(4, ATTACKER_2, -108, 50),
        swap(5, ATTACKER, -108, 50),
    ]
    found = detect_sandwiches(swaps)
    assert {(s.front_tx_hash, s.back_tx_hash) for s in found} == {
        ("0xtx100_1", "0xtx100_5"),
        ("0xtx100_2", "0xtx100_4"),
    }


def test_results_are_sorted_by_block_then_position_regardless_of_input_order():
    later = [swap(i, ATTACKER, a, b, block=200) for i, (a, b) in zip((1, 3), ((100, -50), (-108, 50)))]
    later.insert(1, swap(2, VICTIM, 200, -90, block=200))
    earlier = classic()
    found = detect_sandwiches(later + earlier)
    assert [s.block_number for s in found] == [100, 200]


def test_input_can_be_a_generator():
    assert len(detect_sandwiches(s for s in classic())) == 1


# ---- the "same actor" test is applied to BOTH the front-run and the back-run -------------------
# These two tests exist because deleting either half of that check survived the first round of
# mutation testing: they only differ when the front and back use different bot contracts.

BOT_2 = "0x" + "c9" * 20


def test_a_swap_through_only_the_front_runs_contract_is_the_attackers_not_a_victim():
    swaps = [
        swap(1, ATTACKER, 100, -50, tx_to=BOT),  # front: bot 1
        swap(2, VICTIM, 200, -90, tx_to=BOT),  # someone else's account, but the SAME bot contract
        swap(3, ATTACKER, -108, 50, tx_to=BOT_2),  # back: same sender, a different bot contract
    ]
    assert detect_sandwiches(swaps) == []


def test_a_swap_through_only_the_back_runs_contract_is_the_attackers_not_a_victim():
    swaps = [
        swap(1, ATTACKER, 100, -50, tx_to=BOT),  # front: bot 1
        swap(2, VICTIM, 200, -90, tx_to=BOT_2),  # same bot contract as the BACK-run only
        swap(3, ATTACKER, -108, 50, tx_to=BOT_2),  # back: same sender, a different bot contract
    ]
    assert detect_sandwiches(swaps) == []


def test_a_real_victim_is_unaffected_by_attackers_using_two_bot_contracts():
    swaps = [
        swap(1, ATTACKER, 100, -50, tx_to=BOT),
        swap(2, VICTIM, 200, -90, tx_to=ROUTER),  # shares neither bot contract
        swap(3, ATTACKER, -108, 50, tx_to=BOT_2),
    ]
    [found] = detect_sandwiches(swaps)
    assert found.victim_tx_hashes == ("0xtx100_2",)
