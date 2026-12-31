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

    /// 当前进行中的模型下载数。菜单按它显示"下载 N 个进行中"，
    /// 为 0 时不显示：没有下载时菜单里不该出现一条空话。
    @Published private(set) var downloadCount: Int = 0

    /// 模型下载服务。nil = 服务没在跑或没配 Admin API：下载入口照开，
    /// 点了之后由界面报"服务没在跑"，而不是悄悄没有响应。
    var downloadService: ModelDownloadService?

    /// 这台机器跑不了这份包时的原因（#3 的 INS-04）。非空时菜单里不给"启动
    /// 服务"：那台机器上重试不会改变结果，给一个点下去必然失败的按钮没用。
    var lastError: String?

    /// 设置。端口、绑定地址、凭据、重启预算都从这里取，没有第二份配置。
    /// 改完之后要 `reload(settings:)` 才会被下一次启动用上。
    private(set) var settings: ServiceSettings

    /// 这份设置对应的目录布局。缓存目录那一项可以被设置改掉（#12），所以它跟着
    /// 设置一起换，不是开局算一次就定死。
    private(set) var paths: LayaPaths

    private let interval: TimeInterval
    private var pump: Task<Void, Never>?

    private let layout: RuntimeLayout?
    private var runtime: ServiceRuntime?

    /// `layout` 为 nil 时这台机器上没有可用的内嵌 Runtime：界面照样开，
    /// 但起不了服务（也不该去猜一个系统 Python）。设置上写着"开放局域网但没填
    /// 凭据"时同理：那份配置不该拿去启动，与其启动一个连不上的服务，不如不开。
    init(layout: RuntimeLayout?, settings: ServiceSettings, paths: LayaPaths, interval: TimeInterval = 5) {
        self.layout = layout
        self.settings = settings
        self.paths = paths
        self.interval = interval
        runtime = Self.makeRuntime(layout: layout, settings: settings, paths: paths)
    }

    /// 换一份设置，并按它重建运行时。
    ///
    /// 正在跑的服务不动：那是上一次启动的产物。但下一次启动、以及下一次自动
    /// 重启用的是新的端口、绑定地址与重启预算。不改就会留下"设置里改了端口而
    /// 探测还打在旧端口上"那种对不上的状态。
    func reload(settings: ServiceSettings) {
        self.settings = settings
        paths = LayaPaths(settings: settings)
        runtime = Self.makeRuntime(layout: layout, settings: settings, paths: paths)
    }

    /// 按一份设置造出运行时。nil = 这份设置在这台机器上跑不起来。
    private static func makeRuntime(
        layout: RuntimeLayout?, settings: ServiceSettings, paths: LayaPaths
    ) -> ServiceRuntime? {
        guard let layout else { return nil }
        let target = settings.target()
        guard target.securityProblem == nil else { return nil }
        return ServiceRuntime(
            configuration: ServiceController.Configuration(
                paths: paths,
                interpreter: layout.interpreter,
                arguments: target.arguments,
                environment: target.environment(layout: layout, cache: paths.modelCache),
                host: target.host,
                port: target.port,
                expectedModels: target.models,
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
        // 下载进度跟着同一轮心跳走：菜单上的"下载 N 个进行中"和面板里的
        // 任务列表读的是同一份事实，不需要第二个轮询周期。
        if let downloadService {
            let count = (try? await downloadService.listTasks())?.count ?? 0
            downloadCount = count
        } else {
            downloadCount = 0
        }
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
