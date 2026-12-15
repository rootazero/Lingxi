from pathlib import Path

import pytest

from corpus.cli import main
from corpus.lexicon import english
from corpus.lexicon.common import WordIndex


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
    assert (word, category, reason) == ("a", "esdb-35", None)

    word, category, _ = english.parse_esdb_record(
        "50 [12dicts] 70 [3of6] [5d+2a] [moby]: AA <n/upper>"
    )
    assert (word, category) == ("AA", "esdb-50")


def test_esdb_drops_possessive_variant_clause():
    word, category, _ = english.parse_esdb_record(
        "50 [12dicts] 70 [3of6] [5d+2a] [moby]: AA <n/upper>: AA's"
    )
    assert (word, category) == ("AA", "esdb-50")


def test_esdb_keeps_word_before_marker_clause():
    word, category, _ = english.parse_esdb_record(
        "50 [12dicts] 70 [5d+2a] [moby] 85 [ukacd]: A Bv C: abettor <n>"
    )
    assert (word, category) == ("abettor", "esdb-50")


def test_esdb_keeps_alphanumeric_and_hyphenated_words():
    for line, word, size in (
        ("60 [12dicts] 70 [3of6] [moby]: 3-D <n/upper>", "3-D", "60"),
        ("60 [12dicts]: 4-H </upper?>", "4-H", "60"),
        ("60 [12dicts] 70 [moby]: a. <abbr>", "a.", "60"),
        ("60 [12dicts] 70 [moby]: 4WD <n/upper>", "4WD", "60"),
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
    # 用 v1 两列布局直接读类别列；v2 的键 / 展示 / provenance 由后面的专测覆盖。
    english.convert(raw, out, resource_format=english.RESOURCE_FORMAT_V1)
    rows = out.read_text(encoding="utf-8").splitlines()
    words = [row.split("\t")[0] for row in rows]
    assert words == sorted(words, key=lambda word: word.encode("utf-8"))
    assert len(words) == len(set(words))
    table = dict(row.split("\t") for row in rows)
    assert table["a"] == "esdb-35,typos-english"
    assert table["AA"] == "esdb-50"
    assert table["abettor"] == "esdb-50"
    assert table["accommodate"] == "typos-correct"
    assert table["kubernetes"] == "cspell-software-terms"
    assert table["3-D"] == "esdb-60"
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
    assert "| esdb-35 |" in text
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
    text = out.read_text(encoding="utf-8")
    # 不传 --format 时 CLI 默认就是 v2。
    assert text.startswith(english.RESOURCE_V2_HEADER + "\n")
    assert "a\t" in text


def test_cli_errors_when_no_english_sources(tmp_path, capsys):
    out = tmp_path / "english-words.tsv"
    rc = main(["lexicon", "english", "--raw", str(tmp_path), "--out", str(out)])
    assert rc == 1
    assert not out.exists()
    assert "no english word list sources" in capsys.readouterr().err


# --- 资源格式 v2 ------------------------------------------------------------


def read_v2_rows(path: Path) -> list[list[str]]:
    """读回 v2 资源：断言头行存在并返回六列数据行。"""
    lines = path.read_text(encoding="utf-8").splitlines()
    assert lines[0] == english.RESOURCE_V2_HEADER
    assert "\t" not in lines[0]
    rows = [line.split("\t") for line in lines[1:]]
    assert all(len(row) == 6 for row in rows)
    return rows


def test_default_format_is_v2(tmp_path):
    """默认产出 v2：Rust EnglishIndex 与宿主 EnglishLexicon 都已支持版本头。"""
    raw = tmp_path / "raw"
    write_raw(raw)
    out = tmp_path / "english-words.tsv"
    stats = english.convert(raw, out)
    assert stats.resource_format == english.RESOURCE_FORMAT_V2
    assert stats.resource is not None
    rows = read_v2_rows(out)
    assert stats.resource.entries == len(rows)
    assert stats.resource.bytes == out.stat().st_size


def test_v1_format_stays_available_for_legacy_parsers(tmp_path):
    """`--format v1` 仍能产出两列、无版本头的历史布局，供对照旧解析器。"""
    raw = tmp_path / "raw"
    write_raw(raw)
    out = tmp_path / "english-words-v1.tsv"
    stats = english.convert(raw, out, resource_format=english.RESOURCE_FORMAT_V1)
    first = out.read_text(encoding="utf-8").splitlines()[0]
    assert stats.resource_format == english.RESOURCE_FORMAT_V1
    assert stats.resource is None
    # 两列、无版本头：旧的两列解析器必须继续能读。
    assert not first.startswith("#")
    assert len(first.split("\t")) == 2


def test_v2_resource_writes_version_header_and_six_columns(tmp_path):
    raw = tmp_path / "raw"
    write_raw(raw)
    out = tmp_path / "english-words.tsv"
    stats = english.convert(raw, out, resource_format=english.RESOURCE_FORMAT_V2)
    rows = read_v2_rows(out)
    assert stats.resource is not None
    assert stats.resource.entries == len(rows)
    assert stats.resource.bytes == out.stat().st_size
    keys = [row[0] for row in rows]
    assert keys == sorted(keys, key=lambda key: key.encode("utf-8"))
    assert len(keys) == len(set(keys))
    assert all(key.isascii() and key == key.lower() for key in keys)


def test_v2_folds_case_and_keeps_canonical_display(tmp_path):
    raw = tmp_path / "raw"
    write_raw(raw)
    out = tmp_path / "english-words.tsv"
    english.convert(raw, out, resource_format=english.RESOURCE_FORMAT_V2)
    table = {row[0]: row for row in read_v2_rows(out)}
    # ESDB `AA` 与 typos `aa` 折成同一个 key；display 取词典大小写，类别取并集。
    assert table["aa"][1] == "AA"
    assert table["aa"][5] == "esdb-50,typos-english"
    # 小写键 + 保留大小写/连字符的 display。
    assert table["3-d"][1] == "3-D"
    assert table["a"][1] == "a"


def test_v2_display_prefers_more_common_spelling_within_same_source(tmp_path):
    raw = tmp_path / "raw"
    write_raw(raw)
    scowl = raw / "esdb" / "data" / "scowl-pre.txt"
    scowl.write_text(
        scowl.read_text(encoding="utf-8")
        + "\n50 [census]: Good <n/surname>: Good's\n"
        + "\n35 [] [12dicts] 85 [ukacd]: good <aj>\n"
        + "\n70 [3of6]: WHO <n/upper>\n"
        + "\n35 [] [12dicts]: who <pron>\n"
        + "\n35 [] [12dicts] 70 [moby]: I <n/upper>\n"
        + "\n40 [3esl] 85 [ukacd]: i <n>\n"
        + "\n50 [census] [name]: Travis <n/person>\n"
        + "\n85 [ukacd]: travis <n>\n",
        encoding="utf-8",
    )
    out = tmp_path / "english-words.tsv"
    english.convert(raw, out, resource_format=english.RESOURCE_FORMAT_V2)
    table = {row[0]: row for row in read_v2_rows(out)}
    # 同为 ESDB 时，普通词不能被姓氏 / 缩写的大写形式顺掉。
    assert table["good"][1] == "good"
    assert table["who"][1] == "who"
    # 更常用的大写形式仍然胜出：代词 I、人名 Travis。
    assert table["i"][1] == "I"
    assert table["travis"][1] == "Travis"
    # 类别记录最小（最常用）尺寸。
    assert table["good"][5] == "esdb-35,esdb-50"


def test_v2_frequency_column_is_explicit_fallback_not_measured_frequency(tmp_path):
    raw = tmp_path / "raw"
    write_raw(raw)
    out = tmp_path / "english-words.tsv"
    english.convert(raw, out, resource_format=english.RESOURCE_FORMAT_V2)
    rows = read_v2_rows(out)
    # 真实频率源未审计：频率列必须是哨兵，且来源必须显式标成 rank-fallback。
    assert {row[2] for row in rows} == {english.UNKNOWN_FREQUENCY}
    assert {row[3] for row in rows} == {english.FREQUENCY_SOURCE_RANK_FALLBACK}
    assert english.UNKNOWN_FREQUENCY.isdigit() is False


def test_v2_provenance_uses_closed_dataset_ids(tmp_path):
    raw = tmp_path / "raw"
    write_raw(raw)
    out = tmp_path / "english-words.tsv"
    english.convert(raw, out, resource_format=english.RESOURCE_FORMAT_V2)
    table = {row[0]: row for row in read_v2_rows(out)}
    allowed = {"esdb", "cspell-software-terms", "typos"}
    for row in table.values():
        assert set(row[4].split(",")) <= allowed
    assert table["kubernetes"][4] == "cspell-software-terms"
    assert table["accommodate"][4] == "typos"
    assert table["a"][4] == "esdb,typos"


def test_v2_drops_dirty_entries_with_counted_reasons(tmp_path):
    raw = tmp_path / "raw"
    write_raw(raw)
    assets = raw / "typos" / "crates" / "typos-dict" / "assets"
    (assets / "english.csv").write_text("a\naa\nna\u00efve\n", encoding="utf-8")
    (assets / "allowed.csv").write_text(
        "nilable,used in ruby community\nbad\x01key,used\n", encoding="utf-8"
    )
    out = tmp_path / "english-words.tsv"
    stats = english.convert(raw, out, resource_format=english.RESOURCE_FORMAT_V2)
    keys = {row[0] for row in read_v2_rows(out)}
    assert "na\u00efve" not in keys
    assert "bad\x01key" not in keys
    assert stats.resource is not None
    assert stats.resource.dropped == {"non-ascii": 1, "invalid-key": 1}


def test_v2_rejects_unregistered_category():
    index = WordIndex()
    index.add("app", "unregistered-source")
    with pytest.raises(english.EnglishResourceError, match="未登记"):
        english.build_resource_lines(index)


def test_v2_rejects_entry_and_word_size_limits(tmp_path, monkeypatch):
    index = WordIndex()
    index.add("app", "cspell-software-terms")
    index.add("apple", "cspell-software-terms")

    monkeypatch.setattr(english, "MAX_RESOURCE_ENTRIES", 1)
    with pytest.raises(english.EnglishResourceError, match="MAX_ENGLISH_ENTRIES"):
        english.write_resource_v2(index, tmp_path / "english-words.tsv")

    monkeypatch.setattr(english, "MAX_RESOURCE_ENTRIES", 250_000)
    monkeypatch.setattr(english, "MAX_RESOURCE_BYTES", 32)
    with pytest.raises(english.EnglishResourceError, match="MAX_ENGLISH_FILE_BYTES"):
        english.write_resource_v2(index, tmp_path / "english-words.tsv")

    monkeypatch.setattr(english, "MAX_RESOURCE_BYTES", 16 * 1024 * 1024)
    monkeypatch.setattr(english, "MAX_WORD_BYTES", 2)
    lines, stats = english.build_resource_lines(index)
    assert lines == []
    assert stats.dropped == {"too-long": 2}


def test_v2_failed_generation_leaves_no_file(tmp_path, monkeypatch):
    raw = tmp_path / "raw"
    write_raw(raw)
    out = tmp_path / "english-words.tsv"
    monkeypatch.setattr(english, "MAX_RESOURCE_BYTES", 16)
    assert main(
        [
            "lexicon",
            "english",
            "--raw",
            str(raw),
            "--out",
            str(out),
            "--format",
            english.RESOURCE_FORMAT_V2,
        ]
    ) == 1
    assert not out.exists()


def test_v2_report_documents_fallback_frequency(tmp_path):
    raw = tmp_path / "raw"
    write_raw(raw)
    report = tmp_path / "report.md"
    english.convert(
        raw,
        tmp_path / "english-words.tsv",
        None,
        report,
        resource_format=english.RESOURCE_FORMAT_V2,
    )
    text = report.read_text(encoding="utf-8")
    assert "## 资源 v2" in text
    assert english.RESOURCE_V2_MAGIC in text
    assert english.FREQUENCY_SOURCE_RANK_FALLBACK in text


def test_cli_wires_v2_format(tmp_path):
    raw = tmp_path / "raw"
    write_raw(raw)
    out = tmp_path / "english-words.tsv"
    rc = main(
        [
            "lexicon",
            "english",
            "--raw",
            str(raw),
            "--out",
            str(out),
            "--format",
            english.RESOURCE_FORMAT_V2,
        ]
    )
    assert rc == 0
    assert out.read_text(encoding="utf-8").startswith(english.RESOURCE_V2_HEADER + "\n")


def test_versioned_writer_rejects_unsafe_header(tmp_path):
    from corpus.lexicon.common import write_versioned_tsv

    for header in ("# ok\tbad", "# 中文", "no-hash", "# a\nb"):
        with pytest.raises(ValueError):
            write_versioned_tsv(tmp_path / "x.tsv", header, [])
    with pytest.raises(ValueError):
        write_versioned_tsv(tmp_path / "y.tsv", "# ok", ["row\n"])


WORDFREQ_AUDIT_DOC = "docs/data/reports/2026-10-24-wordfreq-frequency-source-audit.md"


def read_wordfreq_fixture() -> dict[str, str]:
    """读回合成 fixture：key -> 编造的 zipf_milli。

    数值不是 wordfreq 数据；见文件头说明与审计文档 §4。
    """
    path = Path(__file__).parent / "fixtures" / "wordfreq-v2-measured-sample.tsv"
    rows = [
        line.split("\t")
        for line in path.read_text(encoding="utf-8").splitlines()
        if line and not line.startswith("#")
    ]
    header, *data = rows
    assert header == ["key", "synthetic_zipf_milli"]
    return {key: value for key, value in data}


def test_v2_frequency_source_stays_rank_fallback_until_wordfreq_unblocks(tmp_path):
    """wordfreq 频率源审计未通过（见审计文档），v2 只能产出 rank-fallback。

    接线成功后本测试必须与审计文档、dictionaries.toml 许可收敛、Rust 配对校验一起改。
    """
    raw = tmp_path / "raw"
    write_raw(raw)
    out = tmp_path / "english-words.tsv"
    english.convert(
        raw, out, None, None, resource_format=english.RESOURCE_FORMAT_V2
    )
    rows = read_v2_rows(out)
    assert rows

    for _key, _display, frequency_milli, source, _provenance, _categories in rows:
        assert frequency_milli == english.UNKNOWN_FREQUENCY
        assert source == english.FREQUENCY_SOURCE_RANK_FALLBACK
        assert source != "wordfreq"

    measured = read_wordfreq_fixture()
    shared = [row for row in rows if row[0] in measured]
    assert shared, "fixture key 必须与转换产出有交集，否则测试失效"
    for key, _display, frequency_milli, source, _provenance, _categories in shared:
        assert measured[key] != english.UNKNOWN_FREQUENCY
        assert frequency_milli == english.UNKNOWN_FREQUENCY
        assert source == english.FREQUENCY_SOURCE_RANK_FALLBACK


def test_english_words_asset_license_still_blocks_measured_frequency():
    """english-words 仍是 MIT/asset；接入 CC-BY-SA 数据必须同步改这里与审计文档。"""
    dictionaries = (Path(__file__).parents[3] / "dictionaries.toml").read_text(
        encoding="utf-8"
    )
    block = dictionaries.split('id = "english-words"', 1)
    assert len(block) == 2, "dictionaries.toml 缺少 english-words 资产"
    body = block[1].split("[[", 1)[0]

    assert 'license = "MIT"' in body
    assert 'delivery = "asset"' in body
    assert "CC-BY-SA-4.0" not in dictionaries
    assert "wordfreq" not in dictionaries

    audit = Path(__file__).parents[3].parent / WORDFREQ_AUDIT_DOC
    assert audit.is_file(), f"审计依据缺失：{WORDFREQ_AUDIT_DOC}"
