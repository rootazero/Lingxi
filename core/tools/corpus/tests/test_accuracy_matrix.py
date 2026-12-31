from functools import cache
from hashlib import sha256
import json
from pathlib import Path
import subprocess
import sys

import pytest

from lx_build import LX_BUILD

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


def require_lx_build():
    if not LX_BUILD.is_file():
        pytest.fail(
            f"Missing {LX_BUILD}. Run from repository root: "
            "bash apple/Scripts/cargo-guarded.sh cargo build --locked -p lx-build"
        )
    return LX_BUILD


@cache
def tables():
    return accuracy_matrix.syllable_tables(require_lx_build())


def dictionary_file(path):
    return dict(path=str(path), sha256=sha256(path.read_bytes()).hexdigest())


def evaluation(scheme, dictionary, rows, hits, dataset):
    cases = [
        dict(
            data_row=i,
            physical_line=i,
            reference=r["text"],
            hypothesis=r["text"] if hit else "乙",
            # All seven double-pinyin layouts encode guo as go and yi as yi.
            typed_keys=("guo" if scheme == "quanpin" else "go") if r["text"] == "果" else "yi",
            canonical_keys=dict(quanpin="".join(r["syllables"]), xiaohe="go" if r["text"] == "果" else "yi"),
            status="evaluated",
            reason=None,
            exact=hit,
            matched=int(hit),
            ref_chars=1,
        )
        for i, (r, hit) in enumerate(zip(rows, hits), 1)
    ]
    totals = dict(evaluated=len(rows), skipped=0, exact=sum(hits), matched=sum(hits), ref_chars=len(rows))
    return dict(
        schema_version=1,
        scheme=scheme,
        dict=__file__,
        domain=accuracy_matrix.__file__ if dictionary == "base+domain" else None,
        domain_bytes=Path(accuracy_matrix.__file__).stat().st_size if dictionary == "base+domain" else None,
        set=dataset,
        set_sha256=sha256(dataset.encode()).hexdigest(),
        engine_config={"scheme": scheme},
        learning_mode="none",
        passes=[dict(kind="eval", cases=cases, totals=totals)],
    )


def gate_fixture(buckets=accuracy_matrix.BUCKETS):
    texts = {"homophone": "一衣医依伊", "name": "宜怡仪沂果", "phrase": "译意艺易义"}
    rows = [
        sample(f"{bucket}-{i}", "acceptance", bucket=bucket, text=text, syllables=["guo" if text == "果" else "yi"])
        for bucket in sorted(buckets)
        for i, text in enumerate(texts[bucket])
    ]
    manifest = freeze(rows, 42)

    def side(improved):
        reports = {}
        for scheme in accuracy_matrix.SCHEMES:
            reports[scheme] = {}
            for dictionary in accuracy_matrix.DICTIONARIES:
                reports[scheme][dictionary] = {
                    "acceptance": evaluation(
                        scheme, dictionary, rows, [improved or r["bucket"] == "homophone" for r in rows], "acceptance"
                    ),
                    "focus": [
                        dict(
                            case=case,
                            mode=mode,
                            scheme=scheme,
                            dictionary=dictionary,
                            initial_rank=2,
                            retyped_rank=2,
                            retype_matches=True,
                            selected_rank=2,
                            commit_match=True,
                        )
                        for case in ("time_word", "adverb", "mentor", "taoist")
                        for mode in ("cold", "you", "notify", "learned")
                    ],
                    "wiki": evaluation(scheme, dictionary, rows[:1], [True], "heldout-wiki.tsv"),
                    "lccc": evaluation(scheme, dictionary, rows[:1], [True], "heldout-lccc.tsv"),
                }
        return dict(
            dictionaries=dict(base=dictionary_file(Path(__file__)), domain=dictionary_file(Path(accuracy_matrix.__file__))),
            manifest_sha256=manifest["sha256"],
            scripts=manifest["scripts"],
            rows=rows,
            reports=reports,
            performance=[dict(engine_p99_ms=5, key_p95_ms=5, visible_p95_ms=20) for _ in range(3)],
        )

    return side(False), side(True), manifest


def test_missing_bucket_cannot_pass():
    baseline, candidate, manifest = gate_fixture(("name", "homophone"))
    report = accuracy_matrix.assess(baseline, candidate, manifest, tables())
    assert not report["eligible"]
    assert any("phrase" in reason for reason in report["reasons"])


def test_one_scheme_regression_blocks_default():
    baseline, candidate, manifest = gate_fixture()
    candidate["reports"]["abc"]["base"]["wiki"] = evaluation(
        "abc", "base", candidate["rows"][:1], [False], "heldout-wiki.tsv"
    )
    report = accuracy_matrix.assess(baseline, candidate, manifest, tables())
    assert not report["eligible"]
    assert any("abc/base/wiki" in reason for reason in report["reasons"])


def test_all_buckets_paired_and_significant_can_pass():
    report = accuracy_matrix.assess(*gate_fixture(), tables())
    assert report["eligible"] and not report["reasons"]
    assert len(report["matrix"]) == 16
    for cell in report["matrix"]:
        for name in ("name", "phrase"):
            bucket = cell["buckets"][name]
            assert (bucket["baseline_exact"], bucket["candidate_exact"], bucket["rows"]) == (0, 5, 5)
            assert bucket["one_sided_p"] == 1 / 32
        assert cell["buckets"]["homophone"]["regressions"] == []
    assert "一" not in json.dumps(report, ensure_ascii=False)


@pytest.mark.parametrize(
    "fault",
    [
        "missing",
        "pair",
        "digest",
        "script",
        "sample",
        "mean",
        "rounds",
        "latency",
        "protection",
        "insufficient",
        "excluded",
        "wrong_dict",
        "wrong_set",
        "rank",
        "commit",
        "missing_focus",
    ],
)
def test_incomplete_or_unsafe_evidence_blocks_default(fault):
    baseline, candidate, manifest = gate_fixture()
    cell = candidate["reports"]["abc"]["base"]
    cases = cell["acceptance"]["passes"][0]["cases"]
    if fault == "missing":
        del cell["acceptance"]
    elif fault == "pair":
        cases[0]["typed_keys"] = "er"
    elif fault == "digest":
        candidate["manifest_sha256"] = "0" * 64
    elif fault == "script":
        candidate["scripts"] = {}
    elif fault == "sample":
        for side in (baseline, candidate):
            row = side["reports"]["abc"]["base"]["acceptance"]["passes"][0]["cases"][0]
            row.update(reference="二", hypothesis="二")
    elif fault == "mean":
        candidate["performance"] = [{"mean": 0.5}] * 3
    elif fault == "rounds":
        candidate["performance"].pop()
    elif fault == "latency":
        candidate["performance"][1]["engine_p99_ms"] = 5.01
    elif fault in ("protection", "insufficient"):
        index = 0 if fault == "protection" else 5
        hits = [i != index for i in range(len(cases))]
        cell["acceptance"] = evaluation("abc", "base", candidate["rows"], hits, "acceptance")
    elif fault == "excluded":
        cases[0].update(status="skipped", reason="max_keys")
    elif fault == "rank":
        cell["focus"][3].update(initial_rank=3, retyped_rank=3, selected_rank=3)
    elif fault == "commit":
        cell["focus"][5]["commit_match"] = False
    elif fault == "missing_focus":
        cell["focus"].pop()
    elif fault == "wrong_dict":
        cell["wiki"]["domain"] = "domain.lx"
    elif fault == "wrong_set":
        cell["lccc"] = cell["wiki"]
    report = accuracy_matrix.assess(baseline, candidate, manifest, tables())
    assert not report["eligible"] and report["reasons"]
    if fault == "protection":
        item = next(row for row in report["matrix"] if row["scheme"] == "abc" and row["dictionary"] == "base")
        assert item["buckets"]["homophone"]["regressions"][0]["data_row"] == 1


def test_averages_without_rows_cannot_pass():
    baseline, _, manifest = gate_fixture()
    assert not accuracy_matrix.assess(baseline, {"top1": 1.0}, manifest, tables())["eligible"]


def test_frozen_script_must_still_match_the_current_scorer():
    baseline, candidate, manifest = gate_fixture()
    manifest["scripts"]["accuracy_matrix.py"] = "a" * 64
    manifest.pop("sha256")
    manifest["sha256"] = accuracy_matrix._digest(manifest)
    baseline["manifest_sha256"] = candidate["manifest_sha256"] = manifest["sha256"]
    report = accuracy_matrix.assess(baseline, candidate, manifest, tables())
    assert not report["eligible"] and any("scripts" in reason for reason in report["reasons"])


def test_cli_assessment_keeps_regression_lines_private(tmp_path):
    baseline, candidate, manifest = gate_fixture()
    candidate["reports"]["abc"]["base"]["wiki"] = evaluation(
        "abc", "base", candidate["rows"][:1], [False], "heldout-wiki.tsv"
    )
    paths = []
    for name, data in zip(("baseline", "candidate", "manifest"), (baseline, candidate, manifest)):
        path = tmp_path / f"{name}.json"
        path.write_text(json.dumps(data))
        paths.append(path)
    command = [sys.executable, "-m", "corpus.accuracy_matrix", "--assess", *paths]
    missing = subprocess.run(command, capture_output=True)
    assert missing.returncode and b"--lx-build" in missing.stderr
    output = subprocess.check_output([*command, "--lx-build", require_lx_build()])
    report = json.loads(output)
    assert not report["eligible"]
    assert not any(text in json.dumps(report, ensure_ascii=False) for text in ("一", "乙", "yi"))
    item = next(row for row in report["matrix"] if row["scheme"] == "abc" and row["dictionary"] == "base")
    assert item["holdouts"]["wiki"]["regressions"][0]["data_row"] == 1


def test_character_only_holdout_loss_blocks_default():
    baseline, candidate, manifest = gate_fixture()
    for side, hypothesis, matched in [(baseline, "星月", 1), (candidate, "心月", 0)]:
        result = side["reports"]["ziguang"]["base+domain"]["lccc"]["passes"][0]
        result["cases"][0].update(
            hypothesis=hypothesis, reference="星云", matched=matched, ref_chars=2, exact=False, typed_keys="xkyy"
        )
        result["totals"].update(ref_chars=2, matched=matched, exact=0)
    report = accuracy_matrix.assess(baseline, candidate, manifest, tables())
    assert not report["eligible"]
    assert report["reasons"] == ["ziguang/base+domain/lccc: delta_chars regression"]


def test_reported_homophone_losing_first_after_prefix_blocks_default():
    baseline, candidate, _ = gate_fixture()
    for side in (baseline, candidate):
        side["rows"] = [*side["rows"], sample("contrast", "development", bucket="homophone", text="亦")]
        manifest = freeze(side["rows"], 42)
        side["manifest_sha256"] = manifest["sha256"]
        for dictionaries in side["reports"].values():
            for cell in dictionaries.values():
                for row in cell["acceptance"]["passes"][0]["cases"]:
                    row["data_row"] += 1  # development row sorts first, never goes into acceptance
                cell["focus"].extend([dict(row, case="contrast") for row in cell["focus"][:4]])
    baseline["reports"]["abc"]["base"]["focus"][-3].update(initial_rank=1, retyped_rank=1, selected_rank=1)
    report = accuracy_matrix.assess(baseline, candidate, manifest, tables())
    assert not report["eligible"]
    assert report["reasons"] == ["abc/base/focus: protection regression"]
    item = next(row for row in report["matrix"] if row["scheme"] == "abc" and row["dictionary"] == "base")
    assert item["protection"]["regressions"] == [dict(case="contrast", mode="you", data_row=1, before=1, after=2)]


@pytest.mark.parametrize("dataset, field", [
    ("acceptance", "dict"), ("wiki", "dict"), ("lccc", "domain"), ("wiki", "domain_bytes"),
])
def test_dictionary_report_must_match_declaration(dataset, field):
    baseline, candidate, manifest = gate_fixture()
    report = candidate["reports"]["abc"]["base+domain"][dataset]
    report[field] = 1 if field == "domain_bytes" else "other.lx"
    result = accuracy_matrix.assess(baseline, candidate, manifest, tables())
    assert not result["eligible"]
    assert f"abc/base+domain/{dataset}: missing or invalid paired results" in result["reasons"]


@pytest.mark.parametrize("key", ["base", "domain"])
@pytest.mark.parametrize("fault", ["missing", "digest", "undeclared"])
def test_dictionary_files_must_match_declaration(tmp_path, key, fault):
    baseline, candidate, manifest = gate_fixture()
    if fault == "missing":
        baseline["dictionaries"][key]["path"] = str(tmp_path / "missing.lx")
    elif fault == "digest":
        baseline["dictionaries"][key]["sha256"] = "0" * 64
    else:
        del baseline["dictionaries"][key]
    result = accuracy_matrix.assess(baseline, candidate, manifest, tables())
    assert not result["eligible"]
    assert "baseline: invalid dictionary identity" in result["reasons"]


def test_different_declared_dictionary_files_can_pass(tmp_path):
    baseline, candidate, manifest = gate_fixture()
    base, domain = tmp_path / "base.lx", tmp_path / "domain.lx"
    for path in (base, domain):
        path.write_bytes(path.name.encode())
        candidate["dictionaries"][path.stem] = dictionary_file(path)
    for cells in candidate["reports"].values():
        for dictionary, cell in cells.items():
            for dataset in ("acceptance", "wiki", "lccc"):
                cell[dataset]["dict"] = str(base)
                if dictionary == "base+domain":
                    cell[dataset].update(domain=str(domain), domain_bytes=domain.stat().st_size)
    assert accuracy_matrix.assess(baseline, candidate, manifest, tables())["eligible"]
    domain.write_bytes(b"broken.lx")  # Same length as domain.lx.
    result = accuracy_matrix.assess(baseline, candidate, manifest, tables())
    assert not result["eligible"]
    assert "candidate: invalid dictionary identity" in result["reasons"]


@pytest.mark.parametrize("scheme, fault", [
    ("quanpin", "both"), ("quanpin", "candidate"), ("quanpin", "typed"), ("xiaohe", "typed"),
    ("xiaohe", "missing"), ("xiaohe", "same_length"), ("abc", "both"), ("abc", "missing"),
    ("xiaohe", "forged"), ("xiaohe", "canonical"),
    *((scheme, "same_length") for scheme in accuracy_matrix.SCHEMES[2:]),
    *((scheme, "length") for scheme in accuracy_matrix.SCHEMES[2:]),
])
def test_acceptance_uses_frozen_readings_and_scheme_keys(scheme, fault):
    baseline, candidate, manifest = gate_fixture()
    for side in ([candidate] if fault == "candidate" else [baseline, candidate]):
        row = side["reports"][scheme]["base"]["acceptance"]["passes"][0]["cases"][9]
        if fault == "missing":
            del row["canonical_keys"]
        elif fault == "length":
            row["typed_keys"] = "yiyi"
        elif fault in ("forged", "canonical"):
            row["canonical_keys"]["xiaohe"] = "er"
            if fault == "forged":
                row["typed_keys"] = "er"
        elif fault == "same_length":
            row["typed_keys"] = "er"
        elif fault == "typed":
            row["typed_keys"] = "go" if scheme == "quanpin" else "guo"
        else:
            row.update(typed_keys="er", canonical_keys={"quanpin": "er", "xiaohe": "er"})
    result = accuracy_matrix.assess(baseline, candidate, manifest, tables())
    assert not result["eligible"]
    assert f"{scheme}/base/acceptance: missing or invalid paired results" in result["reasons"]


def test_wrong_output_cannot_keep_five_wins():
    baseline, candidate, manifest = gate_fixture()
    cases = candidate["reports"]["xiaohe"]["base"]["acceptance"]["passes"][0]["cases"]
    for row in cases[5:10]:
        row["hypothesis"] = "丙"
    result = accuracy_matrix.assess(baseline, candidate, manifest, tables())
    assert not result["eligible"]
    assert "xiaohe/base/acceptance: missing or invalid paired results" in result["reasons"]


@pytest.mark.parametrize("dataset", ["wiki", "lccc"])
@pytest.mark.parametrize("fault", ["exact", "matched", "ref_chars", "output", "infinite", "nan"])
def test_holdout_scores_must_match_output(dataset, fault):
    baseline, candidate, manifest = gate_fixture()
    for side in (baseline, candidate):
        evaluation = side["reports"]["quanpin"]["base"][dataset]["passes"][0]
        row, totals = evaluation["cases"][0], evaluation["totals"]
        if fault == "exact":
            row["hypothesis"] += "乙"  # All reference positions match, but the output is longer.
        elif fault == "matched":
            row["matched"] = totals["matched"] = 0
        elif fault == "ref_chars":
            row["ref_chars"] = totals["ref_chars"] = 2
        elif fault == "output":
            row["hypothesis"] = None
        elif side is candidate:
            row.update(hypothesis="丙", exact=float("inf" if fault == "infinite" else "nan"))
    result = accuracy_matrix.assess(baseline, candidate, manifest, tables())
    assert not result["eligible"]
    assert f"quanpin/base/{dataset}: missing or invalid paired results" in result["reasons"]


def test_holdout_counts_unicode_scalars_and_matches_by_position():
    baseline, candidate, manifest = gate_fixture()
    for side in (baseline, candidate):
        evaluation = side["reports"]["quanpin"]["base"]["wiki"]["passes"][0]
        evaluation["cases"][0].update(reference="𠀀月星", hypothesis="𠀀星", exact=False, matched=1, ref_chars=3)
        evaluation["totals"].update(exact=0, matched=1, ref_chars=3)
    assert accuracy_matrix.assess(baseline, candidate, manifest, tables())["eligible"]


@pytest.mark.parametrize("value", [None, [], 0])
@pytest.mark.parametrize("level", ["reports", "scheme", "dictionary", "dataset"])
def test_bad_report_containers_are_rejected(level, value):
    baseline, candidate, manifest = gate_fixture()
    reports = candidate["reports"]
    if level == "reports":
        candidate["reports"] = value
    elif level == "scheme":
        reports["abc"] = value
    elif level == "dictionary":
        reports["abc"]["base"] = value
    else:
        reports["abc"]["base"]["wiki"] = value
    result = accuracy_matrix.assess(baseline, candidate, manifest, tables())
    assert not result["eligible"]
    assert "abc/base/wiki: missing or invalid paired results" in result["reasons"]


@pytest.mark.parametrize("field", ["initial_rank", "retyped_rank", "selected_rank"])
def test_boolean_rank_cannot_stand_for_first_place(field):
    baseline, candidate, manifest = gate_fixture()
    row = candidate["reports"]["abc"]["base"]["focus"][0]
    row.update(initial_rank=1, retyped_rank=1, selected_rank=1)
    row[field] = True
    result = accuracy_matrix.assess(baseline, candidate, manifest, tables())
    assert not result["eligible"]
    assert result["reasons"] == ["abc/base/focus: missing or invalid protection results"]


@pytest.mark.parametrize("key", ["evaluated", "skipped", "exact", "matched", "ref_chars"])
def test_boolean_total_cannot_stand_for_zero_or_one(key):
    baseline, candidate, manifest = gate_fixture()
    totals = candidate["reports"]["abc"]["base"]["wiki"]["passes"][0]["totals"]
    totals[key] = bool(totals[key])
    result = accuracy_matrix.assess(baseline, candidate, manifest, tables())
    assert not result["eligible"]
    assert result["reasons"] == ["abc/base/wiki: missing or invalid paired results"]


def test_mean_and_totals_cannot_replace_only_missing_cases():
    baseline, candidate, manifest = gate_fixture()
    evaluation = candidate["reports"]["abc"]["base"]["wiki"]["passes"][0]
    evaluation["top1"] = 1.0
    del evaluation["cases"]
    result = accuracy_matrix.assess(baseline, candidate, manifest, tables())
    assert not result["eligible"]
    assert result["reasons"] == ["abc/base/wiki: missing or invalid paired results"]


def test_three_against_four_performance_rounds_cannot_pass():
    baseline, candidate, manifest = gate_fixture()
    candidate["performance"].append(candidate["performance"][0].copy())
    result = accuracy_matrix.assess(baseline, candidate, manifest, tables())
    assert not result["eligible"]
    assert result["reasons"] == ["unpaired performance rounds"]


@pytest.mark.parametrize("value", [None, []])
def test_invalid_side_returns_a_reason(value):
    baseline, _, manifest = gate_fixture()
    result = accuracy_matrix.assess(baseline, value, manifest, tables())
    assert not result["eligible"] and result["reasons"]


def test_mean_cannot_replace_one_missing_percentile():
    baseline, candidate, manifest = gate_fixture()
    run = candidate["performance"][1]
    run["mean"] = run.pop("key_p95_ms")
    result = accuracy_matrix.assess(baseline, candidate, manifest, tables())
    assert not result["eligible"]
    assert result["reasons"] == ["candidate/2/key_p95_ms: missing measurement"]


@pytest.mark.parametrize("missing", ["scheme", "syllable"])
def test_missing_double_pinyin_encoding_blocks_acceptance(missing):
    encodings = tables().copy()
    if missing == "scheme":
        del encodings["abc"]
        reason = "missing syllable table"
    else:
        encodings["abc"] = encodings["abc"].copy()
        del encodings["abc"]["guo"]
        reason = "missing syllable encoding"
    result = accuracy_matrix.assess(*gate_fixture(), encodings)
    assert not result["eligible"]
    for dictionary in accuracy_matrix.DICTIONARIES:
        path = f"abc/{dictionary}/acceptance: "
        assert [r for r in result["reasons"] if r.startswith(path)] == [path + reason]


@pytest.mark.parametrize("script", ["exit 1", "exit 0", "echo broken", "printf 'yi\\ty\\n'", "printf 'yi\\tyi\\nyi\\tyi\\n'"])
def test_cli_rejects_failed_empty_or_malformed_syllable_table(tmp_path, script):
    binary = tmp_path / "lx-build"
    binary.write_text(f"#!/bin/sh\n{script}\n")
    binary.chmod(0o755)
    source = tmp_path / "empty.json"
    source.write_text("{}")
    result = subprocess.run(
        [sys.executable, "-m", "corpus.accuracy_matrix", "--assess", source, source, source, "--lx-build", binary],
        capture_output=True,
    )
    assert result.returncode and b"syllable table" in result.stderr
    assert not result.stdout


def test_acceptance_joins_syllables_in_each_layout():
    assert tables()["xiaohe"]["xing"] != tables()["microsoft"]["xing"]
    baseline, candidate, _ = gate_fixture()
    for side in (baseline, candidate):
        side["rows"][0].update(text="星果", syllables=["xing", "guo"])
        manifest = freeze(side["rows"], 42)
        side["manifest_sha256"] = manifest["sha256"]
        for scheme, cells in side["reports"].items():
            keys = "xingguo" if scheme == "quanpin" else tables()[scheme]["xing"] + tables()[scheme]["guo"]
            for cell in cells.values():
                evaluation = cell["acceptance"]["passes"][0]
                evaluation["cases"][0].update(
                    reference="星果", hypothesis="星果", typed_keys=keys, matched=2, ref_chars=2,
                    canonical_keys=dict(quanpin="xingguo", xiaohe=tables()["xiaohe"]["xing"] + tables()["xiaohe"]["guo"]),
                )
                evaluation["totals"]["matched"] += 1
                evaluation["totals"]["ref_chars"] += 1
    assert accuracy_matrix.assess(baseline, candidate, manifest, tables())["eligible"]


@pytest.mark.parametrize("label, fault", [("baseline", "scheme"), ("candidate", "dictionary"), ("candidate", "null")])
def test_missing_reports_identify_only_the_affected_side(label, fault):
    baseline, candidate, manifest = gate_fixture()
    reports = (baseline if label == "baseline" else candidate)["reports"]
    if fault == "scheme":
        del reports["abc"]
    elif fault == "dictionary":
        del reports["abc"]["base"]
    else:
        reports["abc"] = None
    result = accuracy_matrix.assess(baseline, candidate, manifest, tables())
    assert not result["eligible"]
    layers = ("base",) if fault == "dictionary" else accuracy_matrix.DICTIONARIES
    assert [reason for reason in result["reasons"] if reason.startswith(("baseline/", "candidate/"))] == [
        f"{label}/abc/{layer}: missing or invalid reports" for layer in layers
    ]
