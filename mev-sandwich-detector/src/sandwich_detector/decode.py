"""Turns raw Ethereum logs into normalised `Swap` data.

Handles the Swap events of Uniswap V2 pairs and Uniswap V3 pools. Input is a log in the shape
returned by the JSON-RPC method `eth_getLogs`: a dict with `address`, `topics`, `data`,
`blockNumber`, `transactionHash`, `transactionIndex` and `logIndex` (numbers as hex strings).

Event definitions:
  V2: Swap(address indexed sender, uint256 amount0In, uint256 amount1In,
           uint256 amount0Out, uint256 amount1Out, address indexed to)
  V3: Swap(address indexed sender, address indexed recipient, int256 amount0, int256 amount1,
           uint160 sqrtPriceX96, uint128 liquidity, int24 tick)

Written by Brian Obonyo (https://github.com/BrianObonyo).
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Any, Mapping

from .models import Swap

# keccak256 of the event signatures above. The test suite recomputes both with a real Keccak-256
# implementation, so a typo here fails a test.
V2_SWAP_TOPIC = "0xd78ad95fa46c994b6551d0da85fc275fe613ce37657fb8d5e3d130840159d822"
V3_SWAP_TOPIC = "0xc42079f94a6350d7e6235f29174924f928cc2ac818eb64fed8004e115fbcca67"

_WORD = 32  # bytes per ABI word


class DecodeError(ValueError):
    """The log is not a well-formed Swap event of a supported protocol."""


@dataclass(frozen=True, slots=True)
class RawSwap:
    """A decoded swap that is missing who sent the transaction (logs don't carry that)."""

    block_number: int
    tx_index: int
    log_index: int
    tx_hash: str
    pool: str
    amount0: int
    amount1: int
    protocol: str

    def with_tx(self, tx_from: str, tx_to: str | None) -> Swap:
        """Add the transaction's sender and target, which come from the transaction itself."""
        return Swap(
            block_number=self.block_number,
            tx_index=self.tx_index,
            log_index=self.log_index,
            tx_hash=self.tx_hash,
            pool=self.pool,
            tx_from=tx_from,
            tx_to=tx_to,
            amount0=self.amount0,
            amount1=self.amount1,
            protocol=self.protocol,
        )


def _hex_to_int(value: Any, field: str) -> int:
    if isinstance(value, int):
        return value
    try:
        return int(value, 16)
    except (TypeError, ValueError) as exc:
        raise DecodeError(f"bad {field}: {value!r}") from exc


def _data_words(data: str, count: int) -> list[bytes]:
    try:
        raw = bytes.fromhex(data[2:] if data.startswith("0x") else data)
    except (ValueError, AttributeError) as exc:
        raise DecodeError(f"data is not hex: {data!r}") from exc
    if len(raw) != count * _WORD:
        raise DecodeError(f"expected {count} words of data, got {len(raw)} bytes")
    return [raw[i * _WORD : (i + 1) * _WORD] for i in range(count)]


def _unsigned(word: bytes) -> int:
    return int.from_bytes(word, "big", signed=False)


def _signed(word: bytes) -> int:
    # ABI-encoded negative numbers are two's complement over the full 256 bits.
    return int.from_bytes(word, "big", signed=True)


def is_swap_log(log: Mapping[str, Any]) -> bool:
    """True if this log is a V2 or V3 Swap event."""
    topics = log.get("topics") or []
    return bool(topics) and topics[0].lower() in (V2_SWAP_TOPIC, V3_SWAP_TOPIC)


def decode_swap_log(log: Mapping[str, Any]) -> RawSwap:
    """Decode one V2 or V3 Swap log. Raises DecodeError for anything else or anything malformed."""
    if log.get("removed"):
        # The node is telling us this log was undone by a chain reorganisation.
        raise DecodeError("log was removed by a reorg")

    topics = log.get("topics") or []
    if not topics:
        raise DecodeError("log has no topics")
    topic0 = topics[0].lower()

    if topic0 == V2_SWAP_TOPIC:
        if len(topics) != 3:
            raise DecodeError(f"V2 Swap should have 3 topics, got {len(topics)}")
        a0_in, a1_in, a0_out, a1_out = (_unsigned(w) for w in _data_words(log["data"], 4))
        # Net flow from the pool's side. Flash swaps can have both in and out on one token.
        amount0, amount1, protocol = a0_in - a0_out, a1_in - a1_out, "v2"
    elif topic0 == V3_SWAP_TOPIC:
        if len(topics) != 3:
            raise DecodeError(f"V3 Swap should have 3 topics, got {len(topics)}")
        words = _data_words(log["data"], 5)  # amount0, amount1, sqrtPriceX96, liquidity, tick
        amount0, amount1, protocol = _signed(words[0]), _signed(words[1]), "v3"
    else:
        raise DecodeError(f"not a supported Swap event: {topics[0]}")

    return RawSwap(
        block_number=_hex_to_int(log["blockNumber"], "blockNumber"),
        tx_index=_hex_to_int(log["transactionIndex"], "transactionIndex"),
        log_index=_hex_to_int(log["logIndex"], "logIndex"),
        tx_hash=str(log["transactionHash"]).lower(),
        pool=str(log["address"]).lower(),
        amount0=amount0,
        amount1=amount1,
        protocol=protocol,
    )
