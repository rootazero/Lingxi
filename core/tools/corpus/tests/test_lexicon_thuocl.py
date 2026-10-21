from pathlib import Path

from corpus.cli import main
from corpus.lexicon import thuocl


def write_thuocl(raw: Path, files: dict[str, str]) -> None:
    """把 fixture 写成 <raw>/thuocl/data/<文件名>。"""
    data = raw / "thuocl" / "data"
    data.mkdir(parents=True, exist_ok=True)
    for name, content in files.items():
        (data / name).write_text(content, encoding="utf-8")


def test_parse_file_keeps_word_and_drops_df(tmp_path):
    path = tmp_path / "THUOCL_IT.txt"
    path.write_text("字符串 \t 395499\n数组 \t 357924\n", encoding="utf-8")
    words, stat = thuocl.parse_file(path)
    assert words == ["字符串", "数组"]
    assert stat.category == "it"
    assert stat.lines == 2
    assert stat.malformed == 0


def test_malformed_lines_are_skipped_and_counted(tmp_path):
    path = tmp_path / "THUOCL_medical.txt"
    path.write_text("感冒 \t 12\n没有制表符\n\t 99\n   \t 5\n", encoding="utf-8")
    words, stat = thuocl.parse_file(path)
    assert words == ["感冒"]
    assert stat.lines == 4
    assert stat.malformed == 3
    assert stat.accepted == 1


def test_unencodable_entries_are_skipped_and_counted_by_reason(tmp_path):
    path = tmp_path / "THUOCL_IT.txt"
    path.write_text(
        "#define \t 100\n"
        "%d \t 99\n"
        "Android系统 \t 98\n"
        "佛兰德斯  狗 \t 97\n"
        "一二三四五六七八九 \t 96\n"
        "字符串 \t 1\n",
        encoding="utf-8",
    )
    words, stat = thuocl.parse_file(path)
    assert words == ["字符串"]
    assert stat.accepted == 1
    assert stat.skipped == {
        thuocl.REASON_NON_CHINESE: 3,  # #define、%d、Android系统
        thuocl.REASON_WHITESPACE: 1,
        thuocl.REASON_TOO_LONG: 1,
    }


def test_reject_reason_boundaries(tmp_path):
    assert thuocl.reject_reason("字符串") is None
    assert thuocl.reject_reason("𠮷") is None  # 扩展 B 仍是汉字
    assert thuocl.reject_reason("一二三四五六七八") is None  # 8 个音节，刚好
    assert thuocl.reject_reason("一二三四五六七八九") == thuocl.REASON_TOO_LONG
    assert thuocl.reject_reason("3D打印") == thuocl.REASON_NON_CHINESE
    assert thuocl.reject_reason("佛兰德斯 狗") == thuocl.REASON_WHITESPACE


def test_report_lists_skipped_entries_with_examples(tmp_path):
    raw = tmp_path / "raw"
    write_thuocl(
        raw,
        {
            "THUOCL_IT.txt": "#define \t 1\n字符串 \t 2\n",
            "THUOCL_animal.txt": "熊猫 \t 3\n",
        },
    )
    report = tmp_path / "report.md"
    thuocl.convert(raw, tmp_path / "out.tsv", report)
    text = report.read_text(encoding="utf-8")
    assert "未纳入的词条" in text
    assert "含非汉字字符" in text
    assert "`#define`" in text
    rows = (tmp_path / "out.tsv").read_text(encoding="utf-8").splitlines()
    assert rows == ["字符串\tit", "熊猫\tanimal"]


def test_collect_merges_categories_of_duplicated_words(tmp_path):
    raw = tmp_path / "raw"
    write_thuocl(
        raw,
        {
            "THUOCL_IT.txt": "字符串 \t 1\n数组 \t 2\n",
            "THUOCL_poem.txt": "数组 \t 3\n白日依山尽 \t 4\n",
        },
    )
    index, stats = thuocl.collect(raw)
    assert index.categories_of("数组") == ["it", "poem"]
    assert index.categories_of("字符串") == ["it"]
    assert stats.unique_words == 3
    assert stats.multi_file_words == 1
    assert stats.malformed == 0
    assert len(stats.files) == 2


def test_rows_are_sorted_by_utf8_bytes(tmp_path):
    raw = tmp_path / "raw"
    write_thuocl(raw, {"THUOCL_IT.txt": "字符串 \t 1\n数组 \t 2\n白日依山尽 \t 3\n𠮷 \t 4\n"})
    out = tmp_path / "out.tsv"
    thuocl.convert(raw, out)
    rows = [line.split("\t")[0] for line in out.read_text(encoding="utf-8").splitlines()]
    assert rows == sorted(rows, key=lambda word: word.encode("utf-8"))
    assert rows == ["字符串", "数组", "白日依山尽", "𠮷"]


def test_report_lists_files_counts_and_categories(tmp_path):
    raw = tmp_path / "raw"
    write_thuocl(
        raw,
        {
            "THUOCL_IT.txt": "字符串 \t 1\n坏行\n",
            "THUOCL_poem.txt": "数组 \t 2\n",
        },
    )
    report = tmp_path / "report.md"
    thuocl.convert(raw, tmp_path / "out.tsv", report)
    text = report.read_text(encoding="utf-8")
    assert "THUOCL_IT.txt" in text
    assert "THUOCL_poem.txt" in text
    assert "唯一词条总数：2" in text
    assert "格式错误行合计：1" in text
    assert "| it | 1 |" in text
    assert "| poem | 1 |" in text


def test_cli_writes_tsv_and_report(tmp_path):
    raw = tmp_path / "raw"
    write_thuocl(raw, {"THUOCL_IT.txt": "字符串 \t 1\n", "THUOCL_food.txt": "火锅 \t 2\n"})
    out = tmp_path / "out.tsv"
    report = tmp_path / "report.md"
    rc = main(
        [
            "lexicon",
            "thuocl",
            "--raw",
            str(raw),
            "--out",
            str(out),
            "--report",
            str(report),
        ]
    )
    assert rc == 0
    assert out.read_text(encoding="utf-8") == "字符串\tit\n火锅\tfood\n"
    assert report.exists()


def test_cli_errors_when_raw_has_no_thuocl_files(tmp_path, capsys):
    out = tmp_path / "out.tsv"
    rc = main(["lexicon", "thuocl", "--raw", str(tmp_path), "--out", str(out)])
    assert rc == 1
    assert not out.exists()
    err = capsys.readouterr().err
    assert "THUOCL_*.txt" in err
    assert str(tmp_path / "thuocl" / "data") in err
