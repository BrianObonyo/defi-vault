"""Quickstart: decode raw Uniswap swap logs, detect a sandwich, and score it.

Run from the repo root:   PYTHONPATH=src python examples/quickstart.py

Written by Brian Obonyo (https://github.com/BrianObonyo).
"""

from sandwich_detector import detect_sandwiches
from sandwich_detector.decode import V2_SWAP_TOPIC, decode_swap_log
from sandwich_detector.validate import score

POOL = "0x" + "aa" * 20
ATTACKER = "0x" + "a1" * 20
BOT = "0x" + "c0" * 20
VICTIM = "0x" + "b2" * 20
ROUTER = "0x68b3465833fb72a70ecdf485e0e4c7bd8665fc45"  # Uniswap SwapRouter02


def pad(n: int) -> str:
    return n.to_bytes(32, "big").hex()


def v2_log(tx_hash, tx_index, a0in=0, a1in=0, a0out=0, a1out=0):
    """A Uniswap V2 Swap log in the shape eth_getLogs returns."""
    zero_topic = "0x" + "00" * 32
    return {
        "address": POOL,
        "topics": [V2_SWAP_TOPIC, zero_topic, zero_topic],
        "data": "0x" + pad(a0in) + pad(a1in) + pad(a0out) + pad(a1out),
        "blockNumber": hex(19_000_000),
        "transactionHash": tx_hash,
        "transactionIndex": hex(tx_index),
        "logIndex": hex(tx_index * 3),
    }


# Logs say what happened on the pool, but not who sent the transaction. That comes from the
# transaction itself (eth_getBlockByNumber with full transactions), so we pair them up here.
events = [
    (v2_log("0xfront", 1, a0in=100, a1out=50), ATTACKER, BOT),  # attacker buys token1
    (v2_log("0xvictim", 2, a0in=200, a1out=90), VICTIM, ROUTER),  # victim buys the same way
    (v2_log("0xback", 3, a1in=50, a0out=108), ATTACKER, BOT),  # attacker sells it back
]
swaps = [decode_swap_log(log).with_tx(tx_from, tx_to) for log, tx_from, tx_to in events]

for found in detect_sandwiches(swaps):
    print(f"sandwich in block {found.block_number} on pool {found.pool[:10]}...")
    print(f"  front {found.front_tx_hash}  back {found.back_tx_hash}  victims {found.victim_tx_hashes}")
    print(f"  attacker spent {found.spent_raw} and gained {found.profit_raw} (token{found.profit_token_index}, before gas)")

# Compare against a reference list of (front, back) transaction hashes you trust.
result = score(detect_sandwiches(swaps), [("0xfront", "0xback")])
print(f"precision={result.precision} recall={result.recall}")
