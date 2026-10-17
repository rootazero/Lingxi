import AppKit

/// LSUIElement 应用的偏好窗口：强制允许成为 key window 并接受键盘输入。
///
/// 背景：`LSUIElement = true` 的应用（无 Dock 图标的后台应用）默认无法让窗口
/// 成为 key window，导致文本框无法获得键盘焦点。本类覆盖 `canBecomeKey` 和
/// `canBecomeMain` 以强制窗口接受焦点。
///
/// 参考：
/// - https://stackoverflow.com/questions/5058284/displaying-preferences-for-a-windowless-lsuielement-app
/// - https://stackoverflow.com/questions/1857603/lsuielement-behaves-inconsistently-with-activateignoringotherapps
final class PreferencesWindow: NSWindow {
    /// 允许 LSUIElement 应用的窗口成为 key window（接受键盘输入）。
    override var canBecomeKey: Bool {
        return true
    }

    /// 允许 LSUIElement 应用的窗口成为 main window（接受菜单命令）。
    override var canBecomeMain: Bool {
        return true
    }
}
