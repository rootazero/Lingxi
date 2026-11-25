use dict::wubi::{Wubi86Row, Wubi86Table};

fn row(code: &str, text: &str, weight: u32) -> Wubi86Row {
    Wubi86Row {
        code: code.into(),
        text: text.into(),
        weight,
    }
}

#[test]
fn wubi_exact_and_strict_prefix() -> Result<(), Box<dyn std::error::Error>> {
    let rows = [
        row("a", "工", 1),
        row("a", "式", 9),
        row("aa", "工", 8),
        row("aa", "㐀", 7),
        row("ab", "工人", 6),
        row("ab", "工人", 3),
    ];
    let table = Wubi86Table::from_bytes(Wubi86Table::encode(&rows, 1)?)?;
    assert_eq!(table.exact("a"), &rows[..2]);
    assert!(table.prefix("a").eq(&rows[2..5]));
    assert!(std::ptr::eq(
        &table.exact("aa")[0],
        table.prefix("a").next().ok_or("missing row")?
    ));
    assert!(table.exact("z").is_empty());
    assert!(table.prefix("aaaa").len() == 0);
    Ok(())
}

#[test]
fn wubi_normalizes_duplicates_and_breaks_ties_by_code_then_source()
-> Result<(), Box<dyn std::error::Error>> {
    let rows = [
        row("ab", "乙", 9),
        row("aa", "先", 1),
        row("aa", "后", 9),
        row("aa", "先", 9),
        row("ac", "先", 8),
        row("aabb", "深", 10),
    ];
    let table = Wubi86Table::from_bytes(Wubi86Table::encode(&rows, 1)?)?;
    assert_eq!(table.exact("aa"), &[rows[3].clone(), rows[2].clone()]);
    assert!(
        table
            .prefix("a")
            .eq([&rows[5], &rows[3], &rows[2], &rows[0]])
    );
    assert!(table.prefix("aab").eq(&rows[5..]));
    let normalized = [
        rows[0].clone(),
        rows[3].clone(),
        rows[2].clone(),
        rows[4].clone(),
        rows[5].clone(),
    ];
    assert_eq!(
        Wubi86Table::encode(&rows, 1)?,
        Wubi86Table::encode(&normalized, 1)?
    );
    // Build an independent duplicate-bearing section from single-row payloads
    // so loader normalization is covered even after the encoder canonicalizes.
    let mut body = vec![1, 0, 86, 0];
    body.extend_from_slice(&(rows.len() as u32).to_le_bytes());
    for row in &rows {
        let bytes = Wubi86Table::encode(std::slice::from_ref(row), 1)?;
        let container = format::Container::from_vec(bytes)?;
        body.extend_from_slice(&container.require(*b"W86T")?[8..]);
    }
    let mut writer = format::Writer::new(format::Kind::Wubi86, 1, 0);
    writer.add_bytes(*b"W86T", body);
    let decoded = Wubi86Table::from_bytes(writer.finish())?;
    assert_eq!(decoded.exact("aa"), table.exact("aa"));
    assert!(decoded.prefix("a").eq(table.prefix("a")));
    Ok(())
}

#[test]
fn wubi_rejects_invalid_sections() -> Result<(), Box<dyn std::error::Error>> {
    use format::{Kind, Writer};
    let good = Wubi86Table::encode(&[row("a", "工", 1)], 99)?;
    // Header: 32 bytes. Section entry at 32, offset at 40 and length at 48.
    let start = u64::from_le_bytes(good[40..48].try_into()?) as usize;
    let section = &good[start..];
    let make = |kind, hash, tags: &[[u8; 4]]| {
        let mut writer = Writer::new(kind, 99, hash);
        for &tag in tags {
            writer.add_bytes(tag, section.to_vec());
        }
        writer.finish()
    };
    for (label, bytes) in [
        ("base kind", make(Kind::Base, 0, &[*b"W86T"])),
        ("nonzero syllable hash", make(Kind::Wubi86, 1, &[*b"W86T"])),
        (
            "duplicate section",
            make(Kind::Wubi86, 0, &[*b"W86T", *b"W86T"]),
        ),
        ("missing section", make(Kind::Wubi86, 0, &[])),
        ("wrong section", make(Kind::Wubi86, 0, &[*b"NONE"])),
    ] {
        assert!(Wubi86Table::from_bytes(bytes).is_err(), "{label}");
    }
    let mut overlap = make(Kind::Wubi86, 0, &[*b"W86T", *b"EXTR"]);
    let first_offset = overlap[40..48].to_vec();
    overlap[64..72].copy_from_slice(&first_offset);
    assert!(Wubi86Table::from_bytes(overlap).is_err(), "overlap");
    for (label, at, patch) in [
        (
            "out of bounds",
            40,
            &[0xf8, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff][..],
        ),
        ("offset inside directory", 40, &32_u64.to_le_bytes()),
        (
            "length past EOF",
            48,
            &((section.len() as u64) + 1).to_le_bytes(),
        ),
        ("version", start, &[2]),
        ("scheme", start + 2, &[87]),
        ("row count", start + 4, &[0xff; 4]),
        ("text length overflow", start + 9, &[0xff; 4]),
        ("empty text", start + 9, &[0; 4]),
        ("illegal code", start + 17, b"Z"),
        ("invalid UTF-8", start + 18, &[0xff]),
    ] {
        let mut bytes = good.clone();
        bytes[at..at + patch.len()].copy_from_slice(patch);
        assert!(Wubi86Table::from_bytes(bytes).is_err(), "{label}");
    }
    let mut misaligned = good;
    misaligned.insert(start, 0);
    misaligned[40..48].copy_from_slice(&((start as u64) + 1).to_le_bytes());
    assert!(matches!(
        Wubi86Table::from_bytes(misaligned),
        Err(dict::wubi::Wubi86Error::Format(format::Error::Misaligned(
            _
        )))
    ));
    assert!(Wubi86Table::encode(&[row("abcde", "工", 0)], 1).is_err());
    assert!(Wubi86Table::encode(&[row("a", "", 0)], 1).is_err());
    Ok(())
}

#[test]
fn base_loader_rejects_wubi_kind_even_with_base_sections_and_hash()
-> Result<(), Box<dyn std::error::Error>> {
    use format::{Container, Kind, Writer};
    let mut writer = Writer::new(Kind::Wubi86, 1, pinyin::TABLE_HASH);
    for tag in [*b"KEYS", *b"KIDX", *b"SLOT", *b"TEXT"] {
        writer.add_bytes(tag, Vec::new());
    }
    let container = Container::from_vec(writer.finish())?;
    assert!(matches!(
        dict::Dictionary::from_container(std::sync::Arc::new(container)),
        Err(dict::Error::Format(format::Error::UnknownKind(3)))
    ));
    Ok(())
}

#[test]
fn rejects_z_in_source_and_independent_wire_fixture() -> Result<(), Box<dyn std::error::Error>> {
    use format::{Kind, Writer};
    for code in ["z", "az"] {
        let mut section = vec![1, 0, 86, 0, 1, 0, 0, 0];
        section.push(code.len() as u8);
        section.extend_from_slice(&[1, 0, 0, 0, 1, 0, 0, 0]);
        section.extend_from_slice(code.as_bytes());
        section.push(b'X');
        let mut writer = Writer::new(Kind::Wubi86, 1, 0);
        writer.add_bytes(*b"W86T", section);
        assert!(
            Wubi86Table::from_bytes(writer.finish()).is_err(),
            "wire {code}"
        );
        assert!(
            Wubi86Table::encode(&[row(code, "X", 1)], 1).is_err(),
            "source {code}"
        );
    }
    let valid = [row("yyyy", "X", 1)];
    let table = Wubi86Table::from_bytes(Wubi86Table::encode(&valid, 1)?)?;
    assert_eq!(table.exact("yyyy"), &valid);
    assert!(table.prefix("yyy").eq(&valid));
    Ok(())
}

#[test]
fn checks_header_before_invalid_directory_on_both_load_paths()
-> Result<(), Box<dyn std::error::Error>> {
    use dict::wubi::Wubi86Error;
    use format::{Kind, Writer};
    use std::io::Write;
    let mut bytes = Writer::new(Kind::Wubi86, 1, 0).finish();
    bytes[12..16].copy_from_slice(&u32::MAX.to_le_bytes());
    let mut file = tempfile::NamedTempFile::new()?;
    file.write_all(&bytes)?;
    for result in [
        Wubi86Table::open(file.path()),
        Wubi86Table::from_bytes(bytes),
    ] {
        assert!(matches!(
            result,
            Err(Wubi86Error::Invalid("expected exactly one section"))
        ));
    }
    Ok(())
}
