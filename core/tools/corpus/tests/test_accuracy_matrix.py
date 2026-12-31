from hashlib import sha256
import json
from pathlib import Path
import subprocess

import pytest

from corpus import accuracy_matrix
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


def test_ablation_matrix_runs_and_reuses_all_pairs(tmp_path, monkeypatch):
    calls = []

    def evaluate(args, *, check, stdout, stderr):
        assert stdout == subprocess.DEVNULL and stderr == subprocess.PIPE
        assert check and args[:2] == [tmp_path / "lingxi", "eval"]

        def arg(flag):
            return args[args.index(flag) + 1]

        scheme, source = arg("--scheme"), Path(arg("--set"))
        assert ("--domain" in args) == arg("--report-json").name.startswith("both-")
        canonical = scheme not in ("quanpin", "xiaohe")
        assert ("--canonical-keys" in args) == ("--readings" in args) == canonical
        if canonical:
            assert source.name == "hand-200.tsv"
            assert Path(arg("--readings")).name == "hand-200.readings.json"
        calls.append(arg("--report-json"))
        row = dict(data_row=1, physical_line=2, reference="云", hypothesis="云", typed_keys="yun",
                   status="evaluated", exact=True, matched=1, ref_chars=1, reason=None)
        totals = dict(evaluated=1, skipped=0, exact=1, matched=1, ref_chars=1)
        result = dict(schema_version=1, scheme=scheme, set=str(source), set_sha256="b" * 64, learning_mode="none",
                      engine_config={}, dict=str(arg("--dict")), domain=str(arg("--domain")) if "--domain" in args else None,
                      passes=[dict(kind="eval", cases=[row], totals=totals)])
        calls[-1].write_text(json.dumps(result))

    monkeypatch.setattr(subprocess, "run", evaluate)
    results = accuracy_matrix.ablation(tmp_path, lingxi=tmp_path / "lingxi", corpus=tmp_path)
    assert len(results) == len(set(calls)) == len(calls) == 96
    assert results == accuracy_matrix.ablation(tmp_path)
    assert len(calls) == 96
    with pytest.raises(FileExistsError):
        accuracy_matrix.ablation(tmp_path, lingxi=tmp_path / "lingxi", corpus=tmp_path)
    # Mislabel all four reports identically. Pairwise hashes alone cannot catch it.
    for path in calls[:4]:
        report = json.loads(path.read_text())
        report["set"] = "heldout-wiki.tsv"
        path.write_text(json.dumps(report))
    with pytest.raises(ValueError, match="dataset"):
        accuracy_matrix.ablation(tmp_path)
    calls[0].unlink()
    with pytest.raises(FileNotFoundError):
        accuracy_matrix.ablation(tmp_path)


@pytest.mark.parametrize("key", ["dict", "domain"])
def test_ablation_rejects_misplaced_group_report(tmp_path, key):
    group = tmp_path / "name"
    report = group / "eval/both-hand-quanpin.json"
    report.parent.mkdir(parents=True)
    value = {"set": "hand-200.tsv", "scheme": "quanpin", "dict": str(group / "out/base.lx"),
             "domain": str(group / "out/domain.lx")}
    value[key] = str(tmp_path / "control/out" / Path(value[key]).name)
    report.write_text(json.dumps(value))
    with pytest.raises(ValueError, match="dictionary path"):
        accuracy_matrix._eval_report(tmp_path, "name", "both", "hand", "quanpin", None, None)
