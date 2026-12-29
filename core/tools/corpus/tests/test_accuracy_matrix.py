from hashlib import sha256
import json

import pytest

from corpus.accuracy_matrix import freeze


def sample(name, usage, **changes):
    return {
        "id": name,
        "source_group": name,
        "split": usage,
        "bucket": "phrase",
        "document_sha256": sha256(name.encode()).hexdigest(),
        "reported": False,
        "text": name,
        "syllables": ["yi"],
        **changes,
    }


@pytest.mark.parametrize(
    "conflict",
    [
        {"source_group": "first"},  # a transcription with its own document hash
        {"document_sha256": sha256(b"first").hexdigest()},
        {"text": "first"},
        {"reported": True},
    ],
)
def test_freeze_rejects_source_overlap(conflict):
    overlapping_rows = [
        sample("first", "development"),
        sample("second", "acceptance", **conflict),
    ]
    with pytest.raises(ValueError):
        freeze(overlapping_rows, 20261229)


def test_freeze_is_stable_and_tracks_inputs_without_exporting_text():
    rows = [sample("a", "development", text="一"), sample("b", "acceptance", text="乙")]
    manifest = freeze(rows, 20261229)
    assert manifest == freeze(rows[::-1], 20261229)
    assert "乙" not in json.dumps(manifest, ensure_ascii=False)
    assert set(manifest["scripts"]) == {"accuracy_matrix.py", "candidate_quality.py"}
    assert len(manifest["sha256"]) == 64
    rows[1]["syllables"] = ["er"]
    assert freeze(rows, 20261229)["sha256"] != manifest["sha256"]


def test_freeze_counts_each_scheme_and_dictionary_without_backfilling():
    manifest = freeze([sample("a", "development", reported=True)], 20261229)
    assert len(manifest["matrix"]) == 8 * 2 * 3
    assert all(cell["acceptance"] == 0 for cell in manifest["matrix"])
    assert sum(cell["development"] for cell in manifest["matrix"]) == 16
    assert all(cell["development"] == 0 for cell in freeze([], 1)["matrix"])


@pytest.mark.parametrize(
    "change",
    [
        {"id": "a"},
        {"source_group": ""},
        {"document_sha256": ""},
        {"bucket": "other"},
        {"reported": "false"},
        {"split": "unknown"},
    ],
)
def test_freeze_rejects_ambiguous_metadata(change):
    with pytest.raises(ValueError):
        freeze([sample("a", "development"), sample("b", "development", **change)], 1)
