import LingxiAIShared
import AIProvider
import AppKit
import CloudAI
import HostSupport
import SwiftUI
import TranslationContracts

@MainActor
final class TranslationSettingsController: ObservableObject {
    static let shared = TranslationSettingsController()
    @Published var configuration = LingxiConfiguration.default
    @Published var key = ""
    @Published var approved = false
    @Published var showKey = false
    @Published var status = ""
    @Published var modelBusy = false
    @Published var modelStatus = ""
    private var modelTask: Task<Void, Never>?
    private let store = LingxiConfigurationStore()
    private var window: NSWindow?

    func show() {
        do {
            configuration = try store.load()
            key = configuration.cloudApiKey ?? ""
            approved = (try? TranslationEndpointPolicy.validate(endpoint: configuration.cloudEndpoint, approval: configuration.translationEndpointApproval)) != nil
            status = ""
            modelStatus = FileManager.default.fileExists(atPath: HYMTModelCatalog.installedURL.path)
                ? "模型已下载；首次使用前会验证完整性。" : "尚未下载离线模型。"
        } catch { status = "无法读取设置：\(error.localizedDescription)" }
        if window == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 500),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "翻译设置"
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: TranslationSettings(controller: self))
            window.center()
            self.window = window
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func downloadModel() {
        guard !modelBusy else { return }
        modelBusy = true
        modelStatus = "正在下载并校验模型（约 1.91 GB）…"
        modelTask = Task {
            defer { modelBusy = false; modelTask = nil }
            do {
                _ = try await TranslationModelStore.shared.install()
                modelStatus = "离线模型已下载并通过完整性校验。"
                InputController.active?.reloadConfigurationMirrorFromStore()
            } catch is CancellationError {
                modelStatus = "已取消下载。现有模型保持可用。"
            } catch {
                modelStatus = "下载或校验失败，请检查网络后重试。"
            }
        }
    }

    func cancelModelDownload() {
        modelTask?.cancel()
        Task { await TranslationModelStore.shared.cancelInstallation() }
    }

    func save() {
        do {
            let endpoint = configuration.cloudEndpoint
            let address = try CloudEndpoint(endpoint)
            let approval = approved ? TranslationEndpointApproval(endpoint: address.consentTarget) : nil
            InputController.active?.beginCloudSettingsChange()
            var fresh = try store.load()
            fresh.aiEnabled = configuration.aiEnabled
            fresh.provider = configuration.provider
            fresh.inputModeSwitchBehavior = configuration.inputModeSwitchBehavior
            fresh.translationSourceMode = configuration.translationSourceMode
            fresh.translationTargetLanguage = configuration.translationTargetLanguage
            try fresh.updateCloud(endpoint: endpoint, model: configuration.cloudModel.trimmingCharacters(in: .whitespacesAndNewlines),
                                  key: key.isEmpty ? .clear : .set(key))
            fresh.translationEndpointApproval = approval
            try store.save(fresh)
            InputController.active?.translationSettingsSaved()
            status = "已保存。切回目标应用后，从输入法菜单打开翻译模式。"
        } catch { status = "保存失败，请检查地址和配置文件，密钥请填入 Key 栏。" }
    }
}

private struct TranslationSettings: View {
    @ObservedObject var controller: TranslationSettingsController
    var body: some View {
        Form {
            Toggle("开启 AI", isOn: $controller.configuration.aiEnabled)
            Picker("切换键行为", selection: $controller.configuration.inputModeSwitchBehavior) {
                Text("中文 / 英文（默认）").tag("chinese_english")
                Text("中文 / 翻译").tag("chinese_translation")
            }
            Picker("原文输入", selection: $controller.configuration.translationSourceMode) {
                Text("中文拼音").tag("chinese_pinyin")
                Text("直接外文 → 中文").tag("direct_foreign")
            }
            Picker("中文译为", selection: $controller.configuration.translationTargetLanguage) {
                ForEach(TranslationLanguage.allCases.filter { $0 != .zh }, id: \.rawValue) {
                    Text($0.displayName).tag($0.rawValue)
                }
            }
            Picker("模型服务", selection: $controller.configuration.provider) {
                Text("本地 HY-MT").tag(ProviderPolicy.local)
                Text("OpenAI 兼容 API").tag(ProviderPolicy.cloud)
            }
            if controller.configuration.provider == .cloud {
                TextField("完整请求地址", text: $controller.configuration.cloudEndpoint)
                TextField("模型名称", text: $controller.configuration.cloudModel)
                if controller.showKey { TextField("API key", text: $controller.key) }
                else { SecureField("API key（本地 Ollama 可留空）", text: $controller.key) }
                Toggle("显示密钥", isOn: $controller.showKey)
                Text((try? CloudEndpoint(controller.configuration.cloudEndpoint).consentTarget) ?? "无效地址")
                Toggle("允许将翻译原文发送到此地址", isOn: $controller.approved)
                Text("DeepSeek、Qwen 等远程地址需要 HTTPS；本机 Ollama 可用 http://127.0.0.1:11434/v1/chat/completions。修改地址后须重新确认授权。")
                    .font(.caption).foregroundStyle(.secondary)
                Text("端点、模型与密钥和其他 AI 功能共用；自定义地址的授权只用于翻译。")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("HY-MT 模型在本机运行，翻译原文不上传。")
                HStack {
                    Button("下载离线模型（1.91 GB）") { controller.downloadModel() }
                        .disabled(controller.modelBusy)
                    if controller.modelBusy {
                        ProgressView().controlSize(.small)
                        Button("取消") { controller.cancelModelDownload() }
                    }
                    Link("模型许可", destination: HYMTModelCatalog.licenseURL)
                }
                Text(controller.modelStatus).font(.caption).foregroundStyle(.secondary)
            }
            HStack { Button("保存") { controller.save() }; Text(controller.status).font(.caption).foregroundStyle(.secondary) }
        }
        .onChange(of: controller.configuration.cloudEndpoint) { old, new in
            guard (try? CloudEndpoint(old)) != (try? CloudEndpoint(new)) else { return }
            controller.approved = false
            controller.key = ""
        }
        .padding(20).frame(width: 580)
    }
}
