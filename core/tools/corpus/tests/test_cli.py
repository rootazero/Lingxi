from corpus import cli
from corpus.cli import main
from corpus.lexicon import emoji


def test_emoji_cli_reports_invalid_raw_path(tmp_path, capsys):
    raw = tmp_path / "raw-file"
    raw.write_text("not a directory", encoding="utf-8")
    rc = main(
        [
            "lexicon",
            "emoji",
            "--download",
            "--raw",
            str(raw),
            "--overrides",
            str(tmp_path / "overrides.tsv"),
            "--out",
            str(tmp_path / "emoji.tsv"),
            "--notice",
            str(tmp_path / "NOTICE.txt"),
        ]
    )
    assert rc == 1
    assert "error: failed to prepare emoji download directory" in capsys.readouterr().err


def test_emoji_cli_reports_download_resource_error(tmp_path, monkeypatch, capsys):
    def fail_download(_raw):
        raise emoji.EmojiResourceError("injected download failure")

    monkeypatch.setattr(cli.emoji, "download_sources", fail_download)
    rc = main(
        [
            "lexicon",
            "emoji",
            "--download",
            "--raw",
            str(tmp_path / "raw"),
            "--overrides",
            str(tmp_path / "overrides.tsv"),
            "--out",
            str(tmp_path / "emoji.tsv"),
            "--notice",
            str(tmp_path / "NOTICE.txt"),
        ]
    )
    assert rc == 1
    assert "error: injected download failure" in capsys.readouterr().err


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
