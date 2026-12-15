"""Tests for the accuracy counting. Written by Brian Obonyo (https://github.com/BrianObonyo)."""

import pytest
from helpers import ATTACKER, VICTIM, swap

from sandwich_detector import detect_sandwiches
from sandwich_detector.validate import Score, score


def _two_sandwiches():
    swaps = [
        swap(1, ATTACKER, 100, -50, block=100), swap(2, VICTIM, 200, -90, block=100),
        swap(3, ATTACKER, -108, 50, block=100),
        swap(1, ATTACKER, 100, -50, block=101), swap(2, VICTIM, 200, -90, block=101),
        swap(3, ATTACKER, -108, 50, block=101),
    ]
    return detect_sandwiches(swaps)


def test_perfect_match():
    s = score(_two_sandwiches(), [("0xtx100_1", "0xtx100_3"), ("0xtx101_1", "0xtx101_3")])
    assert s == Score(2, 0, 0)
    assert s.precision == 1.0 and s.recall == 1.0


def test_false_positive_lowers_precision():
    s = score(_two_sandwiches(), [("0xtx100_1", "0xtx100_3")])
    assert (s.true_positives, s.false_positives, s.false_negatives) == (1, 1, 0)
    assert s.precision == 0.5 and s.recall == 1.0


def test_false_negative_lowers_recall():
    labelled = [("0xtx100_1", "0xtx100_3"), ("0xtx101_1", "0xtx101_3"), ("0xother1", "0xother2")]
    s = score(_two_sandwiches(), labelled)
    assert (s.true_positives, s.false_positives, s.false_negatives) == (2, 0, 1)
    assert s.precision == 1.0 and s.recall == pytest.approx(2 / 3)


def test_hashes_are_compared_case_insensitively():
    s = score(_two_sandwiches(), [("0xTX100_1", "0xTX100_3"), ("0xtx101_1", "0xTX101_3")])
    assert s == Score(2, 0, 0)


def test_pair_mode_needs_both_transactions_to_match():
    s = score(_two_sandwiches(), [("0xtx100_1", "0xwrong")], mode="pair")
    assert (s.true_positives, s.false_positives, s.false_negatives) == (0, 2, 1)


def test_overlap_mode_accepts_a_partial_match():
    s = score(_two_sandwiches(), [("0xtx100_1", "0xwrong")], mode="overlap")
    assert (s.true_positives, s.false_positives, s.false_negatives) == (1, 1, 0)


def test_empty_detection_has_no_precision():
    s = score([], [("0xa", "0xb")])
    assert s.precision is None and s.recall == 0.0


def test_empty_reference_has_no_recall():
    s = score(_two_sandwiches(), [])
    assert s.recall is None and s.precision == 0.0


def test_unknown_mode_is_rejected():
    with pytest.raises(ValueError):
        score([], [], mode="fuzzy")
