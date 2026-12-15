# Design notes

Written by Brian Obonyo (https://github.com/BrianObonyo).

This document explains what the detector decides, why, and where it is likely to be wrong. The detector is a **heuristic**. Its accuracy has not been measured on real chain data yet, and nothing here claims otherwise.

## 1. What is a sandwich?

On a constant-product pool, a large buy raises the price. An attacker who sees a victim's pending buy can trade right before it (**front-run**), let the victim's trade push the price up, then trade the other way right after (**back-run**) and keep the difference.

Within one pool and one block, the detector reports a sandwich when all six rules hold:

| # | Rule | Why |
|---|---|---|
| 1 | **Order.** Front is in an earlier transaction than every victim, every victim is earlier than back. | The attack depends on the victim executing between the two. |
| 2 | **Same actor.** Front and back share a sender, or share a bot contract that is not a public router. | A sandwich is one party's strategy. |
| 3 | **Reversal.** Front and back trade in opposite directions. | Buy then sell (or sell then buy) is what captures the price move. |
| 4 | **Victim.** At least one swap in between, by someone else, in the same direction as front. | The front-run is what worsens the victim's price. |
| 5 | **Round trip.** The back-run sells about what the front-run bought (default within 10%). | A sandwich closes its position. A one-sided trade is something else. |
| 6 | **Profit.** The attacker ends with more of the starting token than it spent. | Raw units, before gas. |

Each transaction is used in at most one sandwich per pool, and for a given front-run the nearest valid back-run wins.

## 2. Data model

Swaps are normalised so Uniswap V2 and V3 look identical. Amounts are signed from the **pool's** side: positive means tokens flowed into the pool (the trader paid), negative means out (the trader received). V2 reports four unsigned amounts, so they are netted per token. V3 already reports two signed amounts.

The detector never needs token addresses or decimals, only direction and size. That keeps it independent of any token list.

Logs do not say who sent the transaction. `tx_from` and `tx_to` come from the transaction itself and are attached after decoding.

## 3. Choices worth questioning

- **Actor matching on `tx_to`.** Attackers often rotate sender accounts but call the same bot contract, so a shared `tx_to` is useful evidence. But two strangers can both call the same public router, which proves nothing, so known routers are excluded. The default list holds only the three router addresses I confirmed from Uniswap's published Ethereum deployments (V3 SwapRouter, SwapRouter02, and the original Universal Router). **It is incomplete.** The V2 router, newer Universal Router versions and aggregators are not listed. Before running on real data, check each on Etherscan and add it through `DetectorConfig.ignored_tx_to`. An unlisted public router can cause false positives.
- **The 10% leg tolerance.** A guess. Bots usually sell exactly what they bought, so the true value is probably tighter, but fee-on-transfer tokens and partial fills loosen it. It should be set from labelled data.
- **Profit in raw token units, before gas.** Converting to USD needs a price source and a decision about which price to use. That is deliberately left out of the core. A sandwich that profits less than its gas cost is still reported.
- **Same-direction victims only.** A victim trading the other way is not hurt by the front-run.

## 4. Known failure modes

False positives (reported but not really a sandwich):
- An arbitrage bot that trades the same pool before and after an unrelated user, with no intent to target them. Rules 1 to 6 describe the shape, not the intent.
- A market maker rebalancing around user flow.
- Two unrelated accounts linked by an unlisted public router (see above).

False negatives (a real sandwich that is missed):
- Attacks that span several pools or hops, such as front-running on one pool and unwinding on another.
- Attacks split across accounts and contracts that share nothing the detector can see.
- Victims in a different transaction ordering than the logs imply (for example, bundled transactions that reorder log positions).
- Heavily tax or fee-on-transfer tokens, where the round trip does not match within tolerance.
- Uniswap V3 pools where concentrated liquidity or just-in-time liquidity changes the economics.
- Protocols other than Uniswap V2 and V3.

## 5. How accuracy should be measured

Counting detections says nothing about correctness. The plan:

1. Obtain a **labelled reference** of sandwiches from a source independent of this code, as `(front_tx_hash, back_tx_hash)` pairs, covering a range of blocks. I have not chosen one yet.
2. Run the detector on the same blocks and compare with `validate.score`, in both `pair` and `overlap` modes.
3. Report **precision and recall separately**, split by protocol (V2 vs V3), with confidence intervals. Do not report a single "accuracy" number.
4. Read a sample of false positives and false negatives by hand. The numbers say how often it is wrong. The samples say why.
5. Tune `leg_tolerance_bps` and the router list on one block range, and measure on a different one, so the tuning is not graded on its own data.

The reference list is also imperfect. Disagreements need investigating, not assuming the reference is right.

## 6. Roadmap

| Phase | What | Status |
|---|---|---|
| 1 | Decoder, detector, validation scoring, tests | Done |
| 2 | Ingestion: fetch logs and transactions over JSON-RPC, handle reorgs and rate limits, store to a database | Not started |
| 3 | API (FastAPI) over the stored results | Not started |
| 4 | Dashboard (Next.js) | Not started |
| 5 | Validation on real labelled data, and the first honest accuracy numbers | Not started |

Phase 2 and 5 need network access to a node and to a labelled dataset.

### Ingestion sketch (phase 2)

- `eth_getLogs` filtered on the two Swap topics returns every V2 and V3 swap in a block range. Each log carries the transaction index and log index.
- `eth_getBlockByNumber` with full transactions gives `from` and `to` for each transaction hash.
- Logs flagged `removed` are reorg casualties and must be dropped, which the decoder already enforces by raising.
- Store raw decoded swaps and detections separately, so detections can be recomputed when the rules change without refetching the chain.
