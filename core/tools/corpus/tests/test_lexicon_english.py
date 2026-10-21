from pathlib import Path

from corpus.cli import main
from corpus.lexicon import english


def write_raw(raw: Path) -> None:
    """写出英文词表的最小 fixture：ESDB / CSpell / typos 三类来源。"""
    esdb = raw / "esdb" / "data"
    esdb.mkdir(parents=True, exist_ok=True)
    (esdb / "scowl-pre.txt").write_text(
        "60 [12dicts] 70 [3of6] [moby]: 3-D <n/upper>\n"
        "\n"
        "35 [] [12dicts] [ukfreq] 40 [3esl] 70 [3of6] [5d+2a] [moby] 85 [ukacd]: a <n>\n"
        "\n"
        "50 [12dicts] 70 [3of6] [5d+2a] [moby]: AA <n/upper>: AA's\n"
        "\n"
        "## a comment line with a colon: and more\n"
        "\n"
        "70 [5d+2a] [moby] 85 [ukacd]: Aaron's rod <n/upper?>\n"
        "\n"
        "50 [12dicts] 70 [5d+2a] [moby] 85 [ukacd]: A Bv C: abettor <n>\n",
        encoding="utf-8",
    )

    cspell = raw / "cspell-software-terms"
    cspell.mkdir(parents=True, exist_ok=True)
    (cspell / "softwareTerms.txt").write_text(
        "# cspell-tools: keep-case no-split\n\nkubernetes\n000ff1ce\n", encoding="utf-8"
    )

    assets = raw / "typos" / "crates" / "typos-dict" / "assets"
    assets.mkdir(parents=True, exist_ok=True)
    (assets / "words.csv").write_text(
        "accomodate,accommodate\naache,ache,cache\n", encoding="utf-8"
    )
    (assets / "english.csv").write_text("a\naa\n", encoding="utf-8")
    (assets / "allowed.csv").write_text("nilable,used in ruby community\n", encoding="utf-8")


def test_esdb_record_parses_sizes_and_tags():
    word, category, reason = english.parse_esdb_record(
        "35 [] [12dicts] [ukfreq] 40 [3esl] 70 [3of6] [5d+2a] [moby] 85 [ukacd]: a <n>"
    )
    assert (word, category, reason) == ("a", "esdb-85", None)

    word, category, _ = english.parse_esdb_record(
        "50 [12dicts] 70 [3of6] [5d+2a] [moby]: AA <n/upper>"
    )
    assert (word, category) == ("AA", "esdb-70")


def test_esdb_drops_possessive_variant_clause():
    word, category, _ = english.parse_esdb_record(
        "50 [12dicts] 70 [3of6] [5d+2a] [moby]: AA <n/upper>: AA's"
    )
    assert (word, category) == ("AA", "esdb-70")


def test_esdb_keeps_word_before_marker_clause():
    word, category, _ = english.parse_esdb_record(
        "50 [12dicts] 70 [5d+2a] [moby] 85 [ukacd]: A Bv C: abettor <n>"
    )
    assert (word, category) == ("abettor", "esdb-85")


def test_esdb_keeps_alphanumeric_and_hyphenated_words():
    for line, word, size in (
        ("60 [12dicts] 70 [3of6] [moby]: 3-D <n/upper>", "3-D", "70"),
        ("60 [12dicts]: 4-H </upper?>", "4-H", "60"),
        ("60 [12dicts] 70 [moby]: a. <abbr>", "a.", "70"),
        ("60 [12dicts] 70 [moby]: 4WD <n/upper>", "4WD", "70"),
    ):
        got_word, got_category, reason = english.parse_esdb_record(line)
        assert (got_word, got_category, reason) == (word, f"esdb-{size}", None)


def test_esdb_rejects_symbols_and_multiword_entries():
    for line, reason in (
        ("70 [moby] 85 [ukacd]: !a <pre>", "not-a-single-word"),
        ("70 [5d+2a] [moby] 85 [ukacd]: Aaron's rod <n/upper?>", "not-a-single-word"),
        ("60 [12dicts] 70 [moby]: 123 <n>", "not-a-single-word"),
    ):
        word, _, got = english.parse_esdb_record(line)
        assert word is None
        assert got == reason


def test_cspell_skips_directive_lines(tmp_path):
    raw = tmp_path / "raw"
    write_raw(raw)
    index, stats, _ = english.collect(raw)
    assert "kubernetes" in index.categories
    assert index.categories_of("kubernetes") == ["cspell-software-terms"]
    cspell_stat = next(s for s in stats.sources if s.source == "cspell-software-terms")
    assert cspell_stat.accepted == 1
    assert cspell_stat.reasons == {"directive": 1, "not-starting-with-letter": 1}
    assert "000ff1ce" not in index.categories


def test_typos_csv_columns_become_correction_words(tmp_path):
    raw = tmp_path / "raw"
    write_raw(raw)
    index, stats, pairs = english.collect(raw)
    assert index.categories_of("accommodate") == ["typos-correct"]
    assert index.categories_of("ache") == ["typos-correct"]
    assert index.categories_of("cache") == ["typos-correct"]
    assert index.categories_of("nilable") == ["typos-allowed"]
    assert index.categories_of("aa") == ["typos-english"]
    assert ("accomodate", "accommodate") in pairs
    assert ("aache", "ache") in pairs
    assert stats.typo_pairs == 3


def test_words_are_deduped_merged_and_byte_sorted(tmp_path):
    raw = tmp_path / "raw"
    write_raw(raw)
    out = tmp_path / "english-words.tsv"
    english.convert(raw, out)
    rows = out.read_text(encoding="utf-8").splitlines()
    words = [row.split("\t")[0] for row in rows]
    assert words == sorted(words, key=lambda word: word.encode("utf-8"))
    assert len(words) == len(set(words))
    table = dict(row.split("\t") for row in rows)
    assert table["a"] == "esdb-85,typos-english"
    assert table["AA"] == "esdb-70"
    assert table["abettor"] == "esdb-85"
    assert table["accommodate"] == "typos-correct"
    assert table["kubernetes"] == "cspell-software-terms"
    assert table["3-D"] == "esdb-70"
    assert "Aaron's rod" not in table


def test_typos_out_pairs_are_sorted(tmp_path):
    raw = tmp_path / "raw"
    write_raw(raw)
    typos_out = tmp_path / "english-typos.tsv"
    english.convert(raw, tmp_path / "english-words.tsv", typos_out)
    rows = typos_out.read_text(encoding="utf-8").splitlines()
    assert rows == [
        "aache\tache",
        "aache\tcache",
        "accomodate\taccommodate",
    ]


def test_report_has_source_stats_and_histogram(tmp_path):
    raw = tmp_path / "raw"
    write_raw(raw)
    report = tmp_path / "report.md"
    english.convert(raw, tmp_path / "english-words.tsv", None, report)
    text = report.read_text(encoding="utf-8")
    assert "scowl-pre.txt" in text
    assert "最终唯一词条数：" in text
    assert "typo→correct 对：3" in text
    assert "| cspell-software-terms | 1 |" in text
    assert "| esdb-85 |" in text
    assert "not-a-single-word" in text


def test_cli_wires_english_conversion(tmp_path):
    raw = tmp_path / "raw"
    write_raw(raw)
    out = tmp_path / "english-words.tsv"
    typos_out = tmp_path / "english-typos.tsv"
    report = tmp_path / "report.md"
    rc = main(
        [
            "lexicon",
            "english",
            "--raw",
            str(raw),
            "--out",
            str(out),
            "--typos-out",
            str(typos_out),
            "--report",
            str(report),
        ]
    )
    assert rc == 0
    assert out.exists() and typos_out.exists() and report.exists()
    assert "a\t" in out.read_text(encoding="utf-8")


def test_cli_errors_when_no_english_sources(tmp_path, capsys):
    out = tmp_path / "english-words.tsv"
    rc = main(["lexicon", "english", "--raw", str(tmp_path), "--out", str(out)])
    assert rc == 1
    assert not out.exists()
    assert "no english word list sources" in capsys.readouterr().err
