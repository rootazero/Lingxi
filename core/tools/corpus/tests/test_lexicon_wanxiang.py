from pathlib import Path

import pytest

from corpus.cli import main
from corpus.lexicon import wanxiang

HEADER = "# Rime dictionary\n# encoding: utf-8\n---\nname: test\nversion: \"LTS\"\nsort: by_weight\n...\n"


def write_dicts(raw: Path, files: dict[str, str]) -> None:
    """把 fixture 写成 <raw>/rime-wanxiang/dicts/<name>.dict.yaml。"""
    directory = raw.joinpath(*wanxiang.DICT_DIR)
    directory.mkdir(parents=True, exist_ok=True)
    for name, body in files.items():
        (directory / f"{name}{wanxiang.SUFFIX}").write_text(HEADER + body, encoding="utf-8")


def read_dict(path: Path) -> list[str]:
    return path.read_text(encoding="utf-8").split("\n")


def test_normalize_weight_boundaries():
    assert wanxiang.normalize_weight("716") == ("716", None)
    assert wanxiang.normalize_weight(" 716 ") == ("716", None)
    assert wanxiang.normalize_weight("6N") == ("6", wanxiang.NORMALIZED_SUFFIX)
    assert wanxiang.normalize_weight("720N") == ("720", wanxiang.NORMALIZED_SUFFIX)
    assert wanxiang.normalize_weight("10s") == ("10", wanxiang.NORMALIZED_SUFFIX)
    assert wanxiang.normalize_weight("") == ("0", wanxiang.NORMALIZED_MISSING)
    assert wanxiang.normalize_weight("   ") == ("0", wanxiang.NORMALIZED_MISSING)
    # 语义未知的权重不猜：小数、裸字母、带千分位都丢弃
    for bad in ("1.5", "N", "1,000", "-3"):
        assert wanxiang.normalize_weight(bad) == (None, wanxiang.REASON_BAD_WEIGHT)


def test_reject_reason_boundaries():
    assert wanxiang.reject_reason("字符串", ["zì", "fú", "chuàn"]) is None
    assert wanxiang.reject_reason("𠮷", ["jí"]) is None  # 扩展 B 仍是汉字
    assert wanxiang.reject_reason("一二三四五六七八", list("abcdefgh")) is None  # 8 个音节，刚好
    assert wanxiang.reject_reason("一二三四五六七八九", list("abcdefghi")) == (
        wanxiang.REASON_TOO_LONG
    )
    # 〇 是 U+3007、· 是 U+00B7，都不在汉字区间
    assert wanxiang.reject_reason("八五〇农场", ["bā", "wǔ", "líng"]) == wanxiang.REASON_NON_HAN
    assert wanxiang.reject_reason("李·卡斯利", ["lǐ", "kǎ", "sī", "lì"]) == (
        wanxiang.REASON_NON_HAN
    )
    assert wanxiang.reject_reason("2型糖尿病", ["èr", "xíng"]) == wanxiang.REASON_NON_HAN
    assert wanxiang.reject_reason("佛兰德斯 狗", ["fó", "lán"]) == wanxiang.REASON_WHITESPACE
    assert wanxiang.reject_reason("", ["a"]) == wanxiang.REASON_MALFORMED
    assert wanxiang.reject_reason("阿", []) == wanxiang.REASON_MALFORMED


def test_clean_file_keeps_header_good_rows_and_order(tmp_path):
    path = tmp_path / "jichu.dict.yaml"
    path.write_text(HEADER + "阿爸\tā bà\t716\n阿坝\tā bà\t207\n", encoding="utf-8")
    out = tmp_path / "out" / "jichu.dict.yaml"
    stat = wanxiang.clean_file(path, out)
    assert out.read_bytes() == path.read_bytes()  # 无异常行时逐字节相同
    assert stat.data_lines == 2
    assert stat.written == 2
    assert stat.normalized == {}
    assert stat.dropped == {}
    assert read_dict(out)[:7] == HEADER.split("\n")[:7]


def test_clean_file_rewrites_weight_suffix_and_missing_weight(tmp_path):
    path = tmp_path / "jichu.dict.yaml"
    path.write_text(
        HEADER
        + "复方丹参\tfù fāng dān shēn\t6N\n"
        + "复方碘酊\tfù fāng diǎn dǐng\t45N\n"
        + "阿妈\tā mā\t10s\n"
        + "贝克\tbèi kè\n"
        + "阿爸\tā bà\t716\n",
        encoding="utf-8",
    )
    out = tmp_path / "jichu.dict.yaml"
    stat = wanxiang.clean_file(path, out)
    body = read_dict(out)[7:]
    assert body[:5] == [
        "复方丹参\tfù fāng dān shēn\t6",
        "复方碘酊\tfù fāng diǎn dǐng\t45",
        "阿妈\tā mā\t10",
        "贝克\tbèi kè\t0",
        "阿爸\tā bà\t716",
    ]
    assert stat.normalized == {
        wanxiang.NORMALIZED_SUFFIX: 3,
        wanxiang.NORMALIZED_MISSING: 1,
    }
    assert stat.written == 5


def test_clean_file_drops_unencodable_rows_by_reason(tmp_path):
    path = tmp_path / "diming.dict.yaml"
    path.write_text(
        HEADER
        + "八五〇农场\tbā wǔ líng nóng chǎng\t10\n"
        + "李·卡斯利\tlǐ kǎ sī lì\t194\n"
        + "一二三四五六七八九\tyī èr sān sì wǔ liù qī bā jiǔ\t5\n"
        + "坏权重\tx\t1.5\n"
        + "列数不对\n"
        + "阿坝\tā bà\t10\n",
        encoding="utf-8",
    )
    out = tmp_path / "diming.dict.yaml"
    stat = wanxiang.clean_file(path, out)
    assert read_dict(out)[7:8] == ["阿坝\tā bà\t10"]
    assert stat.dropped == {
        wanxiang.REASON_NON_HAN: 2,
        wanxiang.REASON_TOO_LONG: 1,
        wanxiang.REASON_BAD_WEIGHT: 1,
        wanxiang.REASON_MALFORMED: 1,
    }
    assert stat.written == 1
    assert stat.data_lines == 6


def test_clean_file_keeps_comments_and_blank_lines(tmp_path):
    path = tmp_path / "zi.dict.yaml"
    path.write_text(HEADER + "# 注释\n\n阿\ta\t1\n", encoding="utf-8")
    out = tmp_path / "zi.dict.yaml"
    wanxiang.clean_file(path, out)
    assert out.read_bytes() == path.read_bytes()


def test_clean_file_requires_header_terminator(tmp_path):
    path = tmp_path / "zi.dict.yaml"
    path.write_text("name: zi\n阿\ta\t1\n", encoding="utf-8")
    with pytest.raises(ValueError, match="YAML 头结束行"):
        wanxiang.clean_file(path, tmp_path / "out.yaml")


def test_convert_writes_three_files_and_report(tmp_path):
    raw = tmp_path / "raw"
    write_dicts(
        raw,
        {
            "zi": "阿\ta\t11249\n〇\tlíng\t600\n𠼞\tā\t1\n",
            "jichu": "阿爸\tā bà\t716\n贝克\tbèi kè\n",
            "diming": (
                "阿坝\tā bà\t10\n八五〇农场\tbā wǔ líng nóng chǎng\t10\n"
                "一二三四五六七八九\tyī èr sān sì wǔ liù qī bā jiǔ\t5\n"
            ),
        },
    )
    out_dir = tmp_path / "wanxiang"
    report = tmp_path / "report.md"
    stats = wanxiang.convert(raw, out_dir, report)
    assert sorted(p.name for p in out_dir.iterdir()) == [
        "diming.dict.yaml",
        "jichu.dict.yaml",
        "zi.dict.yaml",
    ]
    assert read_dict(out_dir / "zi.dict.yaml")[7:9] == ["阿\ta\t11249", "𠼞\tā\t1"]
    assert read_dict(out_dir / "jichu.dict.yaml")[8] == "贝克\tbèi kè\t0"
    assert len(stats.files) == 3
    text = report.read_text(encoding="utf-8")
    assert "万象拼音词库清洗报告" in text
    assert wanxiang.REASON_NON_HAN in text
    assert "`〇`" in text
    assert f"音节数超过 {wanxiang.MAX_SYLLABLES}" in text


def test_convert_ignores_non_whitelisted_dicts(tmp_path):
    """取用范围是固定白名单：上游新增 en / mixed / cuoyin / duoyin 之类不会被静默纳入。"""
    raw = tmp_path / "raw"
    write_dicts(
        raw,
        {
            "zi": "阿\ta\t1\n",
            "jichu": "阿爸\tā bà\t1\n",
            "diming": "阿坝\tā bà\t1\n",
            "en": "hello\th e l l o\t1\n",
            "mixed": "abc中文\tabc zhōng wén\t1\n",
            "cuoyin": "阿爸\tā bà\t1\n",
            "duoyin": "阿\tā\t1\n",
        },
    )
    out_dir = tmp_path / "wanxiang"
    stats = wanxiang.convert(raw, out_dir)
    assert wanxiang.FILE_NAMES == ("zi", "jichu", "diming")
    assert sorted(p.name for p in out_dir.iterdir()) == [
        "diming.dict.yaml",
        "jichu.dict.yaml",
        "zi.dict.yaml",
    ]
    assert [stat.name for stat in stats.files] == ["zi", "jichu", "diming"]


def test_convert_requires_all_three_dicts(tmp_path):
    raw = tmp_path / "raw"
    write_dicts(raw, {"zi": "阿\ta\t1\n"})
    with pytest.raises(FileNotFoundError, match="jichu.dict.yaml"):
        wanxiang.convert(raw, tmp_path / "out")


def test_cli_cleans_dicts_and_writes_report(tmp_path, capsys):
    raw = tmp_path / "raw"
    write_dicts(
        raw,
        {
            "zi": "阿\ta\t1\n",
            "jichu": "复方丹参\tfù fāng dān shēn\t6N\n",
            "diming": "阿坝\tā bà\t10\n",
        },
    )
    out_dir = tmp_path / "wanxiang"
    report = tmp_path / "report.md"
    rc = main(
        [
            "lexicon",
            "wanxiang",
            "--raw",
            str(raw),
            "--out",
            str(out_dir),
            "--report",
            str(report),
        ]
    )
    assert rc == 0
    assert read_dict(out_dir / "jichu.dict.yaml")[7] == "复方丹参\tfù fāng dān shēn\t6"
    assert "rows written from 3 files" in capsys.readouterr().out
    assert report.exists()


def test_cli_errors_when_dicts_are_missing(tmp_path, capsys):
    out_dir = tmp_path / "wanxiang"
    rc = main(["lexicon", "wanxiang", "--raw", str(tmp_path), "--out", str(out_dir)])
    assert rc == 1
    assert not out_dir.exists()
    err = capsys.readouterr().err
    assert "zi.dict.yaml" in err
    assert str(tmp_path.joinpath(*wanxiang.DICT_DIR)) in err
