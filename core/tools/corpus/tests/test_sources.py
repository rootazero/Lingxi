from pathlib import Path

import pytest

from corpus import download
from corpus.sources import Source, load_sources

ROOT = Path(__file__).resolve().parents[1]


def test_pinned_sources_are_present():
    sources = {s.name: s for s in load_sources(ROOT / "sources.toml")}
    assert set(sources) == {
        "wikipedia",
        "lccc",
        "rime-wanxiang",
        "pinyin-data",
        "phrase-pinyin-data",
        "thuocl",
        "esdb",
        "typos",
        "cspell-software-terms",
        "fineweb-2",
    }
    assert sources["fineweb-2"].kind == "hf"
    assert sources["fineweb-2"].revision == "af9c13333eb981300149d5ca60a8e9d659b276b9"
    assert sources["fineweb-2"].files == ("data/cmn_Hani/train/000_00000.parquet",)
    assert sources["fineweb-2"].license == "ODC-By-1.0"
    assert sources["wikipedia"].revision == "b04c8d1ceb2f5cd4588862100d08de323dccfbaa"
    assert len(sources["wikipedia"].files) == 6
    assert sources["lccc"].revision == "5bd582fa28cd7143f2f9c852e08e23089d677c44"
    # 万象钉在 tag v18.1.4（v18.1.4..HEAD 对 dicts/ 零差异），与 core/Makefile 的 V_WX 一致。
    assert sources["rime-wanxiang"].kind == "git"
    assert sources["rime-wanxiang"].revision == "242d79e8a04a4c42d348213bcb1ee6589dd4b8bf"
    assert sources["rime-wanxiang"].revision.startswith("242d79e8")
    assert sources["rime-wanxiang"].license == "CC-BY-4.0"
    assert tuple(sources["rime-wanxiang"].files) == ()


def test_lexicon_sources_are_pinned_and_licensed():
    sources = {s.name: s for s in load_sources(ROOT / "sources.toml")}
    assert sources["thuocl"].kind == "git"
    assert sources["thuocl"].revision == "a30ce79d895d01ab5132a5c74c29703ff7efb4cc"
    assert sources["thuocl"].license == "MIT"
    assert sources["esdb"].kind == "git"
    assert sources["esdb"].revision == "1e5b7d3a72f47a71da5d28686c1dd4b397178485"
    assert sources["esdb"].license == "MIT"
    assert sources["typos"].kind == "git"
    assert sources["typos"].revision == "b41eb62e9a8096c9ba6636e2365d3f56018a203c"
    assert sources["typos"].license == "MIT"

    raw = sources["cspell-software-terms"]
    assert raw.kind == "raw"
    assert raw.license == "MIT"
    assert raw.repo_or_url == (
        "https://raw.githubusercontent.com/streetsidesoftware/cspell-dicts/"
        "65f28f9681c3ad24947357769e7f593aea3bec12/dictionaries/software-terms/dict"
    )
    assert raw.files == (
        "softwareTerms.txt",
        "software-tools.txt",
        "networkingTerms.txt",
        "webServices.txt",
        "computing-acronyms.txt",
    )
    assert dict(raw.sha256)["softwareTerms.txt"] == (
        "b616ed2bc243ec526737c34478e1ccd6552527707398343ba40dd00ca81f5ffd"
    )


def test_unknown_kind_is_rejected(tmp_path):
    bad = tmp_path / "s.toml"
    bad.write_text('[x]\nkind = "ftp"\nrepo = "a"\nrevision = "b"\nfiles = []\nlicense = "MIT"\n')
    try:
        load_sources(bad)
    except ValueError as e:
        assert "ftp" in str(e)
    else:
        raise AssertionError("expected ValueError")


def test_raw_kind_needs_url_and_files(tmp_path):
    bad = tmp_path / "s.toml"
    bad.write_text('[x]\nkind = "raw"\nlicense = "MIT"\n')
    with pytest.raises(KeyError):
        load_sources(bad)


def test_raw_kind_downloads_files_and_writes_manifest(tmp_path, monkeypatch):
    calls: list[str] = []

    def fake_fetch(url: str, dest: Path) -> None:
        calls.append(url)
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_text("content of " + dest.name, encoding="utf-8")

    monkeypatch.setattr(download, "fetch_file", fake_fetch)
    source = Source(
        name="demo",
        kind="raw",
        repo_or_url="https://example.org/dict",
        files=("a.txt", "b.txt"),
        license="MIT",
    )
    download.download_all([source], tmp_path)
    target = tmp_path / "demo"
    assert calls == ["https://example.org/dict/a.txt", "https://example.org/dict/b.txt"]
    assert (target / "a.txt").read_text(encoding="utf-8") == "content of a.txt"
    manifest = (target / "SHA256SUMS").read_text(encoding="utf-8").splitlines()
    assert len(manifest) == 2
    assert manifest[0].endswith("  a.txt")
    assert (target / download.STAMP).exists()


def test_raw_kind_verifies_sha256(tmp_path, monkeypatch):
    def fake_fetch(url: str, dest: Path) -> None:
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_text("content", encoding="utf-8")

    monkeypatch.setattr(download, "fetch_file", fake_fetch)
    source = Source(
        name="demo",
        kind="raw",
        repo_or_url="https://example.org/dict",
        files=("a.txt",),
        license="MIT",
        sha256=(("a.txt", "00" * 32),),
    )
    with pytest.raises(ValueError, match="sha256 mismatch"):
        download.download_all([source], tmp_path)


def test_raw_kind_skips_when_unchanged(tmp_path, monkeypatch):
    calls: list[str] = []

    def fake_fetch(url: str, dest: Path) -> None:
        calls.append(url)
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_text("content of " + dest.name, encoding="utf-8")

    monkeypatch.setattr(download, "fetch_file", fake_fetch)
    source = Source(
        name="demo",
        kind="raw",
        repo_or_url="https://example.org/dict",
        files=("a.txt",),
        license="MIT",
    )
    download.download_all([source], tmp_path)
    download.download_all([source], tmp_path)
    assert calls == ["https://example.org/dict/a.txt"]
