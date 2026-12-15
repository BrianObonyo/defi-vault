"""Measures detector accuracy against a labelled reference list.

The detector is a heuristic, so its precision and recall have to be MEASURED on real data, not
assumed. This module does the counting. It needs a list of sandwiches from a source you trust
(for example a public MEV dataset), given as (front_tx_hash, back_tx_hash) pairs.

Two matching modes:
  "pair"    a detection is correct only if BOTH of its transactions match a labelled pair.
  "overlap" a detection is correct if ANY of its transactions appears in the labelled data. More
            forgiving: useful when the reference and the detector disagree about which of the
            attacker's transactions is the "front".

Written by Brian Obonyo (https://github.com/BrianObonyo).
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Iterable

from .models import Sandwich


@dataclass(frozen=True)
class Score:
    true_positives: int
    false_positives: int
    false_negatives: int

    @property
    def precision(self) -> float | None:
        """Of everything detected, the share that was real. None if nothing was detected."""
        total = self.true_positives + self.false_positives
        return self.true_positives / total if total else None

    @property
    def recall(self) -> float | None:
        """Of everything real, the share that was found. None if the reference is empty."""
        total = self.true_positives + self.false_negatives
        return self.true_positives / total if total else None


def score(
    detected: Iterable[Sandwich],
    labelled: Iterable[tuple[str, str]],
    mode: str = "pair",
) -> Score:
    """Compare detections with a labelled list of (front_tx_hash, back_tx_hash) pairs."""
    if mode not in ("pair", "overlap"):
        raise ValueError("mode must be 'pair' or 'overlap'")

    detected = list(detected)
    labelled_pairs = {(f.lower(), b.lower()) for f, b in labelled}

    if mode == "pair":
        detected_pairs = {(d.front_tx_hash.lower(), d.back_tx_hash.lower()) for d in detected}
        tp = len(detected_pairs & labelled_pairs)
        return Score(tp, len(detected_pairs) - tp, len(labelled_pairs) - tp)

    labelled_txs = {tx for pair in labelled_pairs for tx in pair}
    detected_txs = {tx.lower() for d in detected for tx in (d.front_tx_hash, d.back_tx_hash)}
    tp = sum(1 for d in detected if {d.front_tx_hash.lower(), d.back_tx_hash.lower()} & labelled_txs)
    fp = len(detected) - tp
    fn = sum(1 for pair in labelled_pairs if not (set(pair) & detected_txs))
    return Score(tp, fp, fn)
