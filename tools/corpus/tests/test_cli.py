from lingxi_corpus.cli import main


def test_clean_wiki_errors_when_raw_has_no_parquet(tmp_path, capsys):
    out = tmp_path / "out.txt"
    rc = main(["clean-wiki", "--raw", str(tmp_path), "--out", str(out)])
    assert rc == 1
    assert not out.exists()
    err = capsys.readouterr().err
    assert "*.parquet" in err
    assert str(tmp_path / "wikipedia") in err


def test_clean_lccc_errors_when_raw_has_no_jsonl_gz(tmp_path, capsys):
    out = tmp_path / "out.txt"
    rc = main(["clean-lccc", "--raw", str(tmp_path), "--out", str(out)])
    assert rc == 1
    assert not out.exists()
    err = capsys.readouterr().err
    assert "*.jsonl.gz" in err
    assert str(tmp_path / "lccc") in err
