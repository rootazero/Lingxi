from pathlib import Path

import pytest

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


def test_cli_requires_explicit_unicode_inputs_without_network(tmp_path, capsys):
    out = tmp_path / "emoji-annotations.tsv"
    notice = tmp_path / "NOTICE-emoji.txt"

    assert emoji.convert(tmp_path / "raw", tmp_path / "overrides.tsv", out, notice) == 1
    assert not out.exists()
    assert not notice.exists()
    assert "unicode" in capsys.readouterr().err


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
