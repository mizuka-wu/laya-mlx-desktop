import Foundation

/// 服务运行时：把状态机、健康检查、进程树终止拼起来，供 Tray 与 CLI 共用
/// （issue #6）。
///
/// 两条约束决定了它的形状：
///
/// - **Tray 是管理界面，不是推理运行时**。这个类型不碰推理，只管进程的起停与
///   状态判断；Python 服务是独立子进程，Tray 退出与否都不该让它变成孤儿。
/// - **状态以实际进程 + 健康检查为准**。"PID 文件里有个号"与"服务能用"是两件
///   事，所以每一轮先看进程在不在，再探 `/health`，两者都过才算 Running。
///
/// 单线程使用：所有方法都在同一个隔离域里按顺序调用（Tray 走 `ServiceRuntime`
/// 这个 actor，CLI 在命令行线程上跑一次就退）。内部没有锁，也没有跨线程状态。
public final class ServiceController {

    public struct Configuration: Equatable, Sendable {
        /// 用户数据目录里的固定位置（#14）：PID 记录与日志都落在这里。
        /// 默认 `~/Library/Application Support/Laya`；自检时指到临时目录。
        public var paths: LayaPaths
        /// 要启动的可执行文件（内嵌 CPython）。
        public var interpreter: URL
        /// 解释器之后的参数，例如 `["-m", "laya_mlx.serve"]`。
        public var arguments: [String]
        /// 传给子进程的环境。**整份由这里给出**，不从父进程继承：继承来的
        /// `PYTHONPATH` / `PYTHONHOME` 会让子进程用错解释器（#5 的验收）。
        public var environment: [String: String]
        /// 服务绑定的地址。探测始终走 loopback，见 `HealthProbe.probeHost`。
        public var host: String
        /// 期望的端口。被占用时报错，**不换个端口重试**（#8 的 SVC-06）。
        public var port: UInt16
        /// 配置里要求就绪的模型。用来把 model_status 与 service_status 分开判。
        public var expectedModels: [String]
        /// 服务的 Bearer 凭据。只用于健康检查，不写进日志。
        public var apiKey: String?
        public init(
            paths: LayaPaths = LayaPaths(),
            interpreter: URL,
            arguments: [String] = [],
            environment: [String: String] = [:],
            host: String = "127.0.0.1",
            port: UInt16 = 8000,
            expectedModels: [String] = [],
            apiKey: String? = nil
        ) {
            self.paths = paths
            self.interpreter = interpreter
            self.arguments = arguments
            self.environment = environment
            self.host = host
            self.port = port
            self.expectedModels = expectedModels
            self.apiKey = apiKey
        }
    }

    public enum StartOutcome: Equatable, Sendable {
        case launched(pid: Int32)
        /// 端口上已经有别的东西。带着实际端口与它上面的已加载模型返回，
        /// 界面才写得出一行"8000 已经被占用"这样的提示。
        case portOccupied(PortConflict)
        case launchFailed(String)
        /// 已经有一个在跑了：这一轮没有启动第二个（SVC-05）。
        case alreadyRunning(pid: Int32)
    }

    private let configuration: Configuration
    private var machine: ServiceStateMachine
    private let probe: HealthProbe

    /// 我们启动的那个进程。nil = 现在没有我们负责的服务进程在跑。
    private var tracked: RunningService?

    /// - Parameter policy: 时间参数。探测超时跟着健康检查间隔走：一次探测
    ///   不该比它所在的这一轮还长，否则慢服务会把后面的每一轮都拖住。
    public init(
        configuration: Configuration,
        policy: ServiceStateMachine.Policy = .standard
    ) {
        self.configuration = configuration
        self.probe = HealthProbe(timeout: min(3, policy.healthInterval))
        machine = ServiceStateMachine(policy: policy)
        machine.expectedModels = configuration.expectedModels
    }

    /// 现在这一轮的状态。UI 的徽章与 CLI 的 `status` 都读这里。
    public var status: ServiceStatus {
        machine.status(port: configuration.port)
    }

    /// 我们启动的进程是不是还在跑。
    public var isRunning: Bool {
        guard let tracked else { return false }
        return tracked.isAlive
    }

    // MARK: - 起停

    /// 认出一个已经在跑的服务（SVC-05）。
    ///
    /// 判定看的不是"PID 文件里有没有一个号"，而是那个号上现在跑的是什么：
    /// PID 号码会被回收，被复用的号码可能指向任何一个程序。
    @discardableResult
    public func adopt(now: TimeInterval) -> Bool {
        guard case let .alive(record) = ServiceDiscovery.discover(at: configuration.paths.runFile)
        else { return false }
        return attach(record: record, now: now)
    }

    /// 启动服务。
    ///
    /// 顺序是**先查端口再启动**：端口上已经有东西时直接报错，而不是"试一下发现
    /// 连不上"。错误里要带上实际端口，因为换端口意味着 API 地址变了。
    @discardableResult
    public func start(now: TimeInterval) -> StartOutcome {
        if let tracked, tracked.isAlive {
            return .alreadyRunning(pid: tracked.pid)
        }
        tracked = nil

        // 先认记录，再查端口，最后才启动：已经在跑时不再启动第二个。
        if adopt(now: now), let pid = tracked?.pid {
            return .alreadyRunning(pid: pid)
        }

        let probeHost = HealthProbe.probeHost(bindHost: configuration.host)
        if let conflict = PortCheck.conflict(at: probeHost, port: configuration.port) {
            return .portOccupied(conflict)
        }

        let launch = ServiceLaunch(
            executable: configuration.interpreter,
            arguments: configuration.arguments,
            environment: configuration.environment,
            logFile: configuration.paths.logFile
        )
        guard case let .success(process) = ServiceLauncher.launch(launch) else {
            return .launchFailed("启动子进程失败：\(configuration.interpreter.path)")
        }

        let record = ServiceDiscovery.Record(
            pid: process.pid,
            executable: configuration.interpreter.path,
            host: configuration.host,
            port: configuration.port,
            startedAt: Date()
        )
        guard ServiceDiscovery.write(record, to: configuration.paths.runFile) else {
            // 记不下来的服务等于没人管得着的服务：它会一直占着端口，而下一轮
            // 启动只会得到"端口被占用"。宁可现在停掉。
            _ = process.terminate()
            return .launchFailed("写不进去 \(configuration.paths.runFile.path)：没有记录的服务没人停得掉")
        }

        tracked = process
        machine.handle(.processStarted(pid: process.pid, now: now))
        return .launched(pid: process.pid)
    }

    /// 认出一个已经在跑的服务（SVC-05：Tray 重开时不重复启动实例）。
    ///
    /// 用于两种情况：Tray 关掉之后服务还活着，以及服务是 CLI 起的而 Tray 后开。
    /// 这两种情况下要的是**把状态对上**，不是再启动一个。
    ///
    /// - Returns: 认出来了（已经进 checkingHealth，下一轮 `check` 会探 `/health`）。
    public func attach(record: ServiceDiscovery.Record, now: TimeInterval) -> Bool {
        guard ProcessTree.isAlive(of: record.pid) else { return false }
        guard ProcessTree.executablePath(of: record.pid) == record.executable else {
            return false
        }
        tracked = RunningService(
            pid: record.pid,
            executable: URL(fileURLWithPath: record.executable)
        )
        machine.handle(.processStarted(pid: record.pid, now: now))
        return true
    }

    /// 停掉服务，连子进程树一起。
    ///
    /// - Returns: true = 已经确认整组都不在了。false 时端口可能还被占着，
    ///   调用方不该立刻认为"可以重新启动了"。
    public func stop(now: TimeInterval) -> Bool {
        machine.handle(.stopRequested(now: now))
        defer { clear() }
        guard let tracked else { return true }
        let gone = tracked.terminate(timeout: 3)
        if gone {
            machine.handle(.processExited(code: nil, now: now))
        }
        return gone
    }

    // MARK: - 心跳

    /// 走一轮：先看进程在不在，再探 `/health`，最后推进超时与退避。
    ///
    /// Tray 每 5s 调一次；CLI 的 `status` 调一次就能拿到同一份判断。
    public func check(now: TimeInterval) -> ServiceStatus {
        if let tracked {
            if tracked.isAlive {
                let outcome = probe.probe(
                    host: HealthProbe.probeHost(bindHost: configuration.host),
                    port: configuration.port,
                    bearer: configuration.apiKey
                )
                machine.handle(.healthProbed(outcome, now: now))
            } else {
                // 进程不在了：这一轮不再探端口，直接按故障处理。
                machine.handle(.processExited(code: nil, now: now))
                self.tracked = nil
            }
        }

        machine.handle(.tick(now: now))

        // 退避到点之后状态机会把状态推回 starting；这里补上真正的启动动作。
        // 预算用完时状态机停在 recovering，不会再往下走（SVC-08）。
        if machine.snapshot.state == .starting, tracked == nil {
            _ = start(now: now)
        }

        var status = self.status
        // 第四层看的是缓存目录本身，不是"我以为下完了"：一次中断留下的
        // .incomplete 会一直待在那儿，而用户要的正是"看得出来它没下完"。
        status.download = ModelCache(root: configuration.paths.hubCache)
            .state(for: configuration.expectedModels, now: now)
        return status
    }

    // MARK: - 内部

    /// 忘掉这个进程，并删掉磁盘上的 PID 记录。
    private func clear() {
        tracked = nil
        try? FileManager.default.removeItem(at: configuration.paths.runFile)
    }
}
