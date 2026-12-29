import Foundation

/// 日志与诊断包的脱敏（issue #8 的 SEC-03：Hugging Face Token 不得出现在
/// 日志或明文诊断包里）。
///
/// 两条来源都要过：一是**形状**（`hf_…`、`Bearer …`、`api_key: …` 这类键值对），
/// 二是**调用方给进来的具体值**——用户自己填的 API key 没有任何形状可循，
/// 只有把它列进 `secrets` 才打得掉。
public struct LogRedactor: Sendable {
    /// 整段替换掉的值。短于 8 个字符的忽略：那种长度已经在正文里到处出现，
    /// 整段替换会把日志改成没法看的东西。
    public var secrets: [String]

    /// 按形状打码的规则。键名保留，值换成 `***`：还要能从日志里看出是哪一类凭据。
    private static let patterns: [(pattern: String, template: String)] = [
        (pattern: #"hf_[A-Za-z0-9]{16,}"#, template: "hf_***"),
        (pattern: #"Bearer [A-Za-z0-9._~+/]{8,}"#, template: "Bearer ***"),
        (
            pattern: #"(?i)(api[_-]?key|apikey|authorization|access[_-]?token|hf[_-]?token|token)(["']?\s*[:=]\s*["']?)[A-Za-z0-9._~+/]{8,}"#,
            template: "$1$2***"
        ),
    ]

    public init(secrets: [String] = []) {
        self.secrets = secrets
    }

    public func redact(_ text: String) -> String {
        var result = text
        for pattern in Self.patterns {
            result = result.replacingOccurrences(of: pattern.pattern, with: pattern.template, options: .regularExpression)
        }
        for secret in secrets where secret.count >= 8 {
            result = result.replacingOccurrences(of: secret, with: "***")
        }
        return result
    }
}
