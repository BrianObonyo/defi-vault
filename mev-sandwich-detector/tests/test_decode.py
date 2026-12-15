"""Tests for turning raw logs into Swap data. Written by Brian Obonyo (https://github.com/BrianObonyo)."""

import pytest
from helpers import ATTACKER, BOT, POOL, ROUTER, VICTIM, v2_log, v3_log

from sandwich_detector.decode import (
    V2_SWAP_TOPIC,
    V3_SWAP_TOPIC,
    DecodeError,
    decode_swap_log,
    is_swap_log,
)
from sandwich_detector.detect import detect_sandwiches

# ---- the two hard-coded constants ------------------------------------------------------------


def _keccak(text: str) -> str:
    from Crypto.Hash import keccak  # pycryptodome: a real Keccak-256 (hashlib's sha3 is NOT the same)

    k = keccak.new(digest_bits=256)
    k.update(text.encode())
    return "0x" + k.hexdigest()


def test_keccak_helper_is_really_keccak_not_sha3():
    # The well-known Keccak-256 of the empty string. SHA3-256 gives a different value.
    assert _keccak("") == "0xc5d2460186f7233c927e7db2dcc703c0e500b653ca82273b7bfad8045d85a470"


def test_v2_topic_matches_the_event_signature():
    assert V2_SWAP_TOPIC == _keccak("Swap(address,uint256,uint256,uint256,uint256,address)")


def test_v3_topic_matches_the_event_signature():
    assert V3_SWAP_TOPIC == _keccak("Swap(address,address,int256,int256,uint160,uint128,int24)")


# ---- V2 --------------------------------------------------------------------------------------


def test_v2_swap_paying_token0_for_token1():
    raw = decode_swap_log(v2_log(a0in=1_000, a1out=900))
    assert (raw.amount0, raw.amount1, raw.protocol) == (1_000, -900, "v2")


def test_v2_swap_paying_token1_for_token0():
    raw = decode_swap_log(v2_log(a1in=500, a0out=450))
    assert (raw.amount0, raw.amount1) == (-450, 500)


def test_v2_flash_swap_is_netted_per_token():
    # Both in and out on token0: only the net flow matters.
    raw = decode_swap_log(v2_log(a0in=1_000, a0out=300, a1out=50))
    assert (raw.amount0, raw.amount1) == (700, -50)


def test_v2_handles_amounts_larger_than_64_bits():
    big = 10**30
    raw = decode_swap_log(v2_log(a0in=big, a1out=big // 2))
    assert (raw.amount0, raw.amount1) == (big, -(big // 2))


# ---- V3 --------------------------------------------------------------------------------------


def test_v3_signed_amounts_are_read_as_twos_complement():
    raw = decode_swap_log(v3_log(amount0=1_000, amount1=-2_000))
    assert (raw.amount0, raw.amount1, raw.protocol) == (1_000, -2_000, "v3")


def test_v3_reverse_direction():
    raw = decode_swap_log(v3_log(amount0=-7, amount1=9))
    assert (raw.amount0, raw.amount1) == (-7, 9)


def test_v3_most_negative_value_survives():
    raw = decode_swap_log(v3_log(amount0=-(2**255), amount1=1))
    assert raw.amount0 == -(2**255)


# ---- common fields ---------------------------------------------------------------------------


def test_position_fields_are_parsed_from_hex_and_addresses_lowercased():
    log = v2_log(a0in=1, a1out=1, block=19_000_000, tx_index=37, log_index=212,
                 tx_hash="0xABCDEF", pool="0x" + "AB" * 20)
    raw = decode_swap_log(log)
    assert (raw.block_number, raw.tx_index, raw.log_index) == (19_000_000, 37, 212)
    assert raw.tx_hash == "0xabcdef"
    assert raw.pool == "0x" + "ab" * 20


def test_with_tx_attaches_sender_and_target():
    swap = decode_swap_log(v2_log(a0in=1, a1out=1)).with_tx(ATTACKER.upper(), BOT)
    assert swap.tx_from == ATTACKER and swap.tx_to == BOT


def test_is_swap_log():
    assert is_swap_log(v2_log(a0in=1, a1out=1))
    assert is_swap_log(v3_log(amount0=1, amount1=-1))
    assert not is_swap_log({"topics": ["0x" + "11" * 32]})
    assert not is_swap_log({"topics": []})
    assert not is_swap_log({})


# ---- malformed input -------------------------------------------------------------------------


def test_removed_logs_are_rejected():
    log = v2_log(a0in=1, a1out=1)
    log["removed"] = True
    with pytest.raises(DecodeError, match="reorg"):
        decode_swap_log(log)


def test_unknown_event_is_rejected():
    with pytest.raises(DecodeError, match="not a supported"):
        decode_swap_log({"topics": ["0x" + "11" * 32], "data": "0x"})


def test_log_without_topics_is_rejected():
    with pytest.raises(DecodeError, match="no topics"):
        decode_swap_log({"topics": [], "data": "0x"})


@pytest.mark.parametrize("builder", [v2_log, v3_log])
def test_wrong_topic_count_is_rejected(builder):
    log = builder()
    log["topics"] = log["topics"][:2]
    with pytest.raises(DecodeError, match="3 topics"):
        decode_swap_log(log)


@pytest.mark.parametrize("builder,words", [(v2_log, 3), (v3_log, 4)])
def test_wrong_data_length_is_rejected(builder, words):
    log = builder()
    log["data"] = "0x" + "00" * 32 * words
    with pytest.raises(DecodeError, match="words of data"):
        decode_swap_log(log)


def test_non_hex_data_is_rejected():
    log = v2_log()
    log["data"] = "0xzz"
    with pytest.raises(DecodeError, match="not hex"):
        decode_swap_log(log)


def test_bad_block_number_is_rejected():
    log = v2_log()
    log["blockNumber"] = "not-a-number"
    with pytest.raises(DecodeError, match="blockNumber"):
        decode_swap_log(log)


# ---- end to end: raw logs in, a detected sandwich out -----------------------------------------


def test_v2_logs_to_detected_sandwich():
    logs = [
        (v2_log(a0in=100, a1out=50, tx_index=1, log_index=1, tx_hash="0xf"), ATTACKER, BOT),
        (v2_log(a0in=200, a1out=90, tx_index=2, log_index=2, tx_hash="0xv"), VICTIM, ROUTER),
        (v2_log(a1in=50, a0out=108, tx_index=3, log_index=3, tx_hash="0xb"), ATTACKER, BOT),
    ]
    swaps = [decode_swap_log(log).with_tx(tx_from, tx_to) for log, tx_from, tx_to in logs]
    [found] = detect_sandwiches(swaps)
    assert (found.front_tx_hash, found.back_tx_hash) == ("0xf", "0xb")
    assert found.victim_tx_hashes == ("0xv",)
    assert (found.profit_token_index, found.profit_raw) == (0, 8)


def test_v3_logs_to_detected_sandwich():
    logs = [
        (v3_log(amount0=100, amount1=-50, tx_index=1, log_index=1, tx_hash="0xf"), ATTACKER, BOT),
        (v3_log(amount0=200, amount1=-90, tx_index=2, log_index=2, tx_hash="0xv"), VICTIM, ROUTER),
        (v3_log(amount0=-108, amount1=50, tx_index=3, log_index=3, tx_hash="0xb"), ATTACKER, BOT),
    ]
    swaps = [decode_swap_log(log).with_tx(tx_from, tx_to) for log, tx_from, tx_to in logs]
    [found] = detect_sandwiches(swaps)
    assert found.profit_raw == 8 and found.victim_count == 1 and found.pool == POOL
