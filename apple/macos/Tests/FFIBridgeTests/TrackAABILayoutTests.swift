import CLingxiTrackA
import RustHostBridge
import XCTest

/// Track A C ABI 布局在 Swift 侧的镜像断言。
///
/// Rust 侧同源断言在 `core/crates/ffi/tests/layout.rs` / `ai_layout.rs`；这里保证
/// Swift 导入的 C 结构体尺寸、偏移与版本常量**没有**因 header 生成或平台对齐产生漂移。
final class TrackAABILayoutTests: XCTestCase {
    func testHostConfigLayoutIsV5() {
        XCTAssertEqual(MemoryLayout<LxHostConfig>.size, 112)
        XCTAssertEqual(MemoryLayout<LxHostConfig>.alignment, 8)
        XCTAssertEqual(MemoryLayout<LxHostConfig>.offset(of: \.size), 0)
        XCTAssertEqual(MemoryLayout<LxHostConfig>.offset(of: \.version), 4)
        XCTAssertEqual(MemoryLayout<LxHostConfig>.offset(of: \.dict_path), 8)
        XCTAssertEqual(MemoryLayout<LxHostConfig>.offset(of: \.learn_dir), 24)
        XCTAssertEqual(MemoryLayout<LxHostConfig>.offset(of: \.page_size), 40)
        XCTAssertEqual(MemoryLayout<LxHostConfig>.offset(of: \.scheme), 44)
        XCTAssertEqual(MemoryLayout<LxHostConfig>.offset(of: \.jianpin_enabled), 48)
        XCTAssertEqual(MemoryLayout<LxHostConfig>.offset(of: \.max_candidates), 52)
        XCTAssertEqual(MemoryLayout<LxHostConfig>.offset(of: \.fuzzy_mask), 56)
        XCTAssertEqual(MemoryLayout<LxHostConfig>.offset(of: \.reserved0), 60)
        XCTAssertEqual(MemoryLayout<LxHostConfig>.offset(of: \.reserved1), 64)
        XCTAssertEqual(MemoryLayout<LxHostConfig>.offset(of: \.english_path), 72)
        XCTAssertEqual(MemoryLayout<LxHostConfig>.offset(of: \.emoji_path), 88)
        XCTAssertEqual(MemoryLayout<LxHostConfig>.offset(of: \.english_candidates_enabled), 104)
        XCTAssertEqual(MemoryLayout<LxHostConfig>.offset(of: \.emoji_candidates_enabled), 108)
    }

    func testCandidateLayouts() {
        XCTAssertEqual(MemoryLayout<LxCandidateV1>.size, 32)
        XCTAssertEqual(MemoryLayout<LxCandidateV1>.offset(of: \._pad), 28)

        XCTAssertEqual(MemoryLayout<LxCandidate>.size, 32)
        XCTAssertEqual(MemoryLayout<LxCandidate>.alignment, 8)
        XCTAssertEqual(MemoryLayout<LxCandidate>.offset(of: \.text), 0)
        XCTAssertEqual(MemoryLayout<LxCandidate>.offset(of: \.key_span), 16)
        XCTAssertEqual(MemoryLayout<LxCandidate>.offset(of: \.kind), 20)
        XCTAssertEqual(MemoryLayout<LxCandidate>.offset(of: \.source), 24)
        XCTAssertEqual(MemoryLayout<LxCandidate>.offset(of: \.flags), 28)
    }

    func testFrameLayouts() {
        XCTAssertEqual(MemoryLayout<LxFrameV1>.size, 112)
        XCTAssertEqual(MemoryLayout<LxCandidateV1>.size, 32)

        XCTAssertEqual(MemoryLayout<LxFrame>.size, 136)
        XCTAssertEqual(MemoryLayout<LxFrame>.alignment, 8)
        XCTAssertEqual(MemoryLayout<LxFrame>.offset(of: \.error_detail), 96)
        XCTAssertEqual(MemoryLayout<LxFrame>.offset(of: \.candidate_abi_version), 112)
        XCTAssertEqual(MemoryLayout<LxFrame>.offset(of: \.candidate_stride), 116)
        XCTAssertEqual(MemoryLayout<LxFrame>.offset(of: \.pinyin_choices_ptr), 120)
        XCTAssertEqual(MemoryLayout<LxFrame>.offset(of: \.pinyin_choices_count), 128)
        XCTAssertEqual(MemoryLayout<LxFrame>.offset(of: \.pinyin_choices_stride), 132)
    }

    func testSliceResultLayouts() {
        XCTAssertEqual(MemoryLayout<LxSliceResultV1>.size, 48)
        XCTAssertEqual(MemoryLayout<LxSliceResultV1>.alignment, 8)

        XCTAssertEqual(MemoryLayout<LxSliceResult>.size, 56)
        XCTAssertEqual(MemoryLayout<LxSliceResult>.alignment, 8)
        XCTAssertEqual(MemoryLayout<LxSliceResult>.offset(of: \.items), 40)
        XCTAssertEqual(MemoryLayout<LxSliceResult>.offset(of: \.candidate_abi_version), 48)
        XCTAssertEqual(MemoryLayout<LxSliceResult>.offset(of: \.candidate_stride), 52)
    }

    /// 版本常量与 Rust 同源；`LX_ABI_VERSION` 仍独立于 host config / candidate ABI。
    func testVersionConstants() {
        XCTAssertEqual(LX_ABI_VERSION, 1)
        XCTAssertEqual(LX_HOST_CONFIG_VERSION_V2, 2)
        XCTAssertEqual(LX_HOST_CONFIG_VERSION_V3, 3)
        XCTAssertEqual(LX_HOST_CONFIG_VERSION_V4, 4)
        XCTAssertEqual(LX_HOST_CONFIG_VERSION, 5)
        XCTAssertEqual(LX_CANDIDATE_ABI_VERSION_V1, 1)
        XCTAssertEqual(LX_CANDIDATE_ABI_VERSION, 2)
        XCTAssertEqual(LX_CAND_FLAG_ENGLISH, 1)
        XCTAssertEqual(LX_CAND_FLAGS_ALL, LX_CAND_FLAG_ENGLISH)
    }

    /// `CandidateItem.Flag.english` 是 C 常量在 `RustHostBridge`（不依赖 C 模块）中的镜像。
    func testCandidateFlagMirrorMatchesCHeader() {
        XCTAssertEqual(CandidateItem.Flag.english, UInt32(LX_CAND_FLAG_ENGLISH))
    }

    /// `CandidateItem.Kind.emoji` 镜像 `LX_CAND_KIND_EMOJI`。
    func testEmojiKindMirrorMatchesCHeader() {
        XCTAssertEqual(CandidateItem.Kind.emoji.rawValue, UInt32(LX_CAND_KIND_EMOJI))
    }
}
