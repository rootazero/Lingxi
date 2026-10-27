import Foundation

/// Temporary candidate panel trace for reproducing first `]` expansion races.
/// Logs state only; candidate text and user input are intentionally omitted.
public enum CandidatePanelDebugTrace {
    private static let lock = NSLock()
    private static let path = "/tmp/lingxi-candidate-panel.log"
    private static let enabled = ProcessInfo.processInfo.environment["LINGXI_CANDIDATE_PANEL_TRACE"] == "1"

    public static func write(_ message: @autoclosure () -> String) {
        guard enabled else { return }
        let line = "\(DispatchTime.now().uptimeNanoseconds) \(message())\n"
        guard let data = line.data(using: .utf8) else { return }
        lock.lock()
        defer { lock.unlock() }
        let url = URL(fileURLWithPath: path)
        if FileManager.default.fileExists(atPath: path), let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: url, options: .atomic)
        }
    }
}
