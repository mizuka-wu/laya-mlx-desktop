import Foundation

/// 服务运行时（issue #6 的 Process Manager 驱动层）。
///
/// 为什么要有这一层，而不是让界面直接拿 `ServiceController`：
///
/// - `ServiceController` 是单线程类型，内部没有锁。Swift 的并发检查也不允许把
///   一个非 Sendable 的类从主线程递到后台队列上去。把它关进 actor，
///   "同一时刻只有一个人在动这个服务"就是编译器保证的，不是注释保证的。
/// - 一轮 `tick` 里最坏要阻塞 3s（健康检查的读超时）。放在主线程上，
///   菜单栏每 5s 就会卡住界面一次；放在这里，界面等的是一个值。
///
/// 状态从这里出去时是一个 `ServiceStatus` 值。界面只读它，不另存一份状态——
/// 这就是 #9 那条"菜单显示的状态与实际进程状态一致，不由 UI 自维护状态"
/// 的实现方式：根本没有第二个真相来源。
public actor ServiceRuntime {

    /// 一轮观察的结果。
    public struct Snapshot: Sendable {
        public var status: ServiceStatus
        /// 服务进程占用的常驻内存。nil = 拿不到：进程已经没了，
        /// 或者不是同一个用户跑的（这种时候宁可什么都不显示）。
        public var memoryBytes: Int?
        /// 这一轮跑完的时刻（Unix 秒）。用来判断"这条状态有多旧"。
        public var takenAt: TimeInterval

        public init(status: ServiceStatus, memoryBytes: Int?, takenAt: TimeInterval) {
            self.status = status
            self.memoryBytes = memoryBytes
            self.takenAt = takenAt
        }
    }

    private let controller: ServiceController

    /// - Parameter policy: 时间参数与重启预算。整份从 `ServiceSettings` 传进来：
    ///   用户在设置里关掉自动重启之后，这里必须一个都不重试（#12 的验收）。
    public init(
        configuration: ServiceController.Configuration,
        policy: ServiceStateMachine.Policy = .standard
    ) {
        controller = ServiceController(configuration: configuration, policy: policy)
    }

    /// 认出一个已经在跑的服务（从磁盘上那条 PID 记录）。Tray 重开时先走这里：
    /// 认出来就不再启动第二个实例（SVC-05）。
    ///
    /// 这里读的是磁盘记录而不是内存：Tray 与 CLI 是两个进程，它们之间唯一的
    /// 共享事实就是这个文件。
    @discardableResult
    public func adopt() -> Bool {
        controller.adopt(now: clock())
    }

    /// 认出一个已经在跑的服务。
    @discardableResult
    public func attach(_ record: ServiceDiscovery.Record) -> Bool {
        controller.attach(record: record, now: clock())
    }

    public func start() -> ServiceController.StartOutcome {
        controller.start(now: clock())
    }

    /// 走一轮：先看进程在不在，再探 `/health`，最后推进超时与退避。
    ///
    /// 退避到点之后状态机会把状态推回 `starting`，`ServiceController.check`
    /// 里会补上真正的重新启动（预算用完就停手，SVC-08）。
    public func tick() -> Snapshot {
        let now = clock()
        let status = controller.check(now: now)
        let memory = status.pid.flatMap(ProcessTree.memoryBytes(of:))
        return Snapshot(status: status, memoryBytes: memory, takenAt: now)
    }

    /// 停掉服务，连子进程树一起。
    public func stop() -> Bool {
        controller.stop(now: clock())
    }

    private func clock() -> TimeInterval {
        Date().timeIntervalSince1970
    }
}
