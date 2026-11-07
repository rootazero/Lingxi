// iOS always uses the real backend. The opt-in flag enables the same code in
// native-host ABI tests; default Swift package value tests need no Rust archive.
#if os(iOS) || LINGXI_IOS_NATIVE_FFI_TESTS
import CLingxiTrackA
import LingxiIOSShared

/// Sole iOS C-call owner. MainActor serializes the entire handle lifetime,
/// including destruction; snapshots contain no borrowed Rust pointers.
@MainActor
public final class RustFFIEngine: IOSRustEngine {
    private var handle: OpaquePointer?

    public init(configuration: IOSRustHostConfiguration) throws(IOSHostError) {
        let dictionary = Array(configuration.dictionaryPath.utf8)
        let domain = Array((configuration.domainPath ?? "").utf8)
        let learning = Array((configuration.learningDirectoryPath ?? "").utf8)
        var created: OpaquePointer?
        let status = dictionary.withUnsafeBufferPointer { dictionaryBuffer in
            domain.withUnsafeBufferPointer { domainBuffer in
                learning.withUnsafeBufferPointer { learningBuffer in
                    var raw = LxHostConfig()
                    raw.size = UInt32(MemoryLayout<LxHostConfig>.size)
                    raw.version = UInt32(LX_HOST_CONFIG_VERSION)
                    raw.dict_path = Self.bytes(dictionaryBuffer)
                    raw.learn_dir = Self.bytes(learningBuffer)
                    raw.page_size = configuration.pageSize
                    raw.scheme = configuration.scheme.rawValue
                    raw.jianpin_enabled = 1
                    raw.max_candidates = UInt32(LX_MAX_CANDIDATES_LIMIT)
                    // Zero initialization disables fuzzy/English/emoji resources and their flags.
                    if domainBuffer.isEmpty {
                        return lx_host_create(&raw, &created)
                    }
                    return lx_host_create_with_domain(
                        &raw, Self.bytes(domainBuffer), &created
                    )
                }
            }
        }
        try FFIStatus.requireSuccess(status, stage: UInt32(LX_STAGE_DICT))
        guard let created else { throw .invalidFrame("create returned null handle") }
        handle = created
    }

    isolated deinit {
        if let handle { lx_host_destroy(handle) }
    }

    public func process(_ event: IOSInputEvent, selectionIntent: IOSSelectionIntent) throws(IOSHostError) -> IOSFrame {
        let handle = try liveHandle()
        var raw = try EventEncoder.encode(event)
        var frame: UnsafePointer<LxFrame>?
        let status = lx_host_process_with_selection_intent(handle, &raw, selectionIntent.rawValue, &frame)
        try FFIStatus.requireSuccess(status, stage: UInt32(LX_STAGE_EVENT))
        return try snapshot(frame, handle: handle)
    }

    public func setScheme(_ scheme: IOSInputScheme) throws(IOSHostError) -> IOSFrame {
        let handle = try liveHandle()
        try FFIStatus.requireSuccess(lx_host_set_scheme(handle, scheme.rawValue), stage: UInt32(LX_STAGE_CONFIG))
        // These C calls must be adjacent; no getter or other operation may intervene.
        var frame: UnsafePointer<LxFrame>?
        let status = lx_host_current_frame(handle, &frame)
        try FFIStatus.requireSuccess(status, stage: UInt32(LX_STAGE_FRAME))
        return try snapshot(frame, handle: handle)
    }

    public func maintain(nowMs: UInt64) throws(IOSHostError) -> IOSFrame? {
        let handle = try liveHandle()
        var frame: UnsafePointer<LxFrame>?
        let status = lx_host_maintain(handle, nowMs, &frame)
        try FFIStatus.requireSuccess(status, stage: UInt32(LX_STAGE_MAINTAIN))
        return try snapshot(frame, handle: handle)
    }

    public func persist() throws(IOSHostError) {
        try FFIStatus.requireSuccess(lx_host_persist(liveHandle()), stage: UInt32(LX_STAGE_PERSIST))
    }

    public func destroy() {
        guard let handle else { return }
        self.handle = nil
        lx_host_destroy(handle)
    }

    private func liveHandle() throws(IOSHostError) -> OpaquePointer {
        guard let handle else { throw .destroyed }
        return handle
    }

    private func snapshot(_ pointer: UnsafePointer<LxFrame>?, handle: OpaquePointer) throws(IOSHostError) -> IOSFrame {
        guard let pointer else { throw .invalidFrame("null frame") }
        let copied = try FrameDecoder.decode(pointer)
        // The getter itself ends the frame borrow. Every frame byte must already be owned.
        var display = LxBytes()
        let status = lx_host_display_pinyin(handle, copied.generation, &display)
        try FFIStatus.requireSuccess(status, stage: UInt32(LX_STAGE_FRAME))
        let pinyin = try FrameDecoder.string(display)
        return copied.withDisplayPinyin(pinyin)
    }

    private static func bytes(_ buffer: UnsafeBufferPointer<UInt8>) -> LxBytes {
        LxBytes(ptr: buffer.isEmpty ? nil : buffer.baseAddress, len: UInt32(buffer.count), _pad: 0)
    }
}
#endif
