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
/// 单线程使用：所有方法都在同一个队列上调用（Tray 用主队列，CLI 直接在命令行
/// 线程上跑）。内部没有锁，也没有跨线程共享的状态。
public final class ServiceController {

    public struct Configuration: Equatable, Sendable {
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
        /// 子进程 stdout/stderr 落盘的位置。
        public var logFile: URL?

        public init(
            interpreter: URL,
            arguments: [String] = [],
            environment: [String: String] = [:],
            host: String = "127.0.0.1",
            port: UInt16 = 8000,
            expectedModels: [String] = [],
            apiKey: String? = nil,
            logFile: URL? = nil
        ) {
            self.interpreter = interpreter
            self.arguments = arguments
            self.environment = environment
            self.host = host
            self.port = port
            self.expectedModels = expectedModels
            self.apiKey = apiKey
            self.logFile = logFile
        }
    }

    public enum StartOutcome: Equatable, Sendable {
        case launched(pid: Int32)
        /// 端口上已经有别的东西。带着实际端口与它上面的已加载模型返回，
        /// 界面才写得出一行"8000 已经被占用"这样的提示。
        case portOccupied(PortConflict)
        case launchFailed(String)
        /// 已经有一个我们启动的进程在跑了。
        case alreadyRunning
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

    /// 启动服务。
    ///
    /// 顺序是**先查端口再启动**：端口上已经有东西时直接报错，而不是"试一下发现
    /// 连不上"。错误里要带上实际端口，因为换端口意味着 API 地址变了。
    @discardableResult
    public func start(now: TimeInterval) -> StartOutcome {
        if let tracked, tracked.isAlive {
            return .alreadyRunning
        }
        tracked = nil

        let probeHost = HealthProbe.probeHost(bindHost: configuration.host)
        if let conflict = PortCheck.conflict(at: probeHost, port: configuration.port) {
            return .portOccupied(conflict)
        }

        let launch = ServiceLaunch(
            executable: configuration.interpreter,
            arguments: configuration.arguments,
            environment: configuration.environment,
            logFile: configuration.logFile
        )
        guard case let .success(process) = ServiceLauncher.launch(launch) else {
            return .launchFailed("启动子进程失败：\(configuration.interpreter.path)")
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
        guard let tracked else { return true }
        let gone = tracked.terminate(timeout: 3)
        self.tracked = nil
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
        return status
    }
}
