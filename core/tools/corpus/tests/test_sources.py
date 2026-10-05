from pathlib import Path

from lingxi_corpus.sources import load_sources

ROOT = Path(__file__).resolve().parents[1]


def test_pinned_sources_are_present():
    sources = {s.name: s for s in load_sources(ROOT / "sources.toml")}
    assert set(sources) == {"wikipedia", "lccc", "rime-ice", "pinyin-data", "phrase-pinyin-data"}
    assert sources["wikipedia"].revision == "b04c8d1ceb2f5cd4588862100d08de323dccfbaa"
    assert len(sources["wikipedia"].files) == 6
    assert sources["lccc"].revision == "5bd582fa28cd7143f2f9c852e08e23089d677c44"
    assert sources["rime-ice"].revision == "158d8a218b974383336d4e2e7c919affc570d410"
    assert sources["rime-ice"].kind == "git"
    assert sources["rime-ice"].license == "GPL-3.0-only"


def test_unknown_kind_is_rejected(tmp_path):
    bad = tmp_path / "s.toml"
    bad.write_text('[x]\nkind = "ftp"\nrepo = "a"\nrevision = "b"\nfiles = []\nlicense = "MIT"\n')
    try:
        load_sources(bad)
    except ValueError as e:
        assert "ftp" in str(e)
    else:
        raise AssertionError("expected ValueError")
