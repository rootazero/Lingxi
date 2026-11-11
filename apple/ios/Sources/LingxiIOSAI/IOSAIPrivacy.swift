import Foundation

/// Foundation-only rules from CloudAIPrivacy; importing CloudAI would pull in Security.
public enum IOSAIPrivacy {
    public static func redact(_ text: String) -> String {
        let rules = [
            (#"https?://[^\s<>\"']+"#, "[已脱敏链接]"),
            (#"[A-Z0-9._%+\-]+@[A-Z0-9.\-]+\.[A-Z]{2,}"#, "[已脱敏邮箱]"),
            (#"(?<!\d)\+?\d[\d\s().-]{5,}\d(?!\d)"#, "[已脱敏号码]")
        ]
        return rules.reduce(text) { current, rule in
            // Literal, project-owned expressions; a compile failure closes disclosure.
            guard let regex = try? NSRegularExpression(pattern: rule.0, options: [.caseInsensitive]) else { return rule.1 }
            return regex.stringByReplacingMatches(in: current, range: NSRange(current.startIndex..., in: current), withTemplate: rule.1)
        }
    }
}
