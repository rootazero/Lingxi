import RustHostBridge
import SwiftUI

struct UtilityPanel: View {
    @ObservedObject var controller: UtilityPanelController

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                tab("Emoji", .emoji)
                tab("符号", .symbol)
                tab("剪贴板", .clipboard)
                tab("短语", .phrase)
                Spacer()
                Button("关闭") { controller.onCommand?(.close) }
            }
            HStack {
                Image(systemName: "magnifyingglass")
                Text(controller.snapshot?.query.isEmpty == false ? controller.snapshot!.query + "▏" : "输入拼音、英文或关键词搜索")
                    .foregroundStyle(controller.snapshot?.query.isEmpty == false ? .primary : .secondary)
                Spacer()
            }.padding(8).background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            if let notice = controller.snapshot?.notice {
                Text(notice).font(.caption).foregroundStyle(.secondary)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(Array((controller.snapshot?.items ?? []).enumerated()), id: \.element.token) { index, item in
                            Button { controller.choose(token: item.token) } label: {
                                HStack {
                                    Text(item.text).lineLimit(1).frame(minWidth: 35, alignment: .leading)
                                    Text(item.label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    Spacer()
                                }.padding(6).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                                .background(index == controller.snapshot?.selectedIndex ? Color.accentColor.opacity(0.16) : .clear,
                                    in: RoundedRectangle(cornerRadius: 5))
                                .id(item.token)
                        }
                    }
                }.onChange(of: controller.snapshot?.selectedIndex) { _, index in
                    if let index, let items = controller.snapshot?.items, items.indices.contains(index) {
                        proxy.scrollTo(items[index].token, anchor: .center)
                    }
                }
            }
            HStack {
                Button("上一页") { controller.onCommand?(.page(-1)) }
                Button("下一页") { controller.onCommand?(.page(1)) }.disabled(controller.snapshot?.hasMore != true)
                Spacer()
                if controller.kind == .phrase { Button("编辑短语…") { controller.onEditPhrases?() } }
                Text("↑↓ 选择 · Enter 插入 · Esc 关闭").font(.caption2).foregroundStyle(.secondary)
            }
        }.padding(12).frame(width: 440, height: 350)
    }

    private func tab(_ title: String, _ kind: UtilityKind) -> some View {
        Button(title) { controller.open(kind) }
            .buttonStyle(.bordered)
            .tint(controller.kind == kind ? .accentColor : nil)
    }
}
