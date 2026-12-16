import gzip
from pathlib import Path

import pyarrow as pa
import pyarrow.parquet as pq

from corpus.cli import main
from corpus.lexicon import extensions, wanxiang

# text, syllables, weight, prior, flags — the vocab-base.tsv layout.
BASE = """# vocab-base
长\tchang\t1\t0.9\t0
长\tzhang\t1\t0.5\t0
江\tjiang\t1\t0.9\t0
长江\tchang jiang\t1\t0.9\t0
佛\tfo\t1\t0.9\t0
山\tshan\t1\t0.9\t0
佛山\tfo shan\t1\t0.9\t0
大\tda\t1\t0.9\t0
桥\tqiao\t1\t0.9\t0
绿\tlv\t1\t0.9\t0
化\thua\t1\t0.9\t0
"""


def base_vocab(tmp_path: Path) -> Path:
    path = tmp_path / "vocab-base.tsv"
    path.write_text(BASE, encoding="utf-8")
    return path


def test_toneless_handles_umlaut_and_case():
    assert extensions.toneless("lu:4") == "lv"
    assert extensions.toneless("Zhong1") == "zhong"
    assert extensions.toneless("lǜ") == "lv"
    assert extensions.toneless("r5") == "r"


def test_base_vocab_reads_by_fewest_pieces_and_top_prior(tmp_path):
    vocab = extensions.BaseVocab.load(base_vocab(tmp_path))
    # 长 alone reads chang (higher prior); 长江 as one piece keeps its own reading.
    assert vocab.read("长江大桥") == "chang jiang da qiao"
    assert vocab.read("佛山大桥") == "fo shan da qiao"
    assert vocab.read("长江口") is None  # 口 unknown → unreadable title dropped
    assert vocab.encodable("lv hua")
    assert not vocab.encodable("xyz")


def test_cedict_rows_skip_variants_names_and_unencodable(tmp_path):
    vocab = extensions.BaseVocab.load(base_vocab(tmp_path))
    lines = [
        "# comment\n",
        "綠化 绿化 [lu:4 hua4] /to make green/\n",
        "長江 长江 [Chang2 Jiang1] /Yangtze River/\n",  # proper noun
        "江山 江山 [jiang1 shan1] /variant of 江山/\n",  # variant
        "大橋 大桥 [da4 qiao2] /bridge/\n",
        "大橋 大桥 [da4 qiao2] /big bridge/\n",  # duplicate
        "大 大 [da4] /big/\n",  # single char
        "化學 化学 [hua4 xue2] /chemistry/\n",  # xue not in base syllables
    ]
    assert extensions.cedict_rows(lines, vocab) == [("大桥", "da qiao"), ("绿化", "lv hua")]


def test_wiki_title_rows_filter_length_suffix_and_convert(tmp_path):
    vocab = extensions.BaseVocab.load(base_vocab(tmp_path))
    articles = [
        ("長江大橋", 5000),
        ("长江大桥", 100),  # same title after t2s: keep longest article
        ("佛山", 100),  # too short
        ("长江列表", 9000),  # composite list title
        ("长江口", 9000),  # unreadable
    ]
    t2s = {"長江大橋": "长江大桥"}.get
    rows = extensions.wiki_title_rows(articles, vocab, lambda t: t2s(t) or t, min_article_chars=3000)
    assert rows == [("长江大桥", "chang jiang da qiao")]


def test_cli_cedict_and_wiki_titles(tmp_path, capsys, monkeypatch):
    raw = tmp_path / "raw"
    cedict = raw.joinpath(*__import__("corpus.cli", fromlist=["CEDICT_FILE"]).CEDICT_FILE)
    cedict.parent.mkdir(parents=True)
    with gzip.open(cedict, "wt", encoding="utf-8") as f:
        f.write("綠化 绿化 [lu:4 hua4] /to make green/\n")
    wiki = raw / "wikipedia" / "zh"
    wiki.mkdir(parents=True)
    pq.write_table(pa.table({"title": ["佛山大桥"], "text": ["字" * 4000]}), wiki / "a.parquet")
    monkeypatch.setattr("corpus.cli.opencc_t2s", lambda: (lambda t: t))
    vocab = base_vocab(tmp_path)

    assert main(["lexicon", "cedict", "--raw", str(raw), "--base-vocab", str(vocab), "--out", str(tmp_path / "c.tsv")]) == 0
    assert (tmp_path / "c.tsv").read_text(encoding="utf-8") == "绿化\tlv hua\t1\n"
    assert main(["lexicon", "wiki-titles", "--raw", str(raw), "--base-vocab", str(vocab), "--out", str(tmp_path / "w.tsv")]) == 0
    assert (tmp_path / "w.tsv").read_text(encoding="utf-8") == "佛山大桥\tfo shan da qiao\t1\n"


def test_cli_errors_without_inputs(tmp_path, capsys):
    vocab = base_vocab(tmp_path)
    assert main(["lexicon", "cedict", "--raw", str(tmp_path), "--base-vocab", str(vocab), "--out", str(tmp_path / "c.tsv")]) == 1
    assert main(["lexicon", "wiki-titles", "--raw", str(tmp_path), "--base-vocab", str(vocab), "--out", str(tmp_path / "w.tsv")]) == 1
    assert not (tmp_path / "c.tsv").exists() and not (tmp_path / "w.tsv").exists()
    assert "run `download` first" in capsys.readouterr().err


def test_wanxiang_names_set_is_whitelisted(tmp_path):
    assert wanxiang.FILE_SETS["names"] == ("mingren", "renming", "yiren")
    directory = tmp_path.joinpath(*wanxiang.DICT_DIR)
    directory.mkdir(parents=True)
    header = "---\nname: t\n...\n"
    for name in wanxiang.NAME_FILE_NAMES:
        (directory / f"{name}{wanxiang.SUFFIX}").write_text(header + "阿炳\tā bǐng\t769\n", encoding="utf-8")
    stats = wanxiang.convert(tmp_path, tmp_path / "out", names=wanxiang.NAME_FILE_NAMES)
    assert [s.name for s in stats.files] == ["mingren", "renming", "yiren"]
    try:
        wanxiang.convert(tmp_path, tmp_path / "out2", names=("mingren",))
    except ValueError:
        pass
    else:
        raise AssertionError("non-whitelisted set accepted")
