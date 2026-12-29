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


@pytest.mark.parametrize("split", ["development", "acceptance"])
@pytest.mark.parametrize(
    "change", [{}, {"text": "Ａ"}, {"source_group": "alias", "text": "B"}]
)
def test_freeze_rejects_document_duplicates_and_conflicting_sources(split, change):
    first = sample("a", split, text="A")
    with pytest.raises(ValueError):
        freeze([first, dict(first, id="b", **change)], 20261229)


def test_freeze_keeps_distinct_examples_from_one_document():
    first = sample("a", "acceptance", text="行", syllables=["xing"])
    rows = [
        first,
        dict(first, id="b", syllables=["hang"]),
        dict(first, id="c", text="型"),
    ]
    result = freeze(rows[::-1], 20261229)
    assert result == freeze(rows, 20261229)
    assert [(r["id"], r["data_row"], r["cluster_id"]) for r in result["samples"]] == [
        ("a", 1, "a"),
        ("b", 2, "a"),
        ("c", 3, "a"),
    ]
