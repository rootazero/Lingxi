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


def test_heldout_errors_when_input_is_missing(tmp_path, capsys):
    missing = tmp_path / "missing.txt"
    train = tmp_path / "train.txt"
    heldout = tmp_path / "heldout.txt"
    rc = main(
        [
            "heldout",
            "--input",
            str(missing),
            "--train",
            str(train),
            "--heldout",
            str(heldout),
        ]
    )
    assert rc == 1
    assert not train.exists()
    assert not heldout.exists()
    err = capsys.readouterr().err
    assert "error: input file not found" in err
    assert str(missing) in err
