import hashlib
from pathlib import Path

import pytest

from corpus import cli
from corpus.lexicon import emoji


CLDR_ZH = """<?xml version="1.0"?>
<ldml xmlns="urn:unicode:ldml">
  <annotations>
    <annotation cp="😄" type="tts">笑脸</annotation>
    <annotation cp="😄">哈哈|笑</annotation>
    <annotation cp="😊" type="tts">高兴</annotation>
    <annotation cp="😊">开心|高兴</annotation>
    <annotation cp="🐶" type="tts">狗</annotation>
    <annotation cp="🐶">可爱|狗</annotation>
    <annotation cp="❤️" type="tts">红心</annotation>
    <annotation cp="A">字母</annotation>
    <annotation cp="👨‍👩‍👧‍👦">家庭</annotation>
  </annotations>
</ldml>
"""

CLDR_EN = """<ldml xmlns="urn:unicode:ldml">
  <annotations>
    <annotation cp="😀">smile|grinning</annotation>
    <annotation cp="😊">smile|happy</annotation>
    <annotation cp="😀" type="tts">grinning face</annotation>
    <annotation cp="👌" type="tts">OK hand</annotation>
    <annotation cp="👌">OK|hand</annotation>
    <annotation cp="❤️">red heart|love</annotation>
  </annotations>
</ldml>
"""

EMOJI_TEST = """# emoji-test.txt fixture
1F300 ; fully-qualified # 🌀 cyclone
1F349 ; fully-qualified # 🍉 watermelon
1F42E ; fully-qualified # 🐮 cow face
1F436 ; fully-qualified # 🐶 dog face
1F44C ; fully-qualified # 👌 OK hand
1F4B3 ; fully-qualified # 💳 credit card
1F600 ; fully-qualified # 😀 grinning face
1F604 ; fully-qualified # 😄 grinning face with smiling eyes
1F60A ; fully-qualified # 😊 smiling face with smiling eyes
1F642 ; unqualified # 🙂 slightly smiling face
1F468 200D 1F469 200D 1F467 200D 1F466 ; fully-qualified # 👨‍👩‍👧‍👦 family
1FAE5 ; fully-qualified # 🫥 dotted line face
1FAC2 ; fully-qualified # 🫂 people hugging
2764 FE0F ; fully-qualified # ❤️ red heart
2764 ; unqualified # ❤ red heart
"""

OVERRIDES = """# product-reviewed source word to preferred emoji
哈哈\t😄
高兴\t😊
可爱\t🐶
水果\t🍉
拥抱\t🫂
信用卡\t💳
牛\t🐮
ok\t👌
"""


def write_raw(raw: Path) -> None:
    directory = raw / "unicode"
    directory.mkdir(parents=True)
    (directory / "cldr-zh.xml").write_text(CLDR_ZH, encoding="utf-8")
    (directory / "cldr-en.xml").write_text(CLDR_EN, encoding="utf-8")
    (directory / "emoji-test.txt").write_text(EMOJI_TEST, encoding="utf-8")


def fixture_sources(raw: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    directory = raw / "unicode"
    monkeypatch.setattr(
        emoji,
        "SOURCE_FILES",
        {
            name: ("fixture", emoji.sha256(directory / name))
            for name in ("cldr-zh.xml", "cldr-en.xml", "emoji-test.txt")
        },
    )


def test_runtime_sequence_table_is_sorted_and_uses_generator_format():
    path = Path(__file__).resolve().parents[3] / "crates/engine/src/emoji/official.rs"
    text = path.read_text(encoding="utf-8")
    values = emoji.parse_runtime_sequence_table(text)

    assert len(values) == 3773
    assert values == sorted(set(values))
    assert set(emoji.parse_emoji_test(EMOJI_TEST)).issubset(values)
    assert emoji.render_runtime_sequence_table(values) == text


def test_generator_limits_match_runtime_contract():
    assert emoji.MAX_EMOJI_FILE_BYTES == 8 * 1024 * 1024
    assert emoji.MAX_EMOJI_ENTRIES == 200_000
    assert emoji.MAX_EMOJI_WORD_BYTES == 256
    assert emoji.MAX_EMOJI_BYTES == 64


def test_generator_rejects_field_and_resource_boundaries(monkeypatch):
    valid_word = "a" * 256
    invalid_word = "a" * 257
    assert len(valid_word.encode("utf-8")) == 256
    assert len(invalid_word.encode("utf-8")) == 257
    monkeypatch.setattr(emoji, "MAX_EMOJI_WORD_BYTES", 256)
    emoji.validate_resource_rows([f"{valid_word}\t😄"])
    with pytest.raises(emoji.EmojiResourceError, match="word exceeds"):
        emoji.validate_resource_rows([f"{invalid_word}\t😄"])

    monkeypatch.setattr(emoji, "MAX_EMOJI_BYTES", 4)
    emoji.validate_resource_rows(["ok\t😄"])
    monkeypatch.setattr(emoji, "MAX_EMOJI_BYTES", 3)
    with pytest.raises(emoji.EmojiResourceError, match="emoji exceeds"):
        emoji.validate_resource_rows(["ok\t😄"])

    monkeypatch.setattr(emoji, "MAX_EMOJI_ENTRIES", 1)
    with pytest.raises(emoji.EmojiResourceError, match="more than 1 entries"):
        emoji.validate_resource_rows(["a\t😄", "b\t😄"])

    monkeypatch.setattr(emoji, "MAX_EMOJI_ENTRIES", 200_000)
    monkeypatch.setattr(emoji, "MAX_EMOJI_BYTES", 64)
    monkeypatch.setattr(emoji, "MAX_EMOJI_FILE_BYTES", 30)
    with pytest.raises(emoji.EmojiResourceError, match="over the 30-byte limit"):
        emoji.validate_resource_rows(["ok\t😄"])


def test_cli_requires_explicit_unicode_inputs_without_network(tmp_path, capsys, monkeypatch):
    out = tmp_path / "emoji-annotations.tsv"
    notice = tmp_path / "NOTICE-emoji.txt"
    called = False

    def fail_download(_raw):
        nonlocal called
        called = True
        raise AssertionError("normal emoji conversion must not download")

    monkeypatch.setattr(emoji, "download_sources", fail_download)
    assert cli.main([
        "lexicon", "emoji",
        "--raw", str(tmp_path / "raw"),
        "--overrides", str(tmp_path / "overrides.tsv"),
        "--out", str(out),
        "--notice", str(notice),
    ]) == 1
    assert not called
    assert not out.exists()
    assert not notice.exists()
    assert "unicode" in capsys.readouterr().err




def test_search_resource_contract_and_curated_aliases(tmp_path, monkeypatch):
    raw = tmp_path / "raw"
    write_raw(raw)
    fixture_sources(raw, monkeypatch)
    aliases = tmp_path / "search-aliases.tsv"
    aliases.write_text("xiao\t😂\npizza\t🍕\nyoujiantou\t→\n", encoding="utf-8")
    symbols = tmp_path / "symbols.tsv"
    symbols.write_text(
        "id\tcategory\tzh\ten\taliases\ttext\n"
        "2192\tarrow\t右箭头\tright arrow\tyoujiantou|arrow\t→\n",
        encoding="utf-8",
    )
    rows = emoji.build_search_rows(raw / "unicode", aliases, symbols)
    assert rows == sorted(rows, key=lambda row: row.split("\t", 1)[0])
    assert all(len(row.split("\t")) == 6 for row in rows)
    assert all(len(field.encode("utf-8")) <= 512 for row in rows for field in row.split("\t"))
    by_alias = {row.split("\t")[4].split("|")[0]: row for row in rows}
    assert by_alias["xiao"].split("\t")[-1] == "😂"
    assert by_alias["pizza"].split("\t")[-1] == "🍕"
    assert by_alias["youjiantou"].split("\t")[-1] == "→"


def test_normal_conversion_does_not_download_missing_or_stale_sources(tmp_path, monkeypatch):
    raw = tmp_path / "raw"
    directory = raw / "unicode"
    directory.mkdir(parents=True)
    for name in ("cldr-zh.xml", "cldr-en.xml", "emoji-test.txt"):
        (directory / name).write_text("stale", encoding="utf-8")
    out = tmp_path / "emoji-annotations.tsv"
    notice = tmp_path / "NOTICE-emoji.txt"
    called = False

    def fail_download(_raw):
        nonlocal called
        called = True
        raise AssertionError("normal emoji conversion must not download")

    monkeypatch.setattr(emoji, "download_sources", fail_download)
    assert cli.main([
        "lexicon", "emoji",
        "--raw", str(raw),
        "--overrides", str(tmp_path / "overrides.tsv"),
        "--out", str(out),
        "--notice", str(notice),
    ]) == 1
    assert not called
    assert not out.exists()
    assert not notice.exists()


def test_cli_download_is_explicit_and_called_once(tmp_path, monkeypatch):
    calls = []

    def record_download(raw):
        calls.append(raw)
        raise emoji.EmojiResourceError("download stopped by test")

    monkeypatch.setattr(emoji, "download_sources", record_download)
    status = cli.main([
        "lexicon", "emoji", "--download",
        "--raw", str(tmp_path / "raw"),
        "--overrides", str(tmp_path / "overrides.tsv"),
        "--out", str(tmp_path / "emoji-annotations.tsv"),
        "--notice", str(tmp_path / "NOTICE-emoji.txt"),
    ])
    assert status == 1
    assert calls == [tmp_path / "raw"]


def test_emoji_pack_target_is_offline_and_download_is_explicit():
    makefile = Path(__file__).resolve().parents[3] / "Makefile"
    text = makefile.read_text(encoding="utf-8")
    assert "emoji-pack: dirs" in text
    emoji_pack = text.split("emoji-pack: dirs", 1)[1].split("\n\n", 1)[0]
    assert "--download" not in emoji_pack
    assert "emoji-download" in text



def test_xml_namespace_and_emoji_test_filter_preserve_sequences(tmp_path, monkeypatch):
    raw = tmp_path / "raw"
    write_raw(raw)
    fixture_sources(raw, monkeypatch)
    (tmp_path / "overrides.tsv").write_text(OVERRIDES, encoding="utf-8")

    rows, hashes = emoji.build_rows(raw / "unicode", tmp_path / "overrides.tsv")

    table = dict(row.split("\t") for row in rows)
    assert table["笑脸"] == "😄"
    assert table["red heart"] == "❤️"
    assert table["家庭"] == "👨‍👩‍👧‍👦"
    assert "字母" not in table
    assert "❤" not in [value for value in table.values() if value != "❤️"]
    assert hashes["cldr-zh.xml"]
    assert hashes["cldr-en.xml"]
    assert hashes["emoji-test.txt"]


def test_short_name_wins_then_annotation_and_codepoint_order_is_stable(tmp_path, monkeypatch):
    raw = tmp_path / "raw"
    write_raw(raw)
    fixture_sources(raw, monkeypatch)
    (tmp_path / "overrides.tsv").write_text(OVERRIDES, encoding="utf-8")

    rows, _ = emoji.build_rows(raw / "unicode", tmp_path / "overrides.tsv")
    table = dict(row.split("\t") for row in rows)

    assert table["ok"] == "👌"
    # Both CLDR records mention "smile"; the first annotation wins deterministically.
    assert table["smile"] == "😀"
    # An exact short name outranks an earlier keyword annotation.
    assert table["happy"] == "😊"


def test_product_overrides_cover_fixed_examples(tmp_path, monkeypatch):
    raw = tmp_path / "raw"
    write_raw(raw)
    fixture_sources(raw, monkeypatch)
    overrides = tmp_path / "overrides.tsv"
    overrides.write_text(OVERRIDES, encoding="utf-8")
    rows, _ = emoji.build_rows(raw / "unicode", overrides)
    table = dict(row.split("\t") for row in rows)

    assert {key: table[key] for key in ("哈哈", "高兴", "可爱", "水果", "拥抱", "信用卡", "牛", "ok")} == {
        "哈哈": "😄",
        "高兴": "😊",
        "可爱": "🐶",
        "水果": "🍉",
        "拥抱": "🫂",
        "信用卡": "💳",
        "牛": "🐮",
        "ok": "👌",
    }


def test_output_header_and_notice_record_hashes(tmp_path, monkeypatch):
    raw = tmp_path / "raw"
    write_raw(raw)
    fixture_sources(raw, monkeypatch)
    overrides = tmp_path / "overrides.tsv"
    overrides.write_text(OVERRIDES, encoding="utf-8")
    out = tmp_path / "out.tsv"
    notice = tmp_path / "NOTICE-emoji.txt"

    assert emoji.convert(raw, overrides, out, notice) == 0
    text = out.read_text(encoding="utf-8")
    assert emoji.RESOURCE_HEADER == "# lingxi-emoji-resource-v1 word emoji"
    assert text.startswith(emoji.RESOURCE_HEADER + "\n")
    notice_text = notice.read_text(encoding="utf-8")
    assert "UNICODE LICENSE V3" in notice_text
    for name in ("cldr-zh.xml", "cldr-en.xml", "emoji-test.txt"):
        assert name in notice_text
        assert emoji.sha256(raw / "unicode" / name) in notice_text


def test_duplicate_override_and_invalid_rows_fail_closed(tmp_path, monkeypatch):
    raw = tmp_path / "raw"
    write_raw(raw)
    fixture_sources(raw, monkeypatch)
    overrides = tmp_path / "overrides.tsv"
    overrides.write_text("ok\t👌\nok\t😀\n", encoding="utf-8")

    with pytest.raises(emoji.EmojiResourceError, match="duplicate"):
        emoji.build_rows(raw / "unicode", overrides)

    overrides.write_text("\t👌\n", encoding="utf-8")
    with pytest.raises(emoji.EmojiResourceError, match="empty"):
        emoji.build_rows(raw / "unicode", overrides)


def test_convert_normalizes_expected_errors_and_removes_stale_pair(tmp_path, monkeypatch, capsys):
    raw = tmp_path / "raw"
    write_raw(raw)
    fixture_sources(raw, monkeypatch)
    out = tmp_path / "out.tsv"
    notice = tmp_path / "NOTICE.txt"
    out.write_text("stale resource", encoding="utf-8")
    notice.write_text("stale notice", encoding="utf-8")

    assert emoji.convert(raw, tmp_path / "missing.tsv", out, notice) == 1
    assert not out.exists()
    assert not notice.exists()
    assert "error:" in capsys.readouterr().err


def test_convert_cleans_pair_when_notice_rendering_fails(tmp_path, monkeypatch, capsys):
    raw = tmp_path / "raw"
    write_raw(raw)
    fixture_sources(raw, monkeypatch)
    overrides = tmp_path / "overrides.tsv"
    overrides.write_text(OVERRIDES, encoding="utf-8")
    out = tmp_path / "out.tsv"
    notice = tmp_path / "NOTICE.txt"
    out.write_text("stale resource", encoding="utf-8")
    notice.write_text("stale notice", encoding="utf-8")

    def fail_license():
        raise OSError("injected notice failure")

    monkeypatch.setattr(emoji, "_license_text", fail_license)
    assert emoji.convert(raw, overrides, out, notice) == 1
    assert not out.exists()
    assert not notice.exists()
    assert "injected notice failure" in capsys.readouterr().err


def test_convert_cleans_pair_when_commit_fails(tmp_path, monkeypatch, capsys):
    raw = tmp_path / "raw"
    write_raw(raw)
    fixture_sources(raw, monkeypatch)
    overrides = tmp_path / "overrides.tsv"
    overrides.write_text(OVERRIDES, encoding="utf-8")
    out = tmp_path / "out.tsv"
    notice = tmp_path / "NOTICE.txt"
    out.write_text("stale resource", encoding="utf-8")
    notice.write_text("stale notice", encoding="utf-8")
    writes = 0
    original_write_temp = emoji._write_temp

    def fail_second_write(path, text):
        nonlocal writes
        writes += 1
        if writes == 2:
            raise OSError("injected commit failure")
        original_write_temp(path, text)

    monkeypatch.setattr(emoji, "_write_temp", fail_second_write)
    assert emoji.convert(raw, overrides, out, notice) == 1
    assert not out.exists()
    assert not notice.exists()
    assert not list(tmp_path.glob(".*.tmp"))
    assert "injected commit failure" in capsys.readouterr().err


def test_download_is_timeout_bounded_streamed_and_cleans_temps(tmp_path, monkeypatch):
    payload = b"fixture payload"
    digest = hashlib.sha256(payload).hexdigest()
    monkeypatch.setattr(emoji, "SOURCE_FILES", {"emoji-test.txt": ("fixture", digest)})
    monkeypatch.setattr(emoji, "DOWNLOAD_CHUNK_BYTES", 4)
    seen = {"timeout": None, "sizes": []}

    class Response:
        def __init__(self):
            self.offset = 0

        def __enter__(self):
            return self

        def __exit__(self, *_args):
            return False

        def read(self, size=-1):
            seen["sizes"].append(size)
            if self.offset == len(payload):
                return b""
            chunk = payload[self.offset : self.offset + size]
            self.offset += len(chunk)
            return chunk

    def open_url(_url, timeout):
        seen["timeout"] = timeout
        return Response()

    monkeypatch.setattr(emoji.urllib.request, "urlopen", open_url)
    emoji.download_sources(tmp_path)
    assert seen["timeout"] == emoji.DOWNLOAD_TIMEOUT_SECONDS
    assert seen["sizes"] == [4, 4, 4, 4, 4]
    assert (tmp_path / "unicode/emoji-test.txt").read_bytes() == payload
    assert not list((tmp_path / "unicode").glob("*.tmp"))


def test_download_rejects_oversized_response_and_cleans_temp(tmp_path, monkeypatch):
    payload = b"too large"
    digest = hashlib.sha256(payload).hexdigest()
    monkeypatch.setattr(emoji, "SOURCE_FILES", {"emoji-test.txt": ("fixture", digest)})
    monkeypatch.setattr(emoji, "MAX_DOWNLOAD_BYTES", 4)

    class Response:
        def __enter__(self):
            return self

        def __exit__(self, *_args):
            return False

        def read(self, size=-1):
            return payload

    monkeypatch.setattr(emoji.urllib.request, "urlopen", lambda _url, timeout: Response())
    with pytest.raises(emoji.EmojiResourceError, match="over the 4-byte limit"):
        emoji.download_sources(tmp_path)
    assert not (tmp_path / "unicode/emoji-test.txt").exists()
    assert not list((tmp_path / "unicode").glob("*.tmp"))


def test_download_normalizes_raw_directory_setup_error(tmp_path):
    raw_file = tmp_path / "raw-file"
    raw_file.write_text("not a directory", encoding="utf-8")

    with pytest.raises(emoji.EmojiResourceError, match="failed to prepare emoji download directory"):
        emoji.download_sources(raw_file)


def test_download_normalizes_cached_file_hash_error(tmp_path, monkeypatch):
    directory = tmp_path / "unicode"
    directory.mkdir()
    cached = directory / "emoji-test.txt"
    cached.write_text("cached", encoding="utf-8")
    monkeypatch.setattr(
        emoji,
        "SOURCE_FILES",
        {"emoji-test.txt": ("fixture", "not-the-cached-hash")},
    )

    def fail_hash(_path):
        raise OSError("injected cached hash failure")

    monkeypatch.setattr(emoji, "sha256", fail_hash)
    with pytest.raises(emoji.EmojiResourceError, match="failed to inspect cached emoji source"):
        emoji.download_sources(tmp_path)


def test_repeated_generation_is_byte_stable(tmp_path, monkeypatch):
    raw = tmp_path / "raw"
    write_raw(raw)
    fixture_sources(raw, monkeypatch)
    overrides = tmp_path / "overrides.tsv"
    overrides.write_text(OVERRIDES, encoding="utf-8")
    first = tmp_path / "first.tsv"
    second = tmp_path / "second.tsv"

    emoji.convert(raw, overrides, first, tmp_path / "first-notice.txt")
    emoji.convert(raw, overrides, second, tmp_path / "second-notice.txt")

    assert first.read_bytes() == second.read_bytes()
    assert (tmp_path / "first-notice.txt").read_bytes() == (tmp_path / "second-notice.txt").read_bytes()


def test_cli_generates_both_resources_and_removes_stale_search_on_failure(tmp_path, monkeypatch):
    raw = tmp_path / "raw"
    write_raw(raw)
    fixture_sources(raw, monkeypatch)
    overrides = tmp_path / "overrides.tsv"
    overrides.write_text(OVERRIDES, encoding="utf-8")
    aliases = tmp_path / "aliases.tsv"
    aliases.write_text("xiao\t😂\n", encoding="utf-8")
    symbols = tmp_path / "symbols.tsv"
    symbols.write_text("2192\tarrow\t右箭头\tright arrow\tyoujiantou\t→\n", encoding="utf-8")
    out, search, notice = (tmp_path / name for name in ("emoji.tsv", "search.tsv", "NOTICE.txt"))
    args = ["lexicon", "emoji", "--raw", str(raw), "--overrides", str(overrides),
            "--search-aliases", str(aliases), "--symbols", str(symbols), "--search-out", str(search),
            "--out", str(out), "--notice", str(notice)]
    assert cli.main(args) == 0
    assert out.read_text().startswith(emoji.RESOURCE_HEADER + "\n")
    assert search.read_text().startswith(emoji.SEARCH_RESOURCE_HEADER + "\n")
    rows = search.read_text().splitlines()[1:]
    assert [row.split("\t")[0] for row in rows] == sorted(row.split("\t")[0] for row in rows)
    symbols.write_text("broken\n", encoding="utf-8")
    assert cli.main(args) == 1
    assert not out.exists()
    assert not search.exists()
    assert not notice.exists()


def test_product_recommendations_include_requested_chinese_phrases(tmp_path, monkeypatch):
    raw = tmp_path / "raw"
    write_raw(raw)
    sequences = raw / "unicode/emoji-test.txt"
    sequences.write_text(EMOJI_TEST + "1F44D ; fully-qualified # 👍 thumbs up\n1F382 ; fully-qualified # 🎂 birthday cake\n", encoding="utf-8")
    fixture_sources(raw, monkeypatch)
    overrides = Path(__file__).resolve().parents[3] / "assets/emoji/emoji-overrides.tsv"
    rows, _ = emoji.build_rows(raw / "unicode", overrides)
    by_word = dict(row.split("\t", 1) for row in rows)
    assert by_word["开心"] == "😊"
    assert by_word["点赞"] == "👍"
    assert by_word["生日快乐"] == "🎂"
