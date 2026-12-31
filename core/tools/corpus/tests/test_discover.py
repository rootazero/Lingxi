import gzip
import hashlib
import json
import os
import subprocess
from collections import Counter
from pathlib import Path

import pyarrow as pa
import pyarrow.parquet as pq
import pytest

from corpus.accuracy_matrix import freeze
from corpus.cli import main
from corpus.lexicon import discover as module
from corpus.lexicon.discover import Exclusions, Vocabulary, approved, discover, eligible


def test_overlapping_mentions_are_not_independent():
    docs = [("doc", "《青松云画集》，《青松云画集》。")]
    rows = {row["text"]: row for row in discover(docs, source="wikipedia", purpose="discovery")}
    row = rows["青松云"]
    assert row["documents"] == 1
    assert row["raw_count"] == 2
    assert row["nested_count"] == 2
    assert row["standalone_count"] == 0
    assert rows["青松云画集"]["raw_count"] == 2


def test_unapproved_purpose_fails_closed():
    def forbidden():
        raise AssertionError("read before approval")
        yield

    rejected = discover(forbidden(), source="wikipedia", purpose="weights")
    assert list(rejected) == []


@pytest.fixture
def vocabulary():
    readings = dict(zip("青松云画集全书信", "qing song yun hua ji quan shu xin".split()))
    table = {ch: {value} for ch, value in readings.items()}
    return Vocabulary(table, table.copy(), set())


DOCS = [("a", "白·青松云，读《青松云画集》。"), ("b", "红·青松云，借来青松云画集。")]


def wiki(docs, vocabulary, **options):
    return {
        row["text"]: row
        for row in discover(
            iter(docs), source="wikipedia", purpose="discovery", vocabulary=vocabulary, **options
        )
    }


def test_verified_new_word_and_work(vocabulary):
    rows = wiki(DOCS, vocabulary)
    assert rows["青松云"]["reading"] == "qing song yun"
    assert rows["青松云"]["related"] == ["青松云画集"]
    assert rows["青松云"]["raw_count"] == 4
    assert rows["青松云"]["standalone_documents"] == 2
    assert rows["青松云画集"]["reading"] == "qing song yun hua ji"
    assert all(r["approved"] and r["source_count"] == 1 and r["documents"] == 2 for r in rows.values())
    assert not any(r["approved"] for r in wiki(DOCS, vocabulary, min_documents=3).values())


@pytest.mark.parametrize(
    ("mentions", "work"),
    [
        (("青松云全集合", "青松云全集合"), "青松云全集"),
        (("青松云书信集", "青松云书信集"), "青松云书信"),
        (("青松云画集2", "青松云画集续编"), "青松云画集"),
        (("《春青松云画集》", "《秋青松云画集》"), "青松云画集"),
        (("《青松云画集的故事》", "《青松云画集：下册》"), "青松云画集"),
        (("《春·青松云画集，续》", "〈秋青松云画集外传〉"), "青松云画集"),
    ],
)
def test_incomplete_work_mentions_are_nested(vocabulary, mentions, work):
    docs = [("a", f"白·青松云，读{mentions[0]}。"), ("b", f"红·青松云，借{mentions[1]}。")]
    rows = wiki(docs, vocabulary)
    assert rows["青松云"]["standalone_documents"] == 2
    row = rows[work]
    assert row["documents"] == row["nested_count"] == 2
    assert row["standalone_documents"] == row["standalone_count"] == 0
    assert row["evidence_ids"] == []
    assert not row["approved"] and row["reason"] == "insufficient_documents"


@pytest.mark.parametrize(
    "mentions",
    [
        ("《青松云画集》下册", "〈青松云画集〉的插图"),
        ("青松云画集（初版）", "青松云画集"),
        ("青松云画集的作者", "青松云画集而获奖"),
    ],
)
def test_complete_work_mentions_are_independent(vocabulary, mentions):
    docs = [("a", f"白·青松云，读{mentions[0]}"), ("b", f"红·青松云，因{mentions[1]}")]
    row = wiki(docs, vocabulary)["青松云画集"]
    assert row["standalone_documents"] == 2 and row["nested_count"] == 0
    assert row["approved"] and row["reason"] == "independent_and_verified"


def test_same_stem_with_different_boundaries_in_one_document(vocabulary):
    docs = [("a", "白·青松云，《青松云画集》《青松云画集：续》"), ("b", "红·青松云，《青松云画集外传》")]
    row = wiki(docs, vocabulary)["青松云画集"]
    assert row["standalone_documents"] == 1 and row["nested_count"] == 2
    assert row["evidence_ids"] == ["a"]
    assert not row["approved"] and row["reason"] == "insufficient_documents"


def test_name_inside_a_marked_title_is_not_independent(vocabulary):
    docs = [("a", "《白·青松云：山水》，青松云画集"), ("b", "红·青松云，青松云画集")]
    rows = wiki(docs, vocabulary)
    name = rows["青松云"]
    assert name["standalone_documents"] == 1 and name["nested_count"] == 3
    assert name["evidence_ids"] == ["b"]
    assert not name["approved"] and name["reason"] == "insufficient_documents"
    assert rows["青松云画集"]["standalone_documents"] == 2
    assert not rows["青松云画集"]["approved"]


def test_unclosed_title_does_not_swallow_later_exported_sentences(vocabulary):
    docs = [("a", "《青松云画集\n白·青松云，青松云画集"), ("b", "红·青松云，青松云画集")]
    rows = wiki(docs, vocabulary)
    assert rows["青松云"]["standalone_documents"] == 2
    work = rows["青松云画集"]
    assert work["approved"] and work["standalone_documents"] == 2
    assert work["nested_count"] == 1


@pytest.mark.parametrize("separator", list("。！？；\n"))
@pytest.mark.parametrize(
    "title",
    [
        "《春天来了{sep}青松云画集：上册》",
        "《青松云画集{sep}春天来了》",
        "《春天来了{sep}〈青松云画集〉》",
        "《春天来了{sep}青松云画集》",
    ],
)
def test_split_title_does_not_prove_an_inner_work(vocabulary, separator, title):
    docs = [
        ("a", "白·青松云，读" + title.format(sep=separator)),
        ("b", "红·青松云，读" + title.replace("春天来了", "秋天到了").replace("上册", "下册").format(sep=separator)),
    ]
    rows = wiki(docs, vocabulary)
    assert rows["青松云"]["standalone_documents"] == 2
    work = rows["青松云画集"]
    assert work["nested_count"] == work["raw_count"] == 2
    assert work["standalone_documents"] == 0 and work["evidence_ids"] == []
    assert not work["approved"] and work["reason"] == "insufficient_documents"


@pytest.mark.parametrize("separator", list("。！？；\n"))
def test_unclosed_title_ends_before_next_intact_title(vocabulary, separator):
    docs = [("a", f"《青松云画集{separator}白·青松云，读《青松云画集》"), DOCS[1]]
    rows = wiki(docs, vocabulary)
    assert rows["青松云"]["standalone_documents"] == 2
    work = rows["青松云画集"]
    assert work["approved"] and work["evidence_ids"] == ["a", "b"]
    assert work["nested_count"] == 1


def test_same_id_and_retranscription_do_not_count(vocabulary):
    docs = [DOCS[0], ("a", DOCS[1][1]), ("copy", DOCS[0][1].replace("，", "！"))]
    row = wiki(docs, vocabulary)["青松云"]
    assert row["documents"] == row["standalone_documents"] == 1
    assert row["raw_count"] == 2
    assert row["reason"] == "insufficient_documents"


def test_nested_only_does_not_establish_name(vocabulary):
    rows = wiki([("a", "读青松云画集"), ("b", "《青松云画集》之外")], vocabulary)
    assert not any(r["approved"] for r in rows.values())


@pytest.mark.parametrize("reason", ["unknown", "ambiguous", "unverified", "existing"])
def test_reading_review(vocabulary, reason):
    if reason == "unknown":
        del vocabulary.basic["松"]
    elif reason == "ambiguous":
        vocabulary.basic["云"] = {"yun", "yin"}
    elif reason == "unverified":
        vocabulary.characters["青"] = {"qin"}
    else:
        vocabulary.existing.add("青松云")
    row = wiki(DOCS, vocabulary)["青松云"]
    assert row["reason"] == reason and not row["approved"]
    if reason != "existing":
        assert row["reading"] is None


def test_empty_and_large_document(vocabulary):
    assert not wiki([], vocabulary)
    row = wiki([("d", "《青松云画集》" * 100000)], vocabulary)["青松云"]
    assert row["documents"] == 1 and row["nested_count"] == 100000
    assert not row["approved"]


def test_concrete_work_without_independent_person_is_held(vocabulary):
    docs = [("1", "青松云画集，甲"), ("2", "青松云画集，乙")]
    row = wiki(docs, vocabulary)["青松云画集"]
    assert row["documents"] == 2 and row["name_documents"] == 0
    assert not row["approved"]


def test_purposes_do_not_imply_each_other(monkeypatch):
    assert approved("wikipedia", "discovery") and approved("wikipedia", "training")
    assert not approved("wikipedia", "weights")
    assert not any(approved("lccc", p) for p in ("discovery", "training", "weights"))
    assert not approved("lccc", "unknown") and not approved("fineweb-2", "discovery")
    assert not list(discover(DOCS, source="lccc", purpose="training"))
    monkeypatch.setitem(module.SOURCES["wikipedia"], "revision", "other")
    assert not approved("wikipedia", "training")


def test_frozen_documents_groups_and_embedded_acceptance_are_reserved():
    raw = "松云绘制图册"
    rows = [
        dict(
            id="reserved",
            document_sha256=hashlib.sha256(raw.encode()).hexdigest(),
            source_group="wikipedia:2",
            text="松云",
            syllables=["song", "yun"],
            reported=False,
            bucket="name",
            split="acceptance",
        )
    ]
    manifest = freeze(rows, 42)
    blocked = Exclusions(rows, manifest)
    docs = [("1", raw), ("2", "可读图册"), ("3", "边看松云边读")]
    stats = Counter()
    assert not list(eligible(docs, str, blocked, stats))
    assert stats["frozen"] == 3 and stats["overlap"] == 0
    rows[0]["text"] = "被替换"
    with pytest.raises(ValueError, match="frozen"):
        Exclusions(rows, manifest)


def test_reserve_whole_documents_before_sentence_deduplication(monkeypatch):
    blocked = Exclusions([], freeze([], 4))
    blocked.add("雨后绘画")
    monkeypatch.setattr(module, "is_heldout", lambda text: text == "指定留出")
    docs = [
        ("a", "雨后绘画\n可读图册"),
        ("b", "可读图册\n指定留出"),
        ("c", "可读图册\n可读，图册"),
        ("d", "可读图册"),
    ]
    stats = Counter()
    assert list(eligible(docs, str, blocked, stats)) == [("c", "可读图册")]
    assert stats["overlap"] == 2 and stats["duplicate_sentences"] == 2


def test_prepare_exports_first_document_and_its_title_spans(tmp_path, monkeypatch):
    docs = [("a", "读《春日画集》"), ("b", "青山碧水"), ("a", "《另一篇文章》"), ("b", "《后来的标题》")]
    monkeypatch.setattr(module, "verify_inputs", lambda _: {})
    monkeypatch.setattr(module, "raw_documents", lambda _: iter(docs))
    monkeypatch.setattr(module, "opencc_t2s", lambda: str)
    monkeypatch.setattr(module, "is_heldout", lambda _: False)
    monkeypatch.setattr(module, "load_exclusions", lambda *args: Exclusions([], freeze([], 4)))
    samples, manifest = tmp_path / "samples", tmp_path / "manifest"
    samples.write_text("[]")
    manifest.write_text(json.dumps(freeze([], 4)))
    _, titles = module.prepare(tmp_path, samples, manifest, tmp_path)
    assert titles == {"a": [(1, 7, True)]}
    assert (tmp_path / "train-wikipedia.tsv").read_text().splitlines() == ["a\t读《春日画集》", "b\t青山碧水"]


def test_real_cli_checks_pins_and_exports_only_approved_layers(tmp_path, monkeypatch, vocabulary):
    root = tmp_path / "data"
    for folder in ("raw/lccc", "raw/wikipedia", "generated", "corpus"):
        (root / folder).mkdir(parents=True)
    wiki_entry = module.SOURCES["wikipedia"]
    monkeypatch.setitem(wiki_entry, "files", ["train-1.parquet"])
    pq.write_table(
        pa.table(
            {
                "id": list("abcdefghijk"),
                "text": [text for _, text in DOCS]
                + ["黄昏看画。明日看书", "云开日暖", "一同赏月", "青山碧水", "云开晴朗"]
                + [
                    "白·青松云，读《春天来了！青松云画集：上册》",
                    "红·青松云，读《秋天到了！青松云画集：下册》",
                    "《春！青松云画集：中册》",
                    "《春天来了！黑·青松云，青松云画集；秋天到了》",
                ],
            }
        ),
        root / "raw/wikipedia/train-1.parquet",
    )
    for name, rows in [
        (module.EXCLUDED[0], [["黄昏看画"]]),
        (module.EXCLUDED[1], [["青山碧水"]]),
    ]:
        with gzip.open(root / "raw/lccc" / name, "wt", encoding="utf-8") as stream:
            for row in rows:
                print(json.dumps(row), file=stream)
    for source in ("lccc", "wikipedia"):
        entry = module.SOURCES[source]
        monkeypatch.setitem(
            entry,
            "sha256",
            {
                name: module.digest(root / "raw" / source / name)
                for name in (module.EXCLUDED if source == "lccc" else entry["files"])
            },
        )
    pins = module.SOURCES["pinyin-data"]["accuracy_inputs"]
    for source in ("wiki", "lccc"):
        for ext in ("txt", "tsv"):
            file = root / f"corpus/heldout-{source}.{ext}"
            file.write_text("一同赏月\n", encoding="utf-8")
            monkeypatch.setitem(pins, file.name, module.digest(file))
    for kind in ("basic", "base"):
        file = root / f"generated/vocab-{kind}.tsv"
        file.write_text(
            "".join(f"{ch}\t{next(iter(opt))}\t99999\t0.7\t0\n" for ch, opt in vocabulary.basic.items()),
            encoding="utf-8",
        )
        monkeypatch.setitem(pins, "vocab_" + kind, module.digest(file))
    samples, manifest, out = tmp_path / "samples", tmp_path / "frozen", tmp_path / "output"
    samples.write_text("[]")
    manifest.write_text(json.dumps(freeze([], 42)))
    args = [
        "lexicon",
        "discover",
        "--data",
        str(root),
        "--samples",
        str(samples),
        "--manifest",
        str(manifest),
        "--out",
        str(out),
    ]
    assert main(args) == 0
    summary = json.loads((out / "manifest.json").read_text())
    assert not (out / "train-lccc.tsv").exists() and not (out / "lccc.jsonl").exists()
    assert not (out / "wikipedia.tmp").exists() and not (out / "phrase.tsv").read_bytes()
    assert summary["sources"]["wikipedia"]["weights"] is False
    training = (out / "train-wikipedia.tsv").read_text().splitlines()
    assert "d\t云开日暖" in training and all(line[0] in "abdhijk" for line in training)
    assert training[3:] == [
        "h\t白·青松云，读《春天来了", "h\t青松云画集：上册》",
        "i\t红·青松云，读《秋天到了", "i\t青松云画集：下册》",
        "j\t青松云画集：中册》", "k\t《春天来了", "k\t黑·青松云，青松云画集", "k\t秋天到了》",
    ]
    audit = {r["text"]: r for r in map(json.loads, (out / "wikipedia.jsonl").read_text().splitlines())}
    assert audit["青松云画集"]["standalone_documents"] == 2
    assert audit["青松云画集"]["nested_count"] == 4
    assert audit["青松云"]["standalone_documents"] == 4
    assert (out / "name.tsv").read_text() == "青松云\tqing song yun\t1\n"
    assert (out / "work.tsv").read_text() == "青松云画集\tqing song yun hua ji\t1\n"
    assert all(module.digest(out / name) == sha for name, sha in summary["outputs"].items())
    assert main(args) == 1
    monkeypatch.setitem(wiki_entry["accuracy"], "training", False)
    local = tmp_path / "discovery-only"
    assert main([*args[:-1], str(local)]) == 0
    assert not (local / "train-wikipedia.tsv").exists() and not (local / "wikipedia.tmp").exists()
    (root / "raw/lccc" / module.EXCLUDED[0]).write_bytes(b"bad pin")
    invalid = tmp_path / "invalid"
    assert main([*args[:-1], str(invalid)]) == 1
    assert not invalid.exists()


def test_bullet_and_trailing_predicate_are_not_person_boundaries(vocabulary):
    docs = [
        ("1", "·青松云，甲·青松云在，青松云画集，青松云在画集"),
        ("2", "·青松云，乙·青松云在，青松云画集，青松云在画集"),
    ]
    rows = wiki(docs, vocabulary)
    assert rows["青松云"]["standalone_count"] == rows["青松云在"]["standalone_count"] == 0


def test_embedded_and_short_reserved_pieces_not_exported(monkeypatch):
    monkeypatch.setattr(module, "is_heldout", lambda text: False)
    blocked = Exclusions([], freeze([], 4))
    blocked.add("云朵")
    blocked.add("雨后绘画")
    docs = [("d", "云朵。今天雨后绘画呢。青山碧水")]
    assert list(eligible(docs, str, blocked, Counter())) == [("d", "青山碧水")]


def test_generic_categories_and_short_fragments_do_not_prove_a_work(vocabulary):
    docs = [
        ("1", "白·青松云，青松云作品，白·青松，青松画集"),
        ("2", "红·青松云，青松云作品，红·青松，青松画集"),
    ]
    assert not any(row["approved"] for row in wiki(docs, vocabulary).values())


def test_lccc_rejected_even_for_discovery():
    def forbidden():
        raise AssertionError("LCCC train must never be read")
        yield

    assert not any(approved("lccc", purpose) for purpose in module.PURPOSES)
    assert not list(discover(forbidden(), source="lccc", purpose="discovery"))


CORE = Path(__file__).resolve().parents[3]
LXB = Path(os.environ.get("LXB", CORE.parent / "target/release/lx-build"))


def dictionary_make(*args):
    command = ["make", "-C", CORE, "-o", "vocab", "-o", "corpus", "LINGXI=lingxi"]
    return subprocess.check_output([*command, *args], text=True)


def test_approved_vocabulary_is_opt_in_and_isolated(monkeypatch):
    monkeypatch.delenv("APPROVED_VOCAB", raising=False)

    def recipes(*options):
        goals = ["base", "domain", "seed", "category", "base-wx"]
        output = dictionary_make("-n", "LXB=lx-build", *options, *goals)
        return output.replace("\\\n", " ").splitlines()

    default = recipes()
    assert default == recipes("APPROVED_VOCAB=")
    enabled = recipes("APPROVED_VOCAB=approved/name.tsv")
    assert not any("approved" in line for line in default)
    assert any("import-tsv --input data/approved/name.tsv" in line for line in enabled)
    for layer in ("seed", "category", "base-wx"):
        for flag in (
            f"--out data/generated/counts/{layer}",
            f"--out data/out/{layer}.lx",
        ):
            before = [line for line in default if flag in line]
            assert len(before) == 1
            assert before == [line for line in enabled if flag in line]


@pytest.mark.skipif(not LXB.is_file(), reason="requires a prebuilt lx-build via LXB")
def test_approved_name_reaches_dictionary(tmp_path):
    lxb = LXB.resolve(strict=True)
    name, expected = "青松云", "qing song yun"
    work = "青松云画集"
    generated, corpus = tmp_path / "generated", tmp_path / "corpus"
    generated.mkdir()
    corpus.mkdir()
    (tmp_path / "approved.tsv").write_text(
        f"{name}\t{expected}\t1\n{work}\t{expected} hua ji\t1\n"
    )
    seed = tmp_path / "seed.tsv"
    seed.write_text("青\tqing\t1\n松\tsong\t1\n云\tyun\t1\n画\thua\t1\n集\tji\t1\n")
    for layer in ("base", "basic", "category", "domain"):
        vocab = generated / f"vocab-{layer}.tsv"
        subprocess.run([lxb, "import-tsv", "--input", seed, "--out", vocab], check=True)
    for source in ("lccc", "wiki", "web"):
        (corpus / f"{source}.txt").write_text(f"{name}\n{work}\n" * 10)
    retained = tmp_path / "retained.tsv"
    dictionary_make(
        f"DATA={tmp_path}",
        f"LXB={lxb}",
        "APPROVED_VOCAB=approved.tsv",
        f"PACK_FLAGS=--retained-vocab-out {retained}",
        "base",
        "domain",
    )

    def exact_readings(text):
        return {
            row.split("\t")[1]
            for row in retained.read_text().splitlines()
            if row.split("\t")[0] == text
        }

    assert exact_readings(name) == {expected}
    assert exact_readings(work) == {f"{expected} hua ji"}
    assert name not in (generated / "vocab-base.tsv").read_text()
    assert f"{name} (id " in subprocess.check_output(
        [lxb, "report", tmp_path / "out/base.lx", "--word", name], text=True
    )
    # Only the full work meets the default four-character domain threshold.
    assert "entries: 1, keys: 1" in subprocess.check_output(
        [lxb, "report", tmp_path / "out/domain.lx"], text=True
    )
    for layer in ("base", "domain"):
        notice = (tmp_path / f"out/NOTICE-{layer}.txt").read_text()
        assert "Includes approved vocabulary derived from Chinese Wikipedia" in notice
