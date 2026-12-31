"""Freeze preassigned source groups before tuning. Never fill an empty holdout."""

import argparse
from collections import Counter
from hashlib import file_digest, sha256
from itertools import product
import json
from pathlib import Path
import re
import subprocess
import unicodedata

from corpus import candidate_quality


SCHEMES = (
    "quanpin",
    "xiaohe",
    "ziranma",
    "microsoft",
    "sogou",
    "abc",
    "jiajia",
    "ziguang",
)
DICTIONARIES = ("base", "base+domain")
BUCKETS = ("name", "phrase", "homophone")
SPLITS = ("development", "acceptance")


def _digest(value):
    data = json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
    return sha256(data.encode()).hexdigest()


def freeze(rows: list[dict], seed: int) -> dict:
    """Validate joint provenance, then project every sample across all configurations.

    Transcriptions share their original source_group. document_sha256 identifies
    the original document even when imported under different source names.
    Sorted sample IDs define one-based data_row values for candidate_quality.compare.
    The seed is for the paired evaluation, never for reassigning reported cases.
    """
    samples = {}
    owners = {}
    document_sources = {}
    examples = set()
    counts = Counter()
    for row in rows:
        for key in ("id", "source_group", "document_sha256", "text"):
            if (
                not isinstance(row.get(key), str)
                or not row[key].strip()
                or row[key] != row[key].strip()
            ):
                raise ValueError(f"invalid {key}")
        split, bucket = row.get("split"), row.get("bucket")
        if split not in SPLITS or bucket not in BUCKETS:
            raise ValueError("unknown split or bucket")
        if row["id"] in samples or not re.fullmatch(
            "[0-9a-f]{64}", row["document_sha256"]
        ):
            raise ValueError("duplicate id or invalid document digest")
        if not isinstance(row.get("reported"), bool) or (
            row["reported"] and split != "development"
        ):
            raise ValueError("reported cases belong only to development")
        syllables = row.get("syllables")
        if (
            not isinstance(syllables, list)
            or not syllables
            or not all(
                isinstance(s, str) and re.fullmatch("[a-z]+", s) for s in syllables
            )
        ):
            raise ValueError("invalid syllables")
        group = unicodedata.normalize("NFKC", row["source_group"])
        document = row["document_sha256"]
        text = unicodedata.normalize("NFKC", row["text"])
        if document_sources.setdefault(document, group) != group:
            raise ValueError("document belongs to conflicting source groups")
        example = (document, text, tuple(syllables))
        if example in examples:
            raise ValueError("duplicate text and reading in one document")
        examples.add(example)
        for key, value in (("source_group", group), ("text", text)):
            if owners.setdefault((key, value), split) != split:
                raise ValueError(f"{key} overlaps development and acceptance")
        samples[row["id"]] = {
            "id": row["id"],
            "source_group": row["source_group"],
            "cluster_id": group,
            "split": split,
            "bucket": bucket,
            "sha256": _digest(row),
        }
        counts[bucket, split] += 1

    scripts = (Path(__file__), Path(candidate_quality.__file__))
    manifest = {
        "seed": seed,
        "scripts": {
            path.name: sha256(path.read_bytes()).hexdigest() for path in scripts
        },
        "samples": [
            {"data_row": index, **samples[key]}
            for index, key in enumerate(sorted(samples), start=1)
        ],
        "matrix": [
            {
                "scheme": scheme,
                "dictionary": dictionary,
                "bucket": bucket,
                **{split: counts[bucket, split] for split in SPLITS},
            }
            for scheme, dictionary, bucket in product(SCHEMES, DICTIONARIES, BUCKETS)
        ],
    }
    return {**manifest, "sha256": _digest(manifest)}


def _eval_report(root, group, config, dataset, scheme, lingxi, corpus):
    directory = root / group
    report = directory / "eval" / f"{config}-{dataset}-{scheme}.json"
    filename = "hand-200.tsv" if dataset == "hand" else f"heldout-{dataset}.tsv"
    if lingxi is not None:
        report.parent.mkdir(parents=True, exist_ok=True)
        if report.exists():
            raise FileExistsError(report)
        hand = Path(__file__).resolve().parents[3] / "assets/eval"
        source = (hand if dataset == "hand" else corpus) / filename
        args = [lingxi, "eval", "--dict", directory / "out/base.lx", "--set", source,
                "--scheme", scheme, "--report-json", report]
        if config == "both":
            args.extend(["--domain", directory / "out/domain.lx"])
        if scheme not in SCHEMES[:2]:
            args.extend(["--canonical-keys", "--readings", source.with_suffix(".readings.json")])
        subprocess.run(args, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
    value = json.loads(report.read_bytes())
    if Path(value["set"]).name != filename:
        raise ValueError(f"unexpected dataset in {report.name}")
    if value["scheme"] != scheme or bool(value["domain"]) != (config == "both"):
        raise ValueError(f"unexpected scheme or dictionary configuration in {report.name}")
    expected = {"dict": directory / "out/base.lx"}
    if config == "both":
        expected["domain"] = directory / "out/domain.lx"
    for key, path in expected.items():
        if not isinstance(value.get(key), str) or Path(value[key]).resolve() != path.resolve():
            raise ValueError(f"unexpected {key} dictionary path in {report}")
    return value


def ablation(root, *, lingxi=None, corpus=None):
    """Read four groups of eval JSONs. Run eval first only with explicit local inputs."""
    if (lingxi is None) != (corpus is None):
        raise ValueError("supply both --lingxi and --corpus to run eval")
    results = []
    for dataset, config in product(("hand", "wiki", "lccc"), ("base", "both")):
        # Held-out TSVs have keys only for quanpin and xiaohe.
        for scheme in SCHEMES if dataset == "hand" else SCHEMES[:2]:
            for group in ("control", "name", "work", "both"):
                report = _eval_report(root, group, config, dataset, scheme, lingxi, corpus)
                if group == "control":
                    baseline = report
                results.append(dict(group=group, config=config, dataset=dataset, scheme=scheme,
                                    **candidate_quality.ablation_delta(baseline, report)))
    return results


def _dictionary_identities(declarations):
    base, domain = declarations["base"], declarations["domain"]
    for entry in (base, domain):
        with Path(entry["path"]).open("rb") as stream:
            if file_digest(stream, "sha256").hexdigest() != entry["sha256"]:
                raise ValueError("dictionary digest mismatch")
    return {
        "base": (base["path"], None, None),
        "base+domain": (base["path"], domain["path"], Path(domain["path"]).stat().st_size),
    }


def syllable_tables(lx_build: Path) -> dict[str, dict[str, str]]:
    """Read the independent double-pinyin encodings from the local Rust tool."""
    lx_build = lx_build.resolve()
    tables = {}
    for scheme in SCHEMES[1:]:
        output = subprocess.check_output([lx_build, "syllable-table", "--scheme", scheme], text=True)
        table = {}
        for line in output.splitlines():
            syllable, _, keys = line.partition("\t")
            if (not re.fullmatch("[a-z]+", syllable) or not re.fullmatch("[a-z;]{2}", keys)
                    or syllable in table):
                raise ValueError(f"invalid syllable table for {scheme}")
            table[syllable] = keys
        if not table:
            raise ValueError(f"empty syllable table for {scheme}")
        tables[scheme] = table
    return tables


def _check_pair(before, after, scheme, identities, dataset, mapping, table=None):
    for report, expected in zip((before, after), identities, strict=True):
        if (report["scheme"] != scheme or report["engine_config"]["scheme"] != scheme
                or (report["dict"], report["domain"], report["domain_bytes"]) != expected
                or (report["domain_bytes"] is not None and type(report["domain_bytes"]) is not int)
                or not re.fullmatch("[0-9a-f]{64}", report["set_sha256"])):
            raise ValueError("wrong configuration")
        if mapping is None and Path(report["set"]).name != f"heldout-{dataset}.tsv":
            raise ValueError("wrong holdout")
        for row in report["passes"][0]["cases"]:
            if type(row["physical_line"]) is not int or row["physical_line"] <= 0:
                raise ValueError("invalid line")
            if row["status"] == "skipped" and mapping is None:
                continue
            reference, output = row["reference"], row["hypothesis"]
            if (row["status"] != "evaluated" or not row["typed_keys"]
                    or not isinstance(reference, str) or not reference or not isinstance(output, str)
                    or row["exact"] is not (reference == output)
                    or type(row["ref_chars"]) is not int or row["ref_chars"] != len(reference)
                    or type(row["matched"]) is not int
                    or row["matched"] != sum(a == b for a, b in zip(reference, output))):
                raise ValueError("incomplete or inconsistent score")
            if mapping is not None:
                sample = mapping[row["data_row"]]
                keys = row["canonical_keys"]
                syllables = sample["syllables"]
                quanpin = "".join(syllables)
                expected_keys = quanpin if scheme == "quanpin" else "".join(table[s] for s in syllables)
                if (reference != sample["text"] or keys["quanpin"] != quanpin
                        or row["typed_keys"] != expected_keys
                        or (scheme == "xiaohe" and keys["xiaohe"] != expected_keys)):
                    raise ValueError("wrong frozen sample or reading")
    return candidate_quality.ablation_delta(before, after)


def _acceptance(before, after, mapping, seed, path, reasons, identities, table):
    scheme = path.split("/")[0]
    delta = _check_pair(before, after, scheme, identities, "acceptance", mapping, table)
    paired = candidate_quality.compare(before, after, mapping, seed=seed)
    buckets = paired["buckets"]
    for name, bucket in buckets.items():
        bucket["baseline_exact"] = bucket["both_correct"] + bucket["losses"]
        bucket["candidate_exact"] = bucket["both_correct"] + bucket["wins"]
        bucket["regressions"] = [row for row in delta["regressions"] if mapping[row["data_row"]]["bucket"] == name]
        if name == "homophone":
            if bucket["regressions"]:
                reasons.append(f"{path}/{name}: protection regression")
        elif bucket["wins"] <= bucket["losses"] or bucket["one_sided_p"] > 0.05:
            reasons.append(f"{path}/{name}: no significant positive gain")
    return buckets


def _protection(rows, scheme, dictionary, protected):
    """Pair the four single words and all frozen development homophones."""
    expected = set(product(protected, ("cold", "you", "notify", "learned")))
    ranks = {}
    for row in rows:
        key = (row["case"], row["mode"])
        if key not in expected:
            continue
        if key in ranks or row["scheme"] != scheme or row["dictionary"] != dictionary:
            raise ValueError("invalid protection pair")
        rank = row["initial_rank"]
        if any(value is not None and type(value) is not int
               for value in (rank, row["retyped_rank"], row.get("selected_rank"))):
            raise ValueError("invalid rank type")
        if rank is not None and rank < 1:
            raise ValueError("invalid rank")
        if row["retyped_rank"] != rank or row["retype_matches"] is not True:
            raise ValueError("retype mismatch")
        if rank is not None and (row["selected_rank"] != rank or row["commit_match"] is not True):
            raise ValueError("commit mismatch")
        ranks[key] = rank
    if ranks.keys() != expected:
        raise ValueError("missing protection results")
    return ranks


def _performance(baseline, candidate, reasons):
    limits = {"engine_p99_ms": 5, "key_p95_ms": 5, "visible_p95_ms": 20}
    result = {}
    for label, side in (("baseline", baseline), ("candidate", candidate)):
        rounds = side.get("performance")
        if not isinstance(rounds, list):
            rounds = []
        if len(rounds) < 3:
            reasons.append(f"{label}: missing performance rounds")
        result[label] = []
        for index, run in enumerate(rounds, 1):
            metrics = {}
            for key, limit in limits.items():
                value = run.get(key) if isinstance(run, dict) else None
                if type(value) not in (float, int) or not 0 < value < float("inf"):
                    reasons.append(f"{label}/{index}/{key}: missing measurement")
                else:
                    metrics[key] = value
                    if label == "candidate" and value > limit:
                        reasons.append(f"{label}/{index}/{key}: exceeds limit")
            result[label].append(metrics)
    if len(result["baseline"]) != len(result["candidate"]):
        reasons.append("unpaired performance rounds")
    return result


def _assess_cell(left, right, scheme, dictionary, mapping, protected, seed, reasons, identities, table):
    path = f"{scheme}/{dictionary}"
    counts = Counter(row["bucket"] for row in mapping.values())
    cell = dict(scheme=scheme, dictionary=dictionary, buckets={}, holdouts={}, protection=None)
    needs_table = mapping and scheme != "quanpin"
    if needs_table and (not isinstance(table, dict) or not table):
        reasons.append(f"{path}/acceptance: missing syllable table")
    elif needs_table and any(s not in table for row in mapping.values() for s in row["syllables"]):
        reasons.append(f"{path}/acceptance: missing syllable encoding")
    elif mapping:
        try:
            cell["buckets"] = _acceptance(left["acceptance"], right["acceptance"], mapping, seed, path, reasons, identities, table)
        except (KeyError, IndexError, TypeError, ValueError, AttributeError):
            reasons.append(f"{path}/acceptance: missing or invalid paired results")
    for name in BUCKETS:
        bucket = cell["buckets"].setdefault(name, {"rows": 0, "regressions": None})
        bucket["expected"] = counts[name]
        if not counts[name] or bucket["rows"] != counts[name]:
            reasons.append(f"{path}/{name}: empty or incomplete acceptance bucket")
    try:
        before, after = (_protection(side["focus"], scheme, dictionary, protected) for side in (left, right))
        regressions = [dict(case=key[0], mode=key[1], data_row=protected[key[0]], before=rank, after=after[key])
                       for key, rank in sorted(before.items()) if rank and (not after[key] or after[key] > rank)]
        cell["protection"] = dict(rows=len(before), regressions=regressions)
        if regressions:
            reasons.append(f"{path}/focus: protection regression")
    except (KeyError, TypeError, ValueError):
        reasons.append(f"{path}/focus: missing or invalid protection results")
    for dataset in ("wiki", "lccc"):
        try:
            delta = _check_pair(left[dataset], right[dataset], scheme, identities, dataset, None)
        except (KeyError, IndexError, TypeError, ValueError, AttributeError):
            reasons.append(f"{path}/{dataset}: missing or invalid paired results")
            continue
        delta["baseline_exact"] = delta["exact"] - delta["delta_top1"]
        delta["baseline_matched"] = delta["matched"] - delta["delta_chars"]
        cell["holdouts"][dataset] = delta
        for metric in ("delta_top1", "delta_chars"):
            if delta[metric] < 0:
                reasons.append(f"{path}/{dataset}: {metric} regression")
    return cell


def assess(baseline: dict, candidate: dict, manifest: dict, tables: dict[str, dict[str, str]]) -> dict:
    """Compare frozen acceptance rows and two cold holdouts per scheme and dictionary.

    Both sides carry the original freeze rows, manifest_sha256, scripts, performance
    rounds, dictionaries[base|domain] with path and sha256, and reports keyed by
    [scheme][dictionary][acceptance|wiki|lccc|focus]. Acceptance cases
    retain the manifest's global data_row numbers, omitting all development rows.
    Supply tables from syllable_tables(lx_build), independently of both reports.
    Frozen syllables determine typed keys for all schemes, canonical quanpin for
    all rows and canonical xiaohe for Xiaohe. Acceptance checks only forward
    encodings without decoding shared keys (e.g. Xiaohe lo and luo), so it
    cannot verify the reported evaluated status. Holdouts lack frozen readings.
    Reports lack load-time dictionary hashes, so replacing files and declarations
    together after evaluation is undetectable. Focus rows lack dictionary identity.
    """
    if not all(isinstance(value, dict) for value in (baseline, candidate, manifest, tables)):
        return dict(eligible=False, reasons=["invalid assessment inputs"], matrix=[], performance={})
    reasons = []
    dictionaries = []
    sides = (("baseline", baseline), ("candidate", candidate))
    for label, side in sides:
        try:
            dictionaries.append(_dictionary_identities(side["dictionaries"]))
        except (KeyError, OSError, TypeError, ValueError):
            reasons.append(f"{label}: invalid dictionary identity")
            dictionaries.append({})
        if side.get("manifest_sha256") != manifest.get("sha256") or side.get("scripts") != manifest.get("scripts"):
            reasons.append(f"{label}: manifest or script digest mismatch")
        try:
            frozen = freeze(side["rows"], manifest["seed"])
        except (KeyError, ValueError, TypeError, AttributeError):
            return dict(eligible=False, reasons=[f"{label}: invalid freeze inputs"], matrix=[], performance={})
        if frozen != manifest:
            reasons.append(f"{label}: frozen samples, manifest or current scripts differ")
        if manifest.get("samples") != frozen["samples"] or manifest.get("matrix") != frozen["matrix"]:
            return dict(eligible=False, reasons=reasons, matrix=[], performance={})
    samples = {row["id"]: row for row in baseline["rows"]}
    mapping = {row["data_row"]: dict(row, text=samples[row["id"]]["text"], syllables=samples[row["id"]]["syllables"])
               for row in manifest["samples"]
               if row["split"] == "acceptance"}
    protected = dict.fromkeys(("time_word", "adverb", "mentor", "taoist"))
    protected.update({row["id"]: row["data_row"] for row in manifest["samples"]
                      if row["split"] == "development" and row["bucket"] == "homophone"})
    results = []
    for scheme, dictionary in product(SCHEMES, DICTIONARIES):
        reports = []
        for label, side in sides:
            try:
                cell = side["reports"][scheme][dictionary]
            except (KeyError, TypeError):
                cell = None
            if not isinstance(cell, dict):
                reasons.append(f"{label}/{scheme}/{dictionary}: missing or invalid reports")
                cell = {}
            reports.append(cell)
        left, right = reports
        identities = [side.get(dictionary) for side in dictionaries]
        results.append(_assess_cell(left, right, scheme, dictionary, mapping, protected, manifest["seed"],
                                    reasons, identities, tables.get(scheme)))
    performance = _performance(baseline, candidate, reasons)
    return dict(eligible=not reasons, reasons=reasons, matrix=results, performance=performance)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    inputs = parser.add_mutually_exclusive_group(required=True)
    inputs.add_argument("rows", nargs="?", type=Path, help="JSON array of source-labelled samples")
    inputs.add_argument("--ablation", type=Path, help="compare control/name/work/both eval directories")
    inputs.add_argument("--assess", type=Path, nargs=3, metavar=("BASELINE", "CANDIDATE", "MANIFEST"))
    parser.add_argument("--lx-build", type=Path, help="export built-in syllable tables for --assess")
    parser.add_argument("--seed", type=int)
    parser.add_argument("--lingxi", type=Path, help="run a local eval binary before comparison")
    parser.add_argument("--corpus", type=Path, help="directory with heldout-wiki.tsv and heldout-lccc.tsv")
    args = parser.parse_args()
    if (args.assess is None) != (args.lx_build is None):
        parser.error("--assess and --lx-build must be used together")
    if args.assess is not None:
        if args.seed is not None or args.lingxi is not None or args.corpus is not None:
            parser.error("assessment requires only the three frozen inputs and --lx-build")
        try:
            tables = syllable_tables(args.lx_build)
        except (OSError, ValueError, subprocess.CalledProcessError) as exc:
            parser.error(f"cannot load syllable tables: {exc}")
        try:
            result = assess(*(json.loads(path.read_bytes()) for path in args.assess), tables)
        except (OSError, ValueError, KeyError, TypeError, AttributeError, IndexError):
            parser.error("invalid assessment inputs")
    elif args.ablation is not None:
        if args.seed is not None:
            parser.error("--seed applies only to freezing rows")
        result = ablation(args.ablation, lingxi=args.lingxi, corpus=args.corpus)
    else:
        if args.seed is None or args.lingxi is not None or args.corpus is not None:
            parser.error("freezing rows requires --seed and no eval inputs")
        result = freeze(json.loads(args.rows.read_text(encoding="utf-8")), args.seed)
    print(json.dumps(result, indent=2))
