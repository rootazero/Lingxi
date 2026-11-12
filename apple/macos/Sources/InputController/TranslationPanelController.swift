import AppKit
import RustHostBridge
import SwiftUI
import TranslationContracts

@MainActor
final class TranslationPanelController: ObservableObject {
    @Published private(set) var snapshot: TranslationSnapshot?
    @Published private(set) var frame: FrameSnapshot?
    var onCommand: ((UtilityCommand) -> Void)?
    var onSettings: (() -> Void)?
    private var window: NSPanel?

    func render(_ snapshot: TranslationSnapshot, frame: FrameSnapshot?, anchor: NSRect) {
        self.snapshot = snapshot; self.frame = frame
        if window == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 330),
                                styleMask: [.nonactivatingPanel, .titled], backing: .buffered, defer: false)
            panel.title = "灵犀翻译"
            panel.level = .floating
            panel.hidesOnDeactivate = false
            panel.contentView = NSHostingView(rootView: TranslationPanel(controller: self))
            window = panel
        }
        guard let window else { return }
        let visible = NSScreen.screens.first(where: { $0.frame.intersects(anchor) })?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        window.setFrameOrigin(NSPoint(x: min(max(anchor.minX, visible.minX), max(visible.minX, visible.maxX - window.frame.width)),
                                      y: max(visible.minY, anchor.minY - window.frame.height - 6)))
        window.orderFrontRegardless()
    }

    func close() { window?.orderOut(nil); snapshot = nil; frame = nil }
    func send(_ command: UtilityCommand) { onCommand?(command) }
    func choose(_ offset: Int) {
        guard let frame, frame.candidates.indices.contains(offset) else { return }
        send(.input(.select(frame.windowStart + UInt32(offset)), selectionIntent: .explicit))
    }
}

private struct TranslationPanel: View {
    @ObservedObject var controller: TranslationPanelController
    var body: some View {
        if let snapshot = controller.snapshot {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Picker("原文输入", selection: Binding(get: { snapshot.sourceMode }, set: { controller.send(.translationChangeSource($0)) })) {
                        Text("中文拼音").tag(TranslationSourceMode.chinesePinyin)
                        Text("直接外文").tag(TranslationSourceMode.directForeign)
                    }
                    if snapshot.sourceMode == .chinesePinyin {
                        Picker("译为", selection: Binding(get: { snapshot.targetLanguage }, set: { controller.send(.translationLanguage($0)) })) {
                            ForEach(TranslationLanguage.allCases.filter { $0 != .zh }, id: \.rawValue) { Text($0.displayName).tag($0) }
                        }
                    } else { Text("译为中文").foregroundStyle(.secondary) }
                    Button("设置…") { controller.onSettings?() }
                }
                Text(snapshot.draft.isEmpty ? "在当前应用中键入原文，停顿后预览译文" : snapshot.draft)
                    .frame(maxWidth: .infinity, minHeight: 45, alignment: .leading)
                    .textSelection(.enabled)
                if !snapshot.pendingPinyin.isEmpty {
                    Text(snapshot.pendingPinyin).foregroundStyle(.secondary)
                    HStack {
                        if let frame = controller.frame {
                            ForEach(Array(frame.candidates.prefix(6).enumerated()), id: \.offset) { index, candidate in
                                Button("\(index + 1). \(candidate.text)") { controller.choose(index) }
                            }
                        }
                    }
                }
                Divider()
                Text(snapshot.result ?? status(snapshot.status)).frame(maxWidth: .infinity, minHeight: 65, alignment: .leading)
                    .textSelection(.enabled)
                HStack {
                    Button("插入译文 ↵") { controller.send(.translationCommit) }.disabled(!snapshot.canCommit)
                    Button("插入原文") { controller.send(.translationCommitSource) }.disabled(snapshot.draft.isEmpty || !snapshot.pendingPinyin.isEmpty)
                    Button("重试") { controller.send(.translationResume) }
                    Spacer()
                    Button("清空") { controller.send(.translationDiscard) }
                    Button("关闭 Esc") { controller.send(.translationDismiss) }
                }
                Text("Shift 按偏好切换模式 · 空格确认拼音 · 回车插入译文")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(14).frame(width: 460)
        }
    }
    private func status(_ value: String) -> String {
        switch value {
        case "waiting": return "等待输入停顿…"
        case "loading": return "正在载入本地模型…"
        case "running", "translating": return "正在翻译…"
        case "needs_configuration": return "请在翻译设置中开启 AI，并配置模型或云端服务。"
        case "failed": return "翻译未完成。请检查服务或模型后重试。"
        case "suspended": return "草稿已暂停，点击重试恢复。"
        default: return "译文将显示在这里。"
        }
    }
}
