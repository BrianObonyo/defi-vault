# sandwich-detector

Finds **sandwich attacks** on Uniswap V2 and V3 pools from on-chain swap events.

A sandwich is when an attacker trades just before and just after a victim's trade on the same pool, profiting from the price the victim's own trade moved. This library takes swap data and reports where that happened, who did it, who was hurt, and how much the attacker made.

Author: [Brian Obonyo](https://github.com/BrianObonyo)

## Status

**Phase 1 of 5: the detection core. It is not yet validated on real chain data.**

- Built and tested: decoding of V2 and V3 swap logs, the detection rules, and the scoring code that measures accuracy.
- **Not done:** fetching live data, storage, an API, a dashboard, and above all running the detector against a labelled real-world reference. No precision or recall figure exists yet, and I won't quote one until it has been measured.

See [`docs/DESIGN.md`](docs/DESIGN.md) for the rules, the reasoning, the known failure modes, and the validation plan.

## What counts as a sandwich

For one pool in one block, a front swap and a back swap by the same actor, with another account's same-direction swap in between, where the attacker's round trip closes (sells back about what it bought) and ends with a profit. The six rules are in the design notes.

## Quick start

Python 3.12 (the version I tested on). The core uses only the standard library.

```bash
git clone https://github.com/BrianObonyo/mev-sandwich-detector
cd mev-sandwich-detector
pip install -e ".[dev]"
pytest
PYTHONPATH=src python examples/quickstart.py
```

The quickstart decodes three raw swap logs, finds the sandwich, and scores it:

```
sandwich in block 19000000 on pool 0xaaaaaaaa...
  front 0xfront  back 0xback  victims ('0xvictim',)
  attacker spent 100 and gained 8 (token0, before gas)
precision=1.0 recall=1.0
```

```python
from sandwich_detector import detect_sandwiches, DetectorConfig
from sandwich_detector.decode import decode_swap_log
from sandwich_detector.validate import score

swaps = [decode_swap_log(log).with_tx(tx_from, tx_to) for log, tx_from, tx_to in events]
sandwiches = detect_sandwiches(swaps)                       # defaults
sandwiches = detect_sandwiches(swaps, DetectorConfig(leg_tolerance_bps=500))  # tighter round trip
print(score(sandwiches, reference_pairs))                   # precision and recall
```

**Before running on real data:** add the public routers you care about to `DetectorConfig.ignored_tx_to`. The default list holds only three addresses I confirmed from Uniswap's docs. An unlisted router can cause false positives (see the design notes).

## How it is tested

85 tests across four kinds, run with `pytest`:

- **Decoder tests:** both event signatures are recomputed with a real Keccak-256 and compared with the hard-coded constants; V2 netting, V3 two's-complement signed amounts, a most-negative value, and every kind of malformed or reorged log.
- **One test per rule,** with the edge cases at the boundaries (the leg tolerance is tested at exactly 10%, just inside, and just outside).
- **Property tests** (Hypothesis): random blocks with sandwiches *planted* among noise, some valid and some deliberately broken, checked against an independent expectation. Results must not depend on input order, and no transaction may appear in two sandwiches.
- **Mutation checks:** I deliberately broke the code 26 ways (each rule removed or inverted, boundaries flipped, wrong constants, signed read as unsigned). The first round caught 23. The three survivors were: two real gaps, which I fixed with new tests, and one *equivalent mutant* (a change with no observable effect on consistent data), which I've left alone and documented here. I did not re-run the full set of 26 after adding the last tests; I re-ran only the three survivors.

One of the findings is worth knowing about: my first property tests passed, but measuring them showed random inputs produced **zero** sandwiches in 2,000 examples, so they were checking rules against empty results. They now plant sandwiches, and a guard test fails if the generator ever stops producing them.

## Structure

```
src/sandwich_detector/
  models.py     Swap and Sandwich data types
  decode.py     raw V2/V3 logs -> Swap data
  detect.py     the detection rules
  validate.py   precision and recall against a labelled reference
tests/          decoder, per-rule, property and scoring tests
examples/       a runnable quickstart
docs/DESIGN.md  rules, reasoning, failure modes, validation plan
```

## Roadmap

- [x] Phase 1: decoder, detector, scoring, tests
- [ ] Phase 2: ingestion over JSON-RPC (logs and transactions), reorg handling, storage
- [ ] Phase 3: API over stored results (FastAPI)
- [ ] Phase 4: dashboard (Next.js)
- [ ] Phase 5: validation on real labelled data, with the first honest accuracy numbers

## License

Apache License 2.0. Add the `LICENSE` file from GitHub's license picker when you create the repo.
