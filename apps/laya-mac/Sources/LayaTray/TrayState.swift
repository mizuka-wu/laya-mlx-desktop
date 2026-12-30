import Combine
import Foundation
import LayaRuntime
import ServiceCore

/// 菜单栏与 Dashboard 共用的状态容器（issue #9）。
///
/// 三条约束决定了它的形状：
///
/// - **界面不自己维护状态**。这里只有一个 `ServiceStatus`，来自 ServiceCore 的
///   状态协议；菜单与窗口读的都是同一份，所以不存在"菜单显示 Running 而进程
///   早没了"这种漂移——没有第二个真相来源。
/// - **重新打开 Tray 时先重新发现服务**（#9 的验收）：`adopt()` 从
///   `run/service.json` 把服务认回来，而不是又起一个（SVC-05）。
/// - **探测不在主线程上做**。`ServiceRuntime` 是个 actor，一轮 tick 最坏阻塞 3s
///   （健康检查的读超时）；这里只 `await` 结果，界面不会因此卡住。
@MainActor
final class TrayState: ObservableObject {

    /// 一次读到的事实。菜单与 Dashboard 都从这里取，不各存一份。
    struct Reading {
        var status: ServiceStatus
        var memoryBytes: Int?
        /// 服务起来的时刻，用来算运行时间。nil = 现在没有在跑的服务。
        var startedAt: Date?

        static let none = Reading(status: ServiceStatus(), memoryBytes: nil, startedAt: nil)

        /// 还在起来的中间态。这时候不该显示"启动失败"。
        var isWarmingUp: Bool { status.isStarting }

        /// 服务绑定的地址。探测走 loopback，但显示给用户的是他该填进客户端的
        /// 那个地址，所以用绑定的 host。
        func address(host: String) -> String {
            guard let port = status.port else { return "—" }
            return "http://\(host):\(port)"
        }

        /// 运行了多久。看不出来时返回 nil：没有记录，或者进程已经不在了。
        var uptime: String? {
            guard status.process == .running, let startedAt else { return nil }
            let seconds = Int(Date().timeIntervalSince(startedAt))
            guard seconds >= 0 else { return nil }
            return seconds < 60 ? "\(seconds)s" : "\(seconds / 60)min \(seconds % 60)s"
        }

        var memory: String? {
            guard let memoryBytes else { return nil }
            let counter = ByteCountFormatter()
            counter.countStyle = .memory
            return counter.string(fromByteCount: Int64(memoryBytes))
        }
    }

    @Published private(set) var reading = Reading.none

    /// 正在做一件要等的事（启动 / 停止）。这期间菜单项置灰，
    /// 免得用户在一次起停还没结束时再点一次。
    @Published private(set) var isBusy = false

    /// 这台机器跑不了这份包时的原因（#3 的 INS-04）。非空时菜单里不给"启动
    /// 服务"：那台机器上重试不会改变结果，给一个点下去必然失败的按钮没用。
    var lastError: String?

    /// 设置。端口、绑定地址、凭据、重启预算都从这里取，没有第二份配置。
    let settings: ServiceSettings

    private let runtime: ServiceRuntime?
    private let paths: LayaPaths
    private let interval: TimeInterval
    private var pump: Task<Void, Never>?

    /// `layout` 为 nil 时这台机器上没有可用的内嵌 Runtime：界面照样开，
    /// 但起不了服务（也不该去猜一个系统 Python）。设置上写着"开放局域网但没填
    /// 凭据"时同理：那份配置不该拿去启动，与其启动一个连不上的服务，不如不开。
    init(layout: RuntimeLayout?, settings: ServiceSettings, paths: LayaPaths, interval: TimeInterval = 5) {
        self.settings = settings
        self.paths = paths
        self.interval = interval
        let target = settings.target()
        guard let layout, target.securityProblem == nil else {
            runtime = nil
            return
        }
        runtime = ServiceRuntime(
            configuration: ServiceController.Configuration(
                paths: paths,
                interpreter: layout.interpreter,
                arguments: target.arguments,
                environment: target.environment(layout: layout, cache: paths.modelCache),
                host: target.host,
                port: target.port,
                apiKey: target.apiKey
            ),
            policy: settings.policy
        )
    }

    // MARK: - 查询

    /// 读一份状态。不重启、不猜：这是查询。
    func refresh() async {
        guard let runtime else { return }
        let snapshot = await runtime.tick()
        reading = Reading(
            status: snapshot.status,
            memoryBytes: snapshot.memoryBytes,
            startedAt: ServiceDiscovery.read(at: paths.runFile)?.startedAt
        )
    }

    // MARK: - 动作

    /// 认出一个已经在跑的服务。Tray 重开时先走这里：认出来就不再启动第二个。
    func adopt() async {
        guard let runtime else { return }
        _ = await runtime.adopt()
        await refresh()
    }

    /// 起服务。已经在跑时只把状态对上。
    func perform(_ action: TrayAction) async {
        guard let runtime, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        switch action {
        case .start:
            _ = await runtime.start()
        case .stop:
            _ = await runtime.stop()
        case .restart:
            _ = await runtime.stop()
            _ = await runtime.start()
        }
        await refresh()
    }

    // MARK: - 心跳

    /// 每 `interval` 走一轮。Tray 一打开就该在跑：用户关掉窗口不等于关掉服务。
    func beginPumping() {
        pump?.cancel()
        let interval = interval
        pump = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                guard !Task.isCancelled else { break }
                await self?.refresh()
            }
        }
    }

    func stopPumping() {
        pump?.cancel()
        pump = nil
    }
}

/// 界面能做的动作。菜单与 Dashboard 上的按钮走的是同一份。
enum TrayAction: String, CaseIterable {
    case start = "启动服务"
    case stop = "停止服务"
    case restart = "重新启动"
}
