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
