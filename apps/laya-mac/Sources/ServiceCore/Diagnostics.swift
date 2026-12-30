import Foundation

/// 一行日志的严重级别（issue #11 的错误级别过滤）。
///
/// 这里不假设上游用了某种结构化日志格式：`laya_mlx.serve` 走的是 uvicorn +
/// stdlib logging，级别出现在行里的任意位置（`ERROR: ...`、`... [ERROR] ...`、
/// 以及 Traceback 那种根本没有级别词的）。所以判定按"这一行里出现了什么"。
public enum LogLevel: String, CaseIterable, Sendable, Codable {

    case error
    case warning
    case info

    /// 这一行属于哪一级。认不出来时算 `info`：过滤的用途是"只看错误"，
    /// 把一行认漏成 info 比把它错认成 error 更糟——前者让用户少看一行，
    /// 后者让用户以为一切正常。
    public static func infer(from line: String) -> LogLevel {
        let errors = ["CRITICAL", "ERROR", "Traceback (most recent call last)",
                      "Exception", "failed", "Failed", "error:", "refused", "timed out"]
        if errors.contains(where: { line.contains($0) }) { return .error }
        let warnings = ["WARNING", "Warning", "deprecated", "Deprecated", "retrying", "Retrying"]
        if warnings.contains(where: { line.contains($0) }) { return .warning }
        return .info
    }
}

/// 日志读取（issue #11）。
///
/// 面板要"与磁盘日志一致，滚动不丢行"，所以这里读的是文件本身，不是内存里
/// 攒出来的副本：面板重开、过滤切换、每轮刷新，走的都是同一条路径。
public struct LogStore: Sendable {

    public let file: URL

    public init(file: URL) {
        self.file = file
    }

    /// 读尾部 `maxBytes` 字节，按行返回。
    ///
    /// 窗口不是从行首开始的话，切出来的第一行是半行：丢掉它，面板里的每一行
    /// 都对应磁盘上的一整行。
    ///
    /// - Parameters:
    ///   - maxBytes: 窗口大小。默认 256 KB：一个跑了几小时的服务日志能长到几十
    ///     MB，全部读进内存再滚动的面板会在几秒内把界面拖住。
    ///   - level: 只看某一级。nil = 全部。
    public func tail(maxBytes: Int = 256 * 1024, level: LogLevel? = nil) -> [String] {
        let files = FileManager.default
        guard let size = (try? files.attributesOfItem(atPath: file.path))?[.size] as? UInt64,
            size > 0,
            let handle = try? FileHandle(forReadingFrom: file)
        else { return [] }
        defer { try? handle.close() }
        let total = size
        let want = min(UInt64(maxBytes), total)
        do {
            try handle.seek(toOffset: total - want)
            guard let data = try handle.read(upToCount: Int(want)), !data.isEmpty else { return [] }
            var text = String(decoding: data, as: UTF8.self)
            if want < total, let newline = text.firstIndex(of: "\n") {
                text = String(text[text.index(after: newline)...])
            }
            let lines = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            guard let level else { return lines }
            return lines.filter { LogLevel.infer(from: $0) == level }
        } catch {
            return []
        }
    }
}

/// 诊断包导出（issue #11 + SEC-03）。
///
/// 两件事必须同时成立：诊断包要有用（带上路径、版本、状态），以及**默认不带
/// 凭据**。所以导出前先过 `LogRedactor`，再谈路径。
public enum Diagnostics {

    public struct Options: Equatable, Sendable {

        /// 带上绝对路径。默认开：没有路径的诊断包基本没法用。关掉之后绝对路径
        /// 换成 `~` 开头的写法，给"不想把家目录写出去"的人——#11 的验收要求
        /// 界面在导出前把这件事说清楚，并允许关掉之后重新导出。
        public var includePaths: Bool

        /// 除了按形状打码之外，还要整段替换掉的值。用户自己填的 API key
        /// 没有任何形状可循，只有列进来才打得掉（SEC-03）。
        public var secrets: [String]

        public init(includePaths: Bool = true, secrets: [String] = []) {
            self.includePaths = includePaths
            self.secrets = secrets
        }

        public static let standard = Options()
    }

    public enum Failure: Error, CustomStringConvertible, Sendable {
        case couldNotWrite(String)

        public var description: String {
            switch self {
            case .couldNotWrite(let why): return "写不出来：\(why)"
            }
        }
    }

    /// 一份诊断包的内容。
    public struct Contents: Sendable {
        /// 脱敏之后的日志。
        public var log: String
        /// 四层状态与端口，机器可读。
        public var status: String
        /// 这台机器的环境：系统版本、架构、物理内存。
        public var environment: String

        public init(log: String, status: String, environment: String) {
            self.log = log
            self.status = status
            self.environment = environment
        }
    }

    /// 组装诊断包的内容。**脱敏在这里做**，不在界面层做：界面忘了调就等于没做。
    public static func contents(
        of store: LogStore,
        status: ServiceStatus,
        options: Options = .standard
    ) -> Contents {
        let redactor = LogRedactor(secrets: options.secrets)
        var log = redactor.redact(store.tail().joined(separator: "\n"))
        var statusText = redactor.redact(status.machineRepresentation)
        var environment = """
            macOS \(ProcessInfo.processInfo.operatingSystemVersionString)
            架构 \(Host.architecture)
            物理内存 \(Host.physicalMemoryBytes) 字节
            服务状态 \(status.machineRepresentation)
            """

        if !options.includePaths {
            // 诊断包是要发给别人的：把这台机器上的绝对路径换成 ~ 开头的写法。
            log = stripPaths(log)
            statusText = stripPaths(statusText)
            environment = stripPaths(environment)
        }
        return Contents(log: log, status: statusText, environment: environment)
    }

    /// 把内容打成 zip，写进 `directory`，返回 zip 的位置。
    ///
    /// 用 `ditto -c -k` 而不是自己拼 zip 头：macOS 自带，不需要多引一个压缩库，
    /// 而且用户在访达里双击就能打开。
    public static func export(
        _ contents: Contents,
        to directory: URL,
        named name: String = "laya-diagnostics",
        fileManager: FileManager = .default
    ) -> Result<URL, Failure> {
        let stamp = Self.stamp(Date())
        let staging = fileManager.temporaryDirectory
            .appendingPathComponent("laya-diagnostics-\(stamp)", isDirectory: true)
        let archive = directory.appendingPathComponent("\(name)-\(stamp).zip")
        guard !fileManager.fileExists(atPath: archive.path) else {
            return .failure(.couldNotWrite("\(archive.path) 已经存在"))
        }
        defer { try? fileManager.removeItem(at: staging) }

        do {
            if !fileManager.fileExists(atPath: staging.path) {
                try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
            }
            try (contents.log + "\n").write(
                to: staging.appendingPathComponent("contents.log"), atomically: true, encoding: .utf8)
            try (contents.status + "\n").write(
                to: staging.appendingPathComponent("status.txt"), atomically: true, encoding: .utf8)
            try (contents.environment + "\n").write(
                to: staging.appendingPathComponent("environment.txt"), atomically: true, encoding: .utf8)

            guard Shell.run("/usr/bin/ditto", ["-c", "-k", staging.path, archive.path]) else {
                return .failure(.couldNotWrite("打包失败"))
            }
            return .success(archive)
        } catch {
            return .failure(.couldNotWrite(error.localizedDescription))
        }
    }

    /// 绝对路径 → `~` 开头的写法。
    private static func stripPaths(_ text: String) -> String {
        let home = NSHomeDirectory()
        guard !home.isEmpty else { return text }
        return text.replacingOccurrences(of: home, with: "~")
    }

    private static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }
}

/// 环境事实的来源。
enum Host {

    static var architecture: String {
        #if arch(arm64)
        "arm64"
        #else
        "x86_64"
        #endif
    }

    static var physicalMemoryBytes: Int {
        Int(ProcessInfo.processInfo.physicalMemory)
    }
}

/// 跑一条本机命令的窄接口。打包要用的归档工具没有 Foundation 包装。
enum Shell {

    @discardableResult
    static func run(_ launch: String, _ arguments: [String]) -> Bool {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: launch)
        task.arguments = arguments
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            task.waitUntilExit()
            return task.terminationStatus == 0
        } catch {
            return false
        }
    }
}
