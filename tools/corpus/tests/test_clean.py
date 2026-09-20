import gzip
import json

import pyarrow as pa
import pyarrow.parquet as pq

from lingxi_corpus.clean import clean, is_good, iter_lccc_texts, iter_wiki_texts, sentences


def fake_t2s(text: str) -> str:
    for old, new in (("這", "这"), ("體", "体"), ("話", "话"), ("嗎", "吗")):
        text = text.replace(old, new)
    return text


def test_is_good_filters_length_and_cjk_ratio():
    assert is_good("今天天气不错")
    assert not is_good("短句")
    assert not is_good("中" * 201)
    assert not is_good("abcdef中文")  # 2/8 CJK
    assert not is_good("中文占比够高abc")  # 6/9 < 0.8
    assert is_good("中文占比够高的句子啊a")  # 10/11


def test_sentences_split_convert_and_filter():
    got = list(sentences("這是繁體。第二句話！短；第三句嗎？", fake_t2s))
    assert got == ["这是繁体", "第二句话", "第三句吗"]


def test_wiki_parquet_iteration_respects_limit(tmp_path):
    table = pa.table({"id": ["1", "2", "3"], "text": ["甲", "乙", "丙"]})
    path = tmp_path / "part.parquet"
    pq.write_table(table, path)
    assert list(iter_wiki_texts([path], limit=None)) == ["甲", "乙", "丙"]
    assert list(iter_wiki_texts([path, path], limit=4)) == ["甲", "乙", "丙", "甲"]


def test_lccc_lines_are_dialogs_with_spaced_chars(tmp_path):
    path = tmp_path / "d.jsonl.gz"
    with gzip.open(path, "wt", encoding="utf-8") as f:
        f.write(json.dumps(["你 好 呀", "吃 了 吗 ？ 3 1 万"]) + "\n")
        f.write(json.dumps(["第 二 段"]) + "\n")
    assert list(iter_lccc_texts([path], limit=None)) == ["你好呀", "吃了吗？31万", "第二段"]
    assert list(iter_lccc_texts([path], limit=1)) == ["你好呀", "吃了吗？31万"]


def test_clean_dedupes_and_counts(tmp_path):
    out = tmp_path / "out.txt"
    stats = clean(["這是繁體。這是繁體。今天天气不错！", "今天天气不错。"], out, fake_t2s)
    assert out.read_text(encoding="utf-8") == "这是繁体\n今天天气不错\n"
    assert stats.docs == 2
    assert stats.sentences == 2
    assert stats.duplicates == 2
