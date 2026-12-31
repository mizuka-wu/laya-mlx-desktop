import Foundation
import Darwin

/// 进程身份与进程树终止（issue #6）。
///
/// 为什么不用 Foundation 的 `Process`：它没法把子进程放进新的进程组，而"停止
/// 服务"要终止的是**整棵子进程树**（SVC-02）。放进新进程组之后 `killpg` 一次
/// 就覆盖整棵树；事后枚举子进程在 macOS 上没有对应 API（`sys/proc_info.h` 里
/// 没有列子进程的 flavor，只有 `PROC_PIDLISTFDS` 这类），所以只能从源头解决。
public enum ProcessTree {

    /// 这个 pid 的可执行文件路径。进程已退出时为 nil。
    ///
    /// 用来回答"这个 pid 到底是不是我们的服务"：PID 会被回收，只看 PID 文件
    /// 会在服务没起来时把别的进程当成服务（#6 的验收：不能仅凭 PID 判断）。
    public static func executablePath(of pid: Int32) -> String? {
        guard pid > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: 1024)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }

    /// 进程还在不在。`EPERM` 也算"在"（那是别人的进程，不是不存在）。
    ///
    /// 先问 `waitpid`：我们启动的子进程一旦退出，在被人回收之前会留在进程表里，
    /// 那时 `kill(pid, 0)` 仍然成功。只看这个就会把"已经崩了"读成"还在跑"，
    /// 于是既不报错也不自动重启（SVC-07 要的就是这两种情况能分开）。
    public static func isAlive(of pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        var status: Int32 = 0
        let reaped = waitpid(pid, &status, WNOHANG)
        if reaped == pid { return false }   // 已经退出，刚被回收掉
        if reaped == 0 { return true }      // 还在跑
        // ECHILD：不是我们的子进程，只能问内核这个 pid 还在不在。
        // EPERM 也算"在"：那是别人的进程，不是不存在。
        return kill(pid, 0) == 0 || errno == EPERM
    }

    /// 这个进程的常驻内存（字节）。拿不到时返回 nil，**不返回 0**。
    ///
    /// 走 `proc_pidinfo(PROC_PIDTASKINFO)`：`task_info` 要 task port（需要特殊
    /// 权限），而这个调用对同用户的进程已经够了。返回 0 或负数通常意味着
    /// 进程已经没了，或者不是同一个用户跑的——这两种情况界面都该什么都不显示。
    public static func memoryBytes(of pid: Int32) -> Int? {
        guard pid > 0 else { return nil }
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        let read = withUnsafeMutablePointer(to: &info) { pointer in
            proc_pidinfo(pid, PROC_PIDTASKINFO, 0, pointer, size)
        }
        guard read > 0 else { return nil }
        return Int(exactly: info.pti_resident_size)
    }

    /// 给整个**进程组**发终止信号，等它退干净。
    ///
    /// 服务是 `python -m admin.serve_integration`（内部转 `laya_mlx.serve`），
    /// 它会 fork 出干活的子进程；只杀父进程
    /// 会留下一群孤儿继续占着端口，下一次启动就会撞上端口冲突（#8）。
    ///
    /// - Returns: true = 已经确认整组都不在了。
    public static func terminate(pid: Int32, timeout: TimeInterval = 3) -> Bool {
        guard isAlive(of: pid) else { return true }
        killpg(pid, SIGTERM)
        if wait(group: pid, timeout: timeout) { return true }
        // 走到这里说明 SIGTERM 没人理。升级信号，但仍然要等：调用方需要知道
        // "端口上那个东西到底死了没有"，否则下一次启动的失败原因会是错的。
        killpg(pid, SIGKILL)
        return wait(group: pid, timeout: 1)
    }

    /// 进程组里是否还有活着的成员。`ESRCH` 表示空了。
    private static func wait(group pid: Int32, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if killpg(pid, 0) != 0 { return true }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return !isAlive(of: pid)
    }
}

/// 一个已经启动的服务进程。
public struct RunningService {
    public let pid: Int32
    /// 用来核对"这个 pid 现在跑的还是不是我们启动的那个可执行文件"。
    public let executable: URL

    public var isAlive: Bool { ProcessTree.isAlive(of: pid) }

    /// 现在这个 pid 上的可执行文件路径。PID 被回收后会指向别的东西。
    public var identity: String? { ProcessTree.executablePath(of: pid) }

    /// 我们启动的是不是这个 pid 上正在跑的进程。
    public var isStillOurs: Bool {
        guard isAlive, let identity else { return false }
        return identity == executable.path
    }

    public func terminate(timeout: TimeInterval = 3) -> Bool {
        ProcessTree.terminate(pid: pid, timeout: timeout)
    }
}

/// 启动参数。
public struct ServiceLaunch: Sendable {
    public var executable: URL
    public var arguments: [String]
    /// 整份环境由调用方重建，**不从父进程继承**：继承来的 `PYTHONPATH` /
    /// `PYTHONHOME` 会让子进程用错解释器（#5 的验收）。
    public var environment: [String: String]
    /// stdout/stderr 落盘的位置。nil = 丢弃。
    public var logFile: URL?

    public init(
        executable: URL,
        arguments: [String] = [],
        environment: [String: String] = [:],
        logFile: URL? = nil
    ) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.logFile = logFile
    }
}

public enum ServiceLaunchError: Error, Equatable, Sendable {
    case executableMissing(String)
    case spawnFailed(Int32)
    /// 日志目录建不出来。这时子进程根本没起来，与"起来了但答不上话"要分开判。
    case logUnreachable(String)
}

/// 用 `posix_spawn` 启动服务，并让它自成一个新的进程组。
public enum ServiceLauncher {

    /// 启动一个服务进程。失败时给出原因，**不会换个端口重试**。
    public static func launch(_ launch: ServiceLaunch) -> Result<RunningService, ServiceLaunchError> {
        guard FileManager.default.isExecutableFile(atPath: launch.executable.path) else {
            return .failure(.executableMissing(launch.executable.path))
        }

        var fileActions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)

        // 日志重定向。addopen 只在子进程里做 open，所以目录得先在这儿建出来：
        // 首次启动时 `Application Support/Laya/logs` 还不存在，目录不在就等于
        // 两个 addopen 都失败，posix_spawn 会连带着一起失败（连进程都不起）。
        // O_APPEND 让 stdout 与 stderr 各自追加写，不会互相覆盖。
        if let logFile = launch.logFile {
            let directory = logFile.deletingLastPathComponent()
            if !FileManager.default.fileExists(atPath: directory.path) {
                do {
                    try FileManager.default.createDirectory(
                        at: directory, withIntermediateDirectories: true
                    )
                } catch {
                    return .failure(.logUnreachable(directory.path))
                }
            }
            posix_spawn_file_actions_init(&fileActions)
            logFile.path.withCString { path in
                let flags = O_WRONLY | O_CREAT | O_APPEND
                _ = posix_spawn_file_actions_addopen(&fileActions, 1, path, flags, 0o644)
                _ = posix_spawn_file_actions_addopen(&fileActions, 2, path, flags, 0o644)
            }
        }
        // 新的进程组：pgid == 子进程 pid，于是 killpg 能一次打掉整棵树。
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP))
        posix_spawnattr_setpgroup(&attributes, 0)

        // argv/envp 要 NUL 结尾的 C 字符串数组。argv[0] 按惯例是可执行文件本身，
        // 不是别的名字：python 会把它读成 sys.argv[0]。strdup 的内存用完就还。
        let arguments = ([launch.executable.path] + launch.arguments).map { strdup($0) } + [nil]
        let environment = launch.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]

        var pid: pid_t = 0
        let status = arguments.withUnsafeBufferPointer { arguments in
            environment.withUnsafeBufferPointer { environment in
                launch.executable.path.withCString { path in
                    posix_spawn(
                        &pid,
                        path,
                        &fileActions,
                        &attributes,
                        arguments.baseAddress,
                        environment.baseAddress
                    )
                }
            }
        }
        arguments.dropLast().forEach { free($0) }
        environment.dropLast().forEach { free($0) }
        posix_spawn_file_actions_destroy(&fileActions)
        posix_spawnattr_destroy(&attributes)

        guard status == 0 else { return .failure(.spawnFailed(status)) }
        return .success(RunningService(pid: pid, executable: launch.executable))
    }
}

/// 端口占用检测（issue #8：不许静默切换到用户不知道的端口）。
public enum PortConflict: Equatable, Sendable {
    /// 端口上有个东西能答 `/health`：很可能已经有一个 Laya 服务在跑。
    case answeredHealth(port: UInt16, loaded: [String])
    /// 端口被别的东西占着，至少 TCP 连得上。
    case occupied(port: UInt16)
}

public enum PortCheck {

    /// 返回 nil = 这个端口可以用。
    ///
    /// 只回答"能不能用"，**不挑别的端口**：换端口意味着 API 地址变了，
    /// 而用户以为还是原来那个（#8 的 SVC-06）。
    public static func conflict(
        at host: String,
        port: UInt16,
        probeTimeout: TimeInterval = 0.5
    ) -> PortConflict? {
        guard HealthProbe.isListening(host: host, port: port, timeout: probeTimeout) else {
            return nil
        }
        let probe = HealthProbe(timeout: probeTimeout)
        switch probe.probe(host: host, port: port, bearer: nil) {
        case let .reachable(sample):
            return .answeredHealth(port: port, loaded: sample.loaded)
        default:
            return .occupied(port: port)
        }
    }
}
