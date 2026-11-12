import AppKit
import HostSupport
import SwiftUI

@MainActor
final class CustomPhraseManagerController: NSWindowController, ObservableObject {
    @Published private(set) var phrases: [CustomPhrase] = []
    @Published private(set) var notice: String?
    private let store: CustomPhraseStore
    private var editorWindow: NSWindowController?

    init(store: CustomPhraseStore) {
        self.store = store
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 420),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "常用语"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.contentView = NSHostingView(rootView: CustomPhraseManager(controller: self))
    }
    required init?(coder: NSCoder) { nil }

    func reloadAndShow() {
        reload()
        window?.center()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
    private func reload() {
        do { phrases = try store.load(); notice = nil }
        catch { notice = error.localizedDescription }
    }
    func edit(_ phrase: CustomPhrase?) {
        if let window = editorWindow?.window, window.isVisible {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let editor = CustomPhraseEditor(phrase: phrase)
        let window = NSWindow(contentViewController: editor)
        window.title = phrase == nil ? "添加常用语" : "编辑常用语"
        window.setContentSize(NSSize(width: 460, height: 280))
        window.isReleasedWhenClosed = false
        let owner = NSWindowController(window: window)
        editor.save = { [store] phrase in
            var items = try store.load()
            if let index = items.firstIndex(where: { $0.id == phrase.id }) { items[index] = phrase }
            else { items.append(phrase) }
            try store.save(items)
        }
        editor.onSaved = { [weak self, weak owner] _ in self?.reload(); owner?.close() }
        editorWindow = owner
        window.center()
        owner.showWindow(nil)
        window.makeKeyAndOrderFront(nil)
    }
    func remove(_ id: UUID) {
        do {
            let items = try store.load().filter { $0.id != id }
            try store.save(items)
            phrases = items
            notice = nil
        } catch { notice = error.localizedDescription }
    }
}

private struct CustomPhraseManager: View {
    @ObservedObject var controller: CustomPhraseManagerController
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("常用语保存在本机，不会发送给 AI。").foregroundStyle(.secondary)
                Spacer()
                Button("添加…") { controller.edit(nil) }
            }
            if let notice = controller.notice { Text(notice).foregroundStyle(.red).textSelection(.enabled) }
            List(controller.phrases, id: \.id) { phrase in
                HStack {
                    VStack(alignment: .leading) {
                        Text(phrase.name.isEmpty ? phrase.abbreviation : phrase.name).font(.headline)
                        Text(phrase.abbreviation).font(.caption).foregroundStyle(.secondary)
                        Text(phrase.text).lineLimit(2).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("编辑") { controller.edit(phrase) }
                    Button("删除", role: .destructive) { controller.remove(phrase.id) }
                }.padding(.vertical, 4)
            }
        }.padding(16).frame(minWidth: 500, minHeight: 300)
    }
}
