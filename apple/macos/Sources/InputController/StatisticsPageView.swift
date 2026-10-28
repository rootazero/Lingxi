import AppKit
import RustHostBridge

/// The statistics page is a read-only projection of the typed host snapshot.
@MainActor
public final class StatisticsPageView: NSView {
    public static func render(snapshot: StatisticsSnapshot, dataDirectory: String, footprint: String) -> NSView {
        let page = StatisticsPageView(frame: .zero)
        page.setAccessibilityIdentifier("StatisticsPage")
        let scroll = NSScrollView()
        scroll.setAccessibilityIdentifier("StatisticsPage.scrollView")
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let document = NSView()
        document.translatesAutoresizingMaskIntoConstraints = false
        let stack = NSStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 18
        stack.addArrangedSubview(section(title: "使用统计", view: usageTable(snapshot)))
        stack.addArrangedSubview(section(title: "累计概览", view: overview(snapshot)))
        stack.addArrangedSubview(section(title: "英语词汇", view: vocabularyTable(snapshot)))
        stack.addArrangedSubview(section(title: "CEFR 等级", view: cefrTable(snapshot)))
        stack.addArrangedSubview(section(title: "本机数据", view: localData(dataDirectory: dataDirectory, footprint: footprint)))
        document.addSubview(stack)
        scroll.documentView = document
        page.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: page.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: page.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: page.topAnchor), scroll.bottomAnchor.constraint(equalTo: page.bottomAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor), document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor), document.heightAnchor.constraint(greaterThanOrEqualTo: scroll.contentView.heightAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 20), stack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: document.topAnchor, constant: 20), stack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -20)
        ])
        return page
    }

    private static func section(title: String, view: NSView) -> NSView {
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        let stack = NSStackView(views: [titleLabel, view])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 8
        return stack
    }

    private static func usageTable(_ snapshot: StatisticsSnapshot) -> NSView {
        let grid = NSGridView()
        grid.setAccessibilityIdentifier("StatisticsPage.usageTable")
        let headers = ["", "汉字", "中文词", "英文词", "上屏次数"]
        grid.addRow(with: headers.map { cell($0, bold: true) })
        let rows: [(String, UsageCounts)] = [("今天", snapshot.usage.today), ("最近7天", snapshot.usage.recent7Days), ("累计", snapshot.usage.total)]
        for (name, count) in rows { grid.addRow(with: [cell(name, bold: true), cell(count.hanzi), cell(count.chineseWords), cell(count.englishWords), cell(count.commits)]) }
        grid.column(at: 0).width = 86
        return grid
    }

    private static func overview(_ snapshot: StatisticsSnapshot) -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 4
        if !snapshot.available {
            stack.addArrangedSubview(wrapping("统计暂不可用：本机统计存储当前无法读取。")); return stack
        }
        let book = snapshot.usage.total.hanzi / 500
        stack.addArrangedSubview(wrapping("累计约等于 \(format(book)) 本中文书（按每本 500 字估算）。"))
        let date = snapshot.usage.firstDay == 0 ? "尚未记录" : formatDate(snapshot.usage.firstDay)
        stack.addArrangedSubview(wrapping("首次记录：\(date)；活跃输入：\(format(snapshot.usage.activeDays)) 天。"))
        stack.addArrangedSubview(wrapping("统计仅保存在本机，用于记录真实上屏与已展示的英语候选；预览不会计入。"))
        return stack
    }

    private static func vocabularyTable(_ snapshot: StatisticsSnapshot) -> NSView {
        let grid = NSGridView(); grid.setAccessibilityIdentifier("StatisticsPage.vocabularyTable")
        let labels = [("见过", snapshot.vocabulary.seen), ("看熟", snapshot.vocabulary.familiar), ("上屏过", snapshot.vocabulary.committed), ("直接打出", snapshot.vocabulary.used), ("本周新见", snapshot.vocabulary.newThisWeek)]
        for (label, value) in labels { grid.addRow(with: [cell(label, bold: true), cell(value)]) }
        grid.addRow(with: [wrapping("熟悉阈值为 3"), wrapping("")])
        return grid
    }

    private static func cefrTable(_ snapshot: StatisticsSnapshot) -> NSView {
        let grid = NSGridView(); grid.setAccessibilityIdentifier("StatisticsPage.cefrTable")
        grid.addRow(with: [cell("等级", bold: true), cell("词表", bold: true), cell("见过", bold: true), cell("看熟", bold: true), cell("上屏过", bold: true)])
        if !snapshot.levelsAvailable {
            grid.addRow(with: [wrapping("等级词表不可用"), wrapping(""), wrapping(""), wrapping(""), wrapping("")])
        }
        let levels = ["A1", "A2", "B1", "B2", "C1", "C2"]
        for level in levels {
            guard snapshot.levelsAvailable, let item = snapshot.vocabulary.levels.first(where: { $0.level == level }) else {
                grid.addRow(with: [cell(level, bold: true), wrapping("不可用"), wrapping("不可用"), wrapping("不可用"), wrapping("不可用")]); continue
            }
            grid.addRow(with: [cell(level, bold: true), cell(item.total), cell(item.seen), cell(item.familiar), cell(item.committed)])
        }
        return grid
    }

    private static func localData(dataDirectory: String, footprint: String) -> NSView {
        let stack = NSStackView(views: [wrapping("学习目录：\(dataDirectory)"), wrapping("占用：\(footprint)")])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 4
        return stack
    }

    private static func cell(_ text: String, bold: Bool = false) -> NSTextField { let label = NSTextField(labelWithString: text); label.font = bold ? .boldSystemFont(ofSize: NSFont.systemFontSize) : .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular); return label }
    private static func cell(_ value: UInt64) -> NSTextField { cell(format(value)) }
    private static func wrapping(_ text: String) -> NSTextField { let label = NSTextField(wrappingLabelWithString: text); label.textColor = .secondaryLabelColor; label.maximumNumberOfLines = 0; return label }
    private static func format(_ value: UInt64) -> String { NumberFormatter.localizedString(from: NSNumber(value: value), number: .decimal) }
    private static func formatDate(_ value: UInt32) -> String { let text = String(format: "%08u", value); return "\(text.prefix(4))年\(text.dropFirst(4).prefix(2))月\(text.suffix(2))日" }
}
