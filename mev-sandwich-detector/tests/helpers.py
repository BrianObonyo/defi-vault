"""Builders shared by the tests. Written by Brian Obonyo (https://github.com/BrianObonyo)."""

from sandwich_detector.models import Swap

POOL = "0x" + "aa" * 20
POOL_B = "0x" + "bb" * 20
ATTACKER = "0x" + "a1" * 20
ATTACKER_2 = "0x" + "a2" * 20
VICTIM = "0x" + "b2" * 20
VICTIM_2 = "0x" + "b3" * 20
BOT = "0x" + "c0" * 20  # an attacker's own bot contract
ROUTER = "0xe592427a0aece92de3edee1f18e0157c05861564"  # Uniswap V3 SwapRouter (public)


def swap(
    tx_index,
    tx_from,
    amount0,
    amount1,
    *,
    pool=POOL,
    tx_to=None,
    block=100,
    log_index=None,
    tx_hash=None,
    protocol="v2",
):
    """One swap. Positive amounts flowed INTO the pool, negative amounts flowed OUT."""
    return Swap(
        block_number=block,
        tx_index=tx_index,
        log_index=tx_index * 10 if log_index is None else log_index,
        tx_hash=tx_hash or f"0xtx{block}_{tx_index}",
        pool=pool,
        tx_from=tx_from,
        tx_to=tx_to,
        amount0=amount0,
        amount1=amount1,
        protocol=protocol,
    )


def classic():
    """A textbook sandwich. The attacker pays 100 of token0 for 50 of token1, the victim buys
    the same way and pushes the price up, then the attacker sells the 50 token1 back for 108
    token0. Profit: 8 token0. The attacker's token1 round trip matches exactly (50 in, 50 out)."""
    return [
        swap(1, ATTACKER, 100, -50),
        swap(2, VICTIM, 200, -90),
        swap(3, ATTACKER, -108, 50),
    ]


# ---- raw log builders, shaped like the output of eth_getLogs ----------------------------------


def _word(n: int) -> str:
    return n.to_bytes(32, "big").hex()


def _sword(n: int) -> str:
    return (n % 2**256).to_bytes(32, "big").hex()  # two's complement over 256 bits


def _addr_topic(address: str) -> str:
    return "0x" + "00" * 12 + address[2:].lower()


def v2_log(*, a0in=0, a1in=0, a0out=0, a1out=0, block=100, tx_index=0, log_index=0,
           tx_hash="0xabc", pool=POOL, sender=ROUTER, to=VICTIM):
    from sandwich_detector.decode import V2_SWAP_TOPIC

    return {
        "address": pool,
        "topics": [V2_SWAP_TOPIC, _addr_topic(sender), _addr_topic(to)],
        "data": "0x" + _word(a0in) + _word(a1in) + _word(a0out) + _word(a1out),
        "blockNumber": hex(block),
        "transactionHash": tx_hash,
        "transactionIndex": hex(tx_index),
        "logIndex": hex(log_index),
        "removed": False,
    }


def v3_log(*, amount0=0, amount1=0, block=100, tx_index=0, log_index=0, tx_hash="0xabc",
           pool=POOL, sender=ROUTER, recipient=VICTIM, sqrt_price=2**96, liquidity=10**18, tick=0):
    from sandwich_detector.decode import V3_SWAP_TOPIC

    return {
        "address": pool,
        "topics": [V3_SWAP_TOPIC, _addr_topic(sender), _addr_topic(recipient)],
        "data": "0x" + _sword(amount0) + _sword(amount1) + _word(sqrt_price)
        + _word(liquidity) + _sword(tick),
        "blockNumber": hex(block),
        "transactionHash": tx_hash,
        "transactionIndex": hex(tx_index),
        "logIndex": hex(log_index),
        "removed": False,
    }
