import Foundation
import LayaRuntime

/// 起一个服务需要知道的全部事实（issue #15）。
///
/// 为什么在 Swift 侧拼环境变量，而不是直接调用包内的
/// `Contents/Resources/bin/laya-serve`：那样 CLI 与 Tray 就各调一次 shell，
/// 两边传进去的东西不一样，"验证过的 Runtime 布局"与"产品实际用的布局"
/// 就不是同一份代码了。这里的键名与 `packaging/scripts/runtime_env.sh`、
/// `laya_mlx/serve.py` 的模块文档一致。
public struct ServiceTarget: Equatable, Sendable {

    /// 绑定地址。默认只监听 loopback（issue #17：局域网访问必须显式打开）。
    /// 上游 `LAYA_HOST` 的默认值是 `0.0.0.0`，所以这里必须显式给。
    public var host: String

    /// 期望的端口。被占用时报错，不换个端口重试（#8 的 SVC-06）。
    public var port: UInt16

    /// 预加载的 checkpoint，对应 `LAYA_MODELS`（逗号分隔）。
    /// 空 = 交给服务自己决定（上游语义：预加载 routing 会用到的那些）。
    public var models: [String]

    /// 预加载开关，对应 `LAYA_PRELOAD`。nil = 不设置，用上游默认（开）。
    public var preload: Bool?

    /// Bearer 凭据，对应 `LAYA_API_KEY`。
    public var apiKey: String?

    /// 推理设备，对应 `LAYA_DEVICE`。nil = 交给服务自己选。
    public var device: String?

    public init(
        host: String = "127.0.0.1",
        port: UInt16 = 8000,
        models: [String] = [],
        preload: Bool? = nil,
        apiKey: String? = nil,
        device: String? = nil
    ) {
        self.host = host
        self.port = port
        self.models = models
        self.preload = preload
        self.apiKey = apiKey
        self.device = device
    }

    /// 服务进程的 argv（解释器之后的部分）。
    ///
    /// 入口是 `admin.serve_integration` 而不是 `laya_mlx.serve`：前者在 import
    /// 时就把 Admin API 的路由挂上（模型下载），再调上游的 `main()`。这样
    /// Tray、laya-ctl、手动启动三条路都走同一份带 Admin API 的服务，
    /// 不依赖包内那个 shell 包装器。admin 模块由 build_runtime.sh 保证存在。
    public var arguments: [String] { ["-m", "admin.serve_integration"] }

    /// 这个目标能不能拿去启动（issue #17）。
    ///
    /// 绑在 loopback 之外而没有任何访问控制时返回原因：局域网里任何一台机器都
    /// 能连进来，而这条服务能读走模型目录里的东西。设置里改档位与命令行上的
    /// `--host` 覆盖都算，两条路都过这里，所以不存在"从命令行绕过去"的口子。
    public var securityProblem: String? {
        let loopback = host == "127.0.0.1" || host == "localhost" || host == "::1"
        guard !loopback else { return nil }
        guard let apiKey, !apiKey.isEmpty else {
            return "绑在 \(host) 上却没有访问令牌：同一网络里的任何机器都能连进来"
        }
        return nil
    }

    /// 子进程要的环境。**整份重建**，不从父进程继承：开发机上残留的
    /// `PYTHONPATH` / `PYTHONHOME` 会让子进程用错解释器（#5 的验收）。
    ///
    /// `HF_HOME` 指到数据目录下：模型权重与安装包分离（#13），但缓存必须落在
    /// 一个我们能列出来、也能一键清掉的地方，而不是 `~/.cache/huggingface`。
    public func environment(layout: RuntimeLayout, cache: URL? = nil) -> [String: String] {
        var extra: [String: String] = [
            "LAYA_HOST": host,
            "LAYA_PORT": String(port),
        ]
        if !models.isEmpty { extra["LAYA_MODELS"] = models.joined(separator: ",") }
        if let preload { extra["LAYA_PRELOAD"] = preload ? "1" : "0" }
        if let apiKey { extra["LAYA_API_KEY"] = apiKey }
        if let device { extra["LAYA_DEVICE"] = device }
        if let cache { extra["HF_HOME"] = cache.path }
        return layout.environment(extra: extra)
    }
}

/// 一次"与这台机器上的 Laya 服务对话"的会话（issue #15）。
///
/// 两条约束决定了它的形状：
///
/// - **CLI 是一次性进程**。`start` 退出之后服务还得继续跑，下一次 `status` 与
///   `stop` 要能重新认出同一个服务，所以"现在跑着的是哪个进程"记在磁盘上
///   （`run/service.json`），不在进程内存里。会话本身不带可变态：同一份配置
///   构造两次，看到的事实一定相同。
/// - **记不下来的服务等于没人管得着的服务**。它一直占着端口，而下一轮启动
///   只会得到"端口被占用"。所以记录写不进去时 `start` 会把刚起的进程停掉。
///
/// 与 `ServiceController` 的分工：这里是**一次性查询**（CLI 用），那里是
/// **持续看护**（Tray 每 5s 一跳，掉线自动重启）。`inspect()` 刻意不推进状态机，
/// 也不会顺手重启——`status` 是查询，重启是 `restart` 的事。
public struct ServiceSession {

    /// 磁盘上那条记录怎么读。
    public enum Found: Equatable, Sendable {
        /// 记录里的进程还在，而且跑的还是我们认得的那个可执行文件。
        case alive(ServiceDiscovery.Record)
        /// 记录还在，但那个进程已经不能当成服务了。
        case stale(ServiceDiscovery.Record)
        /// 没有记录。
        case nothing
    }

    public enum Start: Equatable, Sendable {
        case launched(pid: Int32)
        /// 已经在跑了，这一轮没有启动第二个实例（SVC-05）。
        case adopted(pid: Int32)
        case portOccupied(PortConflict)
        case failed(String)
    }

    public enum Wait: Equatable, Sendable {
        case ready(ServiceStatus)
        /// 到点了还没就绪。`reason` 要能区分"进程已经没了"与"还在加载模型"。
        case timedOut(ServiceStatus)
    }

    public let target: ServiceTarget
    public let paths: LayaPaths

    /// nil = 手上没有可用的 Runtime 布局：只能读状态与停服，起不了新的。
    public let layout: RuntimeLayout?

    private let probe = HealthProbe()

    public init(
        target: ServiceTarget,
        layout: RuntimeLayout? = nil,
        paths: LayaPaths = LayaPaths()
    ) {
        self.target = target
        self.layout = layout
        self.paths = paths
    }

    // MARK: - 发现

    /// 现在跑着的那个服务。判定标准与 `ServiceController` 一致：
    /// 先看 PID 上还有没有进程，再核对那个进程跑的是不是我们认得的可执行文件。
    public func discover() -> Found {
        switch ServiceDiscovery.discover(at: paths.runFile) {
        case .alive(let record): return .alive(record)
        case .stale(let record): return .stale(record)
        case .nothing: return .nothing
        }
    }

    // MARK: - 起停

    /// 起服务，或认出已经在跑的那个。
    ///
    /// 顺序是**先查记录、再查端口、最后启动**：已经在跑时不再启动第二个；
    /// 端口上是不认识的东西时直接报错，并带上实际端口。
    public func start() -> Start {
        switch discover() {
        case .alive(let record):
            return .adopted(pid: record.pid)
        case .stale:
            // 记录过期了：清掉，否则它会挡住下一次启动。
            clear()
        case .nothing:
            break
        }

        guard let layout else {
            return .failed("找不到内嵌 Python Runtime，请用 --bundle 或 --runtime 指定")
        }
        let host = HealthProbe.probeHost(bindHost: target.host)
        if let conflict = PortCheck.conflict(at: host, port: target.port) {
            return .portOccupied(conflict)
        }

        let launch = ServiceLaunch(
            executable: layout.interpreter,
            arguments: target.arguments,
            environment: target.environment(layout: layout, cache: paths.modelCache),
            logFile: paths.logFile
        )
        guard case let .success(child) = ServiceLauncher.launch(launch) else {
            return .failed("启动子进程失败：\(layout.interpreter.path)")
        }

        let record = ServiceDiscovery.Record(
            pid: child.pid,
            executable: layout.interpreter.path,
            host: target.host,
            port: target.port,
            startedAt: Date()
        )
        guard ServiceDiscovery.write(record, to: paths.runFile) else {
            _ = child.terminate()
            return .failed("写不进去 \(paths.runFile.path)：没有记录的服务没人停得掉")
        }
        return .launched(pid: child.pid)
    }

    /// 停掉服务，连子进程树一起，并清掉记录。
    ///
    /// 清记录不是收尾工作：PID 号码会被回收，留着一条过期记录就等于让下一次
    /// `status` 去认一个来路不明的进程。
    ///
    /// - Returns: true = 已经确认整组都不在了。
    public func stop() -> Bool {
        guard case let .alive(record) = discover() else {
            clear()
            return true
        }
        let gone = ProcessTree.terminate(pid: record.pid)
        if gone { clear() }
        return gone
    }

    // MARK: - 状态

    /// 读一份状态。四层各自判断，判断依据是实际进程 + 一次真实探测。
    public func inspect() -> ServiceStatus {
        var machine = ServiceStateMachine(policy: .standard)
        machine.expectedModels = target.models

        switch discover() {
        case .nothing:
            return withDownload(machine.status(port: target.port, detail: "没有服务记录"))
        case .stale(let record):
            return withDownload(machine.status(port: record.port, detail: "记录里的进程已经不在了"))
        case .alive(let record):
            let clock = Date().timeIntervalSince1970
            // 先给进程层，再给服务层：一个还活着的 PID 不等于服务能用
            // （#7 的验收：不能仅凭 PID 判断服务正常）。
            machine.handle(.processStarted(pid: record.pid, now: clock))
            machine.handle(.healthProbed(
                probe.probe(
                    host: HealthProbe.probeHost(bindHost: record.host),
                    port: record.port,
                    bearer: target.apiKey
                ),
                now: clock
            ))
            return withDownload(machine.status(port: record.port))
        }
    }

    /// 把第四层补上：缓存里没有的就是没有，正在下的也不算就绪（#13）。
    ///
    /// 判断本身在 `ModelCache` 里，`ServiceController` 走的是同一份，所以 Tray
    /// 与命令行上看到的是同一个答案。
    private func withDownload(_ status: ServiceStatus) -> ServiceStatus {
        guard !target.models.isEmpty else { return status }
        var status = status
        status.download = ModelCache(root: paths.hubCache).state(for: target.models)
        return status
    }

    /// 一直探到就绪或超时。进程没了就立刻停手，不用一直探到超时为止。
    public func wait(timeout: TimeInterval, interval: TimeInterval = 0.5) -> Wait {
        let deadline = Date().timeIntervalSince1970 + timeout
        var latest = inspect()
        while Date().timeIntervalSince1970 < deadline {
            if latest.isReady { return .ready(latest) }
            if latest.process == .absent { return .timedOut(latest) }
            Thread.sleep(forTimeInterval: interval)
            latest = inspect()
        }
        return .timedOut(latest)
    }

    /// 删掉记录。
    private func clear() {
        try? FileManager.default.removeItem(at: paths.runFile)
    }
}
