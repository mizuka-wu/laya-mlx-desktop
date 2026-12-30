import Foundation

/// 重新发现已经在跑的服务（issue #6 的 SVC-05：Tray 重开要能认出既有服务，
/// **不重复启动实例**）。
///
/// 记录写在用户数据目录下（#14 定的 `~/Library/Application Support/Laya`），
/// 内容只有"我们上次启动了什么"这一件事：PID、可执行文件、端口、时间。
public enum ServiceDiscovery {

    public struct Record: Codable, Equatable, Sendable {
        public var pid: Int32
        /// 启动时的可执行文件路径。PID 会被回收，光看号码不够。
        public var executable: String
        public var host: String
        public var port: UInt16
        public var startedAt: Date

        public init(pid: Int32, executable: String, host: String, port: UInt16, startedAt: Date) {
            self.pid = pid
            self.executable = executable
            self.host = host
            self.port = port
            self.startedAt = startedAt
        }
    }

    public enum Found: Equatable, Sendable {
        /// 记录里的进程还在，而且跑的确实是我们认识的那个可执行文件。
        case alive(Record)
        /// 记录还在，但那个进程已经不能当成服务了：要么已经退出，
        /// 要么这个 PID 已经被别的程序拿去用了。
        case stale(Record)
        /// 没有记录。
        case nothing
    }

    public static func read(at file: URL) -> Record? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(Record.self, from: data)
    }

    @discardableResult
    public static func write(_ record: Record, to file: URL) -> Bool {
        let directory = file.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: directory.path) {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            } catch {
                return false
            }
        }
        guard let data = try? JSONEncoder().encode(record) else { return false }
        do {
            try data.write(to: file, options: .atomic)
        } catch {
            return false
        }
        return true
    }

    /// 这条记录还有效吗。
    ///
    /// 两个条件都过才算"服务还在跑"：PID 上还有进程，而且那个进程的可执行文件
    /// 与记录里写的一致。少任何一条都判为失效——**不能仅凭 PID 文件判断服务
    /// 正常**，那正是这条验收要防的事：PID 号码会被回收，被复用的号码可能指向
    /// 任何一个程序。
    ///
    /// 这里只回答"进程还在不在"，不回答"服务能不能用"：后者要探 `/health`，
    /// 由 `ServiceSession.inspect` 与 `ServiceController.check` 各自决定探几次。
    public static func discover(at file: URL) -> Found {
        guard let record = read(at: file) else { return .nothing }
        guard ProcessTree.isAlive(of: record.pid) else { return .stale(record) }
        guard ProcessTree.executablePath(of: record.pid) == record.executable else {
            return .stale(record)
        }
        return .alive(record)
    }
}
