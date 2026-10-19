//! Frozen v1 golden vectors shared with Swift L3WireBindingDigestV1Tests.
use format::ai_contract::digest;
use format::constants::L3_TEXT_BYTES;

#[test]
fn frozen_v1_utf8_digest_golden_vectors() {
    let vectors = [
        (
            "".to_owned(),
            "25232284e49cf2cb305f68fb5de5c5550fdbb67a966f9cf71a57fdf9c8f15411",
        ),
        (
            "abc".to_owned(),
            "4b57410519a21fe7b0ffb6c3e36d29af0169031db39ea8cceea61d3640b86c7e",
        ),
        (
            "我在这理。".to_owned(),
            "dd437dbcea46b60efe55ba0a6a4ba532cb4d5d4eed05efb8241472fffaeb7415",
        ),
        (
            "😀理。𠀀".to_owned(),
            "9601c8887f6cebefb7b9f8a89563c6007cb10b479c48b3152daadf0fc2137a90",
        ),
        (
            "😀飞祥。".to_owned(),
            "0887643a93fee04e7343284f1c8b58d4161c44a88cdc1d73a1d03d530169aa05",
        ),
        (
            "😀飞翔。".to_owned(),
            "c7a7610797075d9af07b530a43cb470bb1bcb5b208e8b68a9ae7984e79ca4022",
        ),
        (
            "𠀀".repeat(1024),
            "25a35d50b74c5a4130df392d15e5a89f0fdb746e6e5a8c421ad7c1daefc9d771",
        ),
        (
            "a".repeat(L3_TEXT_BYTES),
            "25739d217bfda915304f9a936e9075550fab9cfca1a8d3bb1ac7b934239ddec1",
        ),
    ];
    for (text, expected) in vectors {
        let actual: String = digest(text.as_bytes())
            .iter()
            .map(|byte| format!("{byte:02x}"))
            .collect();
        assert_eq!(actual, expected);
    }
    // Fingerprints bind exact UTF-8, not Swift-style canonical String equality.
    assert_ne!(digest("Å。".as_bytes()), digest("Å。".as_bytes()));
}
