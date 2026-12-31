import hashlib
import json
import sys

import pytest

from corpus import candidate_quality as quality


def row(index, hit=False):
    return dict(data_row=index, reference="星", typed_keys="xing", status="evaluated",
                reason=None, exact=hit, matched=int(hit), ref_chars=1)


def report(scheme, rows):
    return {"schema_version": 1, "learning_mode": "none", "scheme": scheme,
            "passes": [{"kind": "eval", "cases": rows}]}


def test_cluster_is_unit_of_inference():
    assert quality.sign_flip([1] * 6, seed=42) == 1 / 64
    assert quality.sign_flip([6], seed=42) == 1 / 2
    assert quality.sign_flip([0], seed=42) == 1


def test_pairing_and_layout_identity():
    rows = {1: {"cluster_id": "a", "bucket": "exact"}, 2: {"cluster_id": "a", "bucket": "exact"}}
    left, right = [row(1), row(2, True)], [row(1, True), row(2, True)]
    for scheme in ("quanpin", "abc"):
        result = quality.compare(report(scheme, left), report(scheme, right[::-1]), rows, seed=42)
        assert result["scheme"] == scheme
        bucket = result["buckets"]["exact"]
        assert bucket["wins"] == 1 and bucket["losses"] == 0
        assert bucket["baseline_rate"] == 0.5 and bucket["candidate_rate"] == 1
        assert bucket["delta_ci95"] == [0.5, 0.5]
        assert bucket["clusters"] == 1
    with pytest.raises(ValueError, match="scheme"):
        quality.compare(report("quanpin", left), report("abc", right), rows, seed=42)
    for bad, message in (([right[0], right[0]], "duplicate"), ([right[0]], "rows"),
                         ([dict(right[0], typed_keys="xin"), right[1]], "identity")):
        with pytest.raises(ValueError, match=message):
            quality.compare(report("quanpin", left), report("quanpin", bad), rows, seed=42)


def test_frozen_manifest_rejects_stale_reports_after_set_replacement(tmp_path, monkeypatch, capsys):
    path = tmp_path / "set.tsv"
    original = "星\txing\txk\n".encode()
    replacement = "醒\txing\txk\n".encode()
    path.write_bytes(replacement)

    pair = report("quanpin", [row(1, True)])
    pair["set"] = str(path)
    pair["set_sha256"] = hashlib.sha256(original).hexdigest()
    left, right, manifest = (tmp_path / name for name in ("left.json", "right.json", "manifest.json"))
    left.write_text(json.dumps(pair))
    right.write_text(json.dumps(pair))
    frozen = {
        "source_set_id": "synthetic",
        "set_sha256": hashlib.sha256(replacement).hexdigest(),
        "rows": [{"data_row": 1, "bucket": "exact", "cluster_id": "source-1"}],
    }
    manifest.write_text(json.dumps(frozen))
    monkeypatch.setattr(sys, "argv", ["candidate_quality", str(left), str(right), str(manifest), "--seed", "1"])

    with pytest.raises(SystemExit) as error:
        quality.main()
    assert error.value.code == 2
    assert "report set digest" in capsys.readouterr().err

    pair["set_sha256"] = frozen["set_sha256"]
    pair["passes"][0]["cases"][0]["reference"] = "醒"
    left.write_text(json.dumps(pair))
    right.write_text(json.dumps(pair))
    path.unlink()
    quality.main()
    assert json.loads(capsys.readouterr().out)["source_set_id"] == "synthetic"


def test_aux_unavailable_and_no_code_control_are_not_scored():
    rows = {i: {"cluster_id": str(i), "bucket": "auxiliary", "auxiliary_code": code}
            for i, code in ((1, "s"), (2, "s"), (3, None))}
    cases = [dict(row(1), diagnostics={"auxiliary": {"status": "missing_resource", "code": "s", "target_rank": None}}),
             dict(row(2), diagnostics={"auxiliary": {"status": "filtered", "code": "s", "target_rank": 1}}),
             row(3)]
    result = quality.compare(report("quanpin", cases), report("quanpin", cases), rows, seed=42, metric="auxiliary")
    assert result["buckets"]["auxiliary"]["rows"] == 1
    assert result["excluded"] == 2
    changed = dict(cases[0], diagnostics=cases[1]["diagnostics"])
    with pytest.raises(ValueError, match="eligibility"):
        quality.compare(report("quanpin", cases), report("quanpin", [changed, *cases[1:]]), rows, seed=42, metric="auxiliary")


def test_freeze_mapping_pairs_rows_by_source_group():
    from corpus.accuracy_matrix import freeze

    samples = [dict(id=key, source_group="shared", split="acceptance", bucket="phrase",
                    document_sha256=hashlib.sha256(key.encode()).hexdigest(), reported=False,
                    text=text, syllables=["xing"]) for key, text in [("b", "醒"), ("a", "星")]]
    frozen = freeze(samples, 42)
    mapping = {item["data_row"]: item for item in frozen["samples"]}
    left = [row(1), dict(row(2), reference="醒")]
    right = [dict(item, exact=True, matched=1) for item in reversed(left)]
    result = quality.compare(report("quanpin", left), report("quanpin", right), mapping,
                             seed=frozen["seed"])
    bucket = result["buckets"]["phrase"]
    assert (bucket["rows"], bucket["clusters"], bucket["one_sided_p"]) == (2, 1, 0.5)


def cold_example(hits):
    rows = [dict(row(i, hit), physical_line=i + 2, hypothesis="星" if hit else "心")
            for i, hit in enumerate(hits, 1)]
    rows.append(dict(row(len(rows) + 1), physical_line=len(rows) + 3, status="skipped",
                     reason="max_keys", exact=None, matched=None, hypothesis=None))
    value = report("quanpin", rows)
    value.update(set_sha256="a" * 64, engine_config={})
    value["passes"][0]["totals"] = dict(evaluated=len(hits), skipped=1, exact=sum(hits),
                                       matched=sum(hits), ref_chars=len(hits))
    return value


def test_ablation_net_changes_and_private_regression_lines():
    before = cold_example([True, False, False])
    after = cold_example([False, True, True])
    delta = quality.ablation_delta(before, after)
    assert (delta["wins"], delta["losses"], delta["delta_top1"]) == (2, 1, 1)
    assert (delta["positive"], delta["negative"], delta["delta_chars"]) == (2, 1, 1)
    assert delta["changed"] == 3 and delta["skipped"] == 1
    assert [r["line"] for r in delta["regressions"]] == [3]
    assert not any(word in json.dumps(delta, ensure_ascii=False) for word in ("星", "心", "xing"))


@pytest.mark.parametrize("key", ["physical_line", "typed_keys", "reason", "engine_config",
                                  "set_sha256", "totals"])
def test_ablation_rejects_unpaired_or_inconsistent_reports(key):
    before, after = cold_example([False]), cold_example([True])
    if key == "totals":
        after["passes"][0]["totals"]["exact"] = 0
    elif key in after:
        after[key] = None
    else:
        after["passes"][0]["cases"][-1][key] = None
    with pytest.raises(ValueError):
        quality.ablation_delta(before, after)


def test_ablation_includes_character_regressions_when_both_outputs_are_wrong():
    before, after = cold_example([False]), cold_example([False])
    for report, output, matched in [(before, "星月", 1), (after, "心月", 0)]:
        evaluation = report["passes"][0]
        evaluation["cases"][0].update(reference="星云", typed_keys="xingyun", hypothesis=output,
                                      ref_chars=2, matched=matched)
        evaluation["totals"].update(ref_chars=2, matched=matched)
    delta = quality.ablation_delta(before, after)
    assert delta["delta_top1"] == 0 and delta["delta_chars"] == -1
    assert delta["regressions"] == [dict(data_row=1, line=3, chars=2, before=1, after=0,
                                         delta_top1=0, delta_chars=-1)]
