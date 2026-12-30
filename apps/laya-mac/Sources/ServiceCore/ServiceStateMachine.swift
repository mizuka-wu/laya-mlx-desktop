import Foundation

/// 服务生命周期状态机（issue #6）。
///
/// 时间从外面进来：每个事件自带一个 `now`。这样"重启 20 次无残留"、"60s 启动
/// 超时"、"递增退避"这些都能在检查里跑完，不用真的等二十分钟；也让状态机可以
/// 脱离真进程单独审。真进程那一侧在 `ServiceSupervisor`。
///
/// 状态链：`stopped → starting → checkingHealth → running`；
/// `running → stopping → stopped`；`running → recovering`（崩溃或连续探不到）。
public struct ServiceStateMachine {

    /// 时间参数与重试预算。默认值取自 issue #6 的范围。
    public struct Policy: Equatable, Sendable {
        /// 启动超时：从进入 `starting` 算起，超过这个时间还没过健康检查就算启动失败。
        /// 首次加载模型可能更久，所以服务健康与模型就绪分开判断（#7）。
        public var startTimeout: TimeInterval
        /// 健康检查间隔。
        public var healthInterval: TimeInterval
        /// 连续多少次探不到才算"服务掉了"。一次超时不算：单 worker 池上
        /// `/health` 会被一个大请求挤到排队，一次挤不动不等于服务死了。
        public var healthFailuresBeforeDown: Int
        /// 自动重启上限。到了就停手并提示去看日志，不再无限重试。
        public var restartBudget: Int
        /// 每次重启前的等待时间，按本轮已用次数取，越往后等得越久。
        public var backoff: [TimeInterval]

        public init(
            startTimeout: TimeInterval = 60,
            healthInterval: TimeInterval = 5,
            healthFailuresBeforeDown: Int = 3,
            restartBudget: Int = 3,
            backoff: [TimeInterval] = [2, 10, 60]
        ) {
            self.startTimeout = startTimeout
            self.healthInterval = healthInterval
            self.healthFailuresBeforeDown = healthFailuresBeforeDown
            self.restartBudget = restartBudget
            self.backoff = backoff
        }

        public static let standard = Policy()
    }

    public enum State: String, Codable, Sendable {
        /// 没有子进程。
        case stopped
        /// 已启动子进程，还没开始健康检查。
        case starting
        /// 子进程活着，正在等第一次健康检查通过。
        case checkingHealth
        /// 服务可用。
        case running
        /// 已发终止信号，还在等子进程树退出。
        case stopping
        /// 掉了，正在退避等待下一次尝试。
        case recovering
    }

    public struct Snapshot: Equatable, Sendable {
        public var state: State = .stopped
        /// 进入当前状态的时刻（秒，单调时钟）。
        public var since: TimeInterval = 0
        public var pid: Int32?
        /// 本轮已用掉的自动重启次数。
        public var restarts: Int = 0
        /// 连续探不到的次数。探到一次就归零。
        public var healthFailures: Int = 0
        /// 已经放弃自动重启。
        public var gaveUp: Bool = false
        /// 最近一次失败原因，给 UI 与诊断包用。
        public var lastError: String?

        // 下面三个是 #7 的四层协议：进程 / 服务 / 模型 / 下载各判各的。
        public var service: ServiceStatus.ServiceState = .unknown
        public var model: ServiceStatus.ModelState = .notConfigured
        /// 上一次探到的已加载模型，用来区分"从来没加载过"与"被卸载了"。
        public var lastLoaded: [String] = []

        public init() {}
    }

    public enum Event: Equatable, Sendable {
        case startRequested(now: TimeInterval)
        case processStarted(pid: Int32, now: TimeInterval)
        /// `code == nil` 表示被信号终止（包括我们自己的终止）。
        case processExited(code: Int?, now: TimeInterval)
        case healthProbed(HealthOutcome, now: TimeInterval)
        case stopRequested(now: TimeInterval)
        /// 心跳。超时判断都在这里发生，不另开一条计时器。
        case tick(now: TimeInterval)
    }

    public private(set) var policy: Policy
    public private(set) var snapshot = Snapshot()

    /// 配置里要求就绪的模型。空 = 这个服务不需要加载模型，`model` 恒为 `notConfigured`。
    public var expectedModels: [String] = []

    public init(policy: Policy = .standard) {
        self.policy = policy
    }

    /// 下一次自动重启的时刻。已放弃时为 nil。
    public var nextAttemptAt: TimeInterval? {
        guard snapshot.state == .recovering, !snapshot.gaveUp, snapshot.restarts > 0 else {
            return nil
        }
        let index = min(snapshot.restarts - 1, policy.backoff.count - 1)
        return snapshot.since + policy.backoff[index]
    }

    /// 四层状态。UI 的徽章与 CLI 的 `status` 都从这里取，不各写一套判断。
    public func status(port: UInt16? = nil, detail: String? = nil) -> ServiceStatus {
        var status = ServiceStatus()
        status.process = switch snapshot.state {
        case .stopped: .absent
        case .starting: .starting
        case .checkingHealth: .starting
        case .running: .running
        case .stopping: .stopping
        case .recovering: .failed
        }
        status.service = snapshot.service
        status.model = snapshot.model
        status.loaded = snapshot.lastLoaded
        status.port = port
        status.pid = snapshot.pid
        status.detail = detail ?? snapshot.lastError
        return status
    }

    public mutating func handle(_ event: Event) {
        switch event {
        case let .startRequested(now):
            // 手动 Start 会重置重启预算：用户按下按钮之后应当再给满 3 次机会。
            snapshot.state = .starting
            snapshot.since = now
            snapshot.pid = nil
            snapshot.restarts = 0
            snapshot.healthFailures = 0
            snapshot.gaveUp = false
            snapshot.lastError = nil
            snapshot.service = .unknown
            snapshot.model = expectedModels.isEmpty ? .notConfigured : .unknown

        case let .processStarted(pid, now):
            // 进程起来不等于服务可用。进 checkingHealth，等第一次健康检查。
            snapshot.state = .checkingHealth
            snapshot.since = now
            snapshot.pid = pid
            snapshot.healthFailures = 0

        case let .processExited(code, now):
            // 手动停止不消耗重启预算，也不记故障。
            if snapshot.state == .stopping {
                snapshot.state = .stopped
                snapshot.since = now
                snapshot.pid = nil
                snapshot.service = .unknown
                snapshot.model = expectedModels.isEmpty ? .notConfigured : .unknown
                return
            }
            breakDown(now: now, reason: code == nil
                ? "服务进程被信号终止"
                : "服务进程退出（exit \(code ?? -1)）")

        case let .healthProbed(outcome, now):
            probeHealth(outcome, now: now)

        case let .stopRequested(now):
            snapshot.state = .stopping
            snapshot.since = now
            snapshot.lastError = nil

        case let .tick(now):
            advance(now: now)
        }
    }

    // MARK: - 内部

    /// 把"服务掉了"集中在一处：状态、计数、预算、提示文案都从这里改。
    private mutating func breakDown(now: TimeInterval, reason: String) {
        snapshot.state = .recovering
        snapshot.since = now
        snapshot.pid = nil
        snapshot.restarts += 1
        snapshot.healthFailures = 0
        snapshot.service = .unresponsive
        snapshot.model = .unknown
        snapshot.lastError = reason
        if snapshot.restarts >= policy.restartBudget {
            snapshot.gaveUp = true
            snapshot.lastError = "\(reason)；已自动重启 \(snapshot.restarts) 次，停止自动重启，请查看日志"
        }
    }

    private mutating func probeHealth(_ outcome: HealthOutcome, now: TimeInterval) {
        switch outcome {
        case .reachable, .livenessOnly, .busy, .unauthenticated:
            // 这四种都说明服务进程还在答话。.busy 是并发槽位满了，
            // .unauthenticated 是没带凭据：两者都不是"服务挂了"，不该触发重启。
            snapshot.state = .running
            snapshot.since = now
            snapshot.healthFailures = 0
            snapshot.service = switch outcome {
            case .busy: .busy
            case .unauthenticated: .unauthenticated
            default: .reachable
            }
        case .unreachable:
            snapshot.healthFailures += 1
            snapshot.service = .unresponsive
            guard snapshot.healthFailures >= policy.healthFailuresBeforeDown else { return }
            breakDown(
                now: now,
                reason: "健康检查连续 \(policy.healthFailuresBeforeDown) 次探不到"
            )
        }

        let loaded: [String]
        if case let .reachable(sample) = outcome {
            loaded = sample.loaded
        } else {
            loaded = []
        }
        snapshot.model = HealthProbe.modelState(
            expected: expectedModels,
            outcome: outcome,
            previouslyLoaded: snapshot.lastLoaded
        )
        if !loaded.isEmpty {
            snapshot.lastLoaded = loaded
        }
    }

    private mutating func advance(now: TimeInterval) {
        switch snapshot.state {
        case .starting, .checkingHealth:
            guard !snapshot.gaveUp, now - snapshot.since >= policy.startTimeout else { return }
            // 启动超时：进程可能僵了，也可能只是慢。两种都不该一直卡在"启动中"，
            // 交给退避重试，并在提示里说明是超时而不是崩了。
            breakDown(now: now, reason: "启动超时：\(Int(policy.startTimeout))s 内没有通过健康检查")

        case .recovering:
            guard !snapshot.gaveUp, let due = nextAttemptAt, now >= due else { return }
            snapshot.state = .starting
            snapshot.since = now
            snapshot.pid = nil
            snapshot.service = .unknown
            snapshot.model = expectedModels.isEmpty ? .notConfigured : .unknown

        case .stopped, .running, .stopping:
            return
        }
    }
}
