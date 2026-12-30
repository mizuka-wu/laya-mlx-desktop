import Foundation

/// 设置（issue #12）。
///
/// 一份可以整体替换的值：读盘、改字段、写盘。界面与命令行都从这里取配置，
/// 所以"改了端口之后界面显示的还是旧端口"这类问题没有存在的余地——这里没有
/// 第二份配置，也就没有对不上的可能。
public struct ServiceSettings: Equatable, Sendable, Codable {

    /// 网络访问范围。
    public enum NetworkScope: String, Equatable, Sendable, Codable, CaseIterable {

        /// 只绑 127.0.0.1。默认，也是唯一不需要额外条件就能用的档位。
        case localOnly

        /// 绑 0.0.0.0：局域网里任何一台机器都能连进来。必须有凭据。
        case openToLAN

        /// 交给服务的 `LAYA_HOST`。
        public var bindHost: String {
            self == .localOnly ? "127.0.0.1" : "0.0.0.0"
        }
    }

    /// 开机启动。
    public var launchAtLogin: Bool

    /// 关掉 Tray 之后服务继续跑。默认开：用户关的是管理界面，不是推理运行时。
    /// 关掉这一项时，退出 Tray 会连带停掉服务（#12 的验收）。
    public var keepRunningOnQuit: Bool

    /// 服务端口。被占用时报错，**不换个端口重试**（#8 的 SVC-06）。
    public var port: UInt16

    /// 模型缓存根目录，即 `HF_HOME`。nil = 用 `LayaPaths` 的默认位置。
    public var modelCache: String?

    /// 掉了之后要不要自动重启。关掉之后一次都不重试。
    public var autoRestart: Bool

    /// 一轮故障里最多自动重启几次。`autoRestart` 关掉时这一项不参与判断。
    public var restartBudget: Int

    public var networkScope: NetworkScope

    /// Bearer 凭据，对应 `LAYA_API_KEY`。开放局域网时必须有。
    public var apiKey: String?

    /// 日志级别：日志面板默认只看这一级，导出诊断包时也按这一级裁剪。
    public var logLevel: LogLevel

    /// 预加载开关，对应 `LAYA_PRELOAD`。nil = 不设置，用上游默认（开）。
    public var preload: Bool?

    /// 默认模型，对应 `LAYA_MODELS`。模型面板里"设为默认"改的就是这一项：
    /// 它同时决定 `model_status` 与 `model_download_status` 要按哪一个模型判断。
    public var defaultModel: String?

    public init(
        launchAtLogin: Bool = false,
        keepRunningOnQuit: Bool = true,
        port: UInt16 = 8000,
        modelCache: String? = nil,
        autoRestart: Bool = true,
        restartBudget: Int = 3,
        networkScope: NetworkScope = .localOnly,
        apiKey: String? = nil,
        logLevel: LogLevel = .info,
        preload: Bool? = nil,
        defaultModel: String? = nil
    ) {
        self.launchAtLogin = launchAtLogin
        self.keepRunningOnQuit = keepRunningOnQuit
        self.port = port
        self.modelCache = modelCache
        self.autoRestart = autoRestart
        self.restartBudget = restartBudget
        self.networkScope = networkScope
        self.apiKey = apiKey
        self.logLevel = logLevel
        self.preload = preload
        self.defaultModel = defaultModel
    }

    /// 状态机策略。关掉自动重启时预算归零：一次都不重试，而不是"再试三次"。
    public var policy: ServiceStateMachine.Policy {
        var policy = ServiceStateMachine.Policy.standard
        policy.restartBudget = autoRestart ? restartBudget : 0
        return policy
    }

    /// 起服务要用的目标。端口、绑定地址、凭据都从这里取，不从别处取。
    ///
    /// 这一份设置能不能拿去启动，看的是产物上的 `ServiceTarget.securityProblem`：
    /// 只有一处判断，所以设置里改与命令行上覆盖是同一条规则。
    public func target(models: [String] = [], device: String? = nil) -> ServiceTarget {
        ServiceTarget(
            host: networkScope.bindHost,
            port: port,
            models: models.isEmpty ? defaultModel.map { [$0] } ?? [] : models,
            preload: preload,
            apiKey: apiKey,
            device: device
        )
    }

    /// 落盘用的键名与默认值都写在这里：一份旧文件缺了某个键时，缺的那个
    /// 回到默认值，而不是整份设置一起作废。
    private enum CodingKeys: String, CodingKey {
        case launchAtLogin
        case keepRunningOnQuit
        case port
        case modelCache
        case autoRestart
        case restartBudget
        case networkScope
        case apiKey
        case logLevel
        case preload
        case defaultModel
    }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        launchAtLogin = try box.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? false
        keepRunningOnQuit = try box.decodeIfPresent(Bool.self, forKey: .keepRunningOnQuit) ?? true
        port = try box.decodeIfPresent(UInt16.self, forKey: .port) ?? 8000
        modelCache = try box.decodeIfPresent(String.self, forKey: .modelCache)
        autoRestart = try box.decodeIfPresent(Bool.self, forKey: .autoRestart) ?? true
        restartBudget = try box.decodeIfPresent(Int.self, forKey: .restartBudget) ?? 3
        networkScope = try box.decodeIfPresent(NetworkScope.self, forKey: .networkScope) ?? .localOnly
        apiKey = try box.decodeIfPresent(String.self, forKey: .apiKey)
        logLevel = try box.decodeIfPresent(LogLevel.self, forKey: .logLevel) ?? .info
        preload = try box.decodeIfPresent(Bool.self, forKey: .preload)
        defaultModel = try box.decodeIfPresent(String.self, forKey: .defaultModel)
    }

    public func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(launchAtLogin, forKey: .launchAtLogin)
        try box.encode(keepRunningOnQuit, forKey: .keepRunningOnQuit)
        try box.encode(port, forKey: .port)
        try box.encodeIfPresent(modelCache, forKey: .modelCache)
        try box.encode(autoRestart, forKey: .autoRestart)
        try box.encode(restartBudget, forKey: .restartBudget)
        try box.encode(networkScope, forKey: .networkScope)
        try box.encodeIfPresent(apiKey, forKey: .apiKey)
        try box.encode(logLevel, forKey: .logLevel)
        try box.encodeIfPresent(preload, forKey: .preload)
        try box.encodeIfPresent(defaultModel, forKey: .defaultModel)
    }

    /// 读设置。读不出来时返回默认值而不是失败：一个坏掉的设置文件不该让
    /// 整个管理界面打不开，但要把原因带出去，好让界面有机会说清楚。
    public static func load(from file: URL) -> (settings: ServiceSettings, problem: String?) {
        guard let data = try? Data(contentsOf: file) else {
            return (ServiceSettings(), nil)
        }
        do {
            let settings = try JSONDecoder().decode(ServiceSettings.self, from: data)
            return (settings, nil)
        } catch {
            return (ServiceSettings(), "设置文件读不出来（\(error.localizedDescription)），已按默认值处理")
        }
    }

    /// 写设置。父目录不存在时一并建出来。
    public func write(to file: URL) -> Bool {
        let directory = file.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: directory.path) {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            } catch {
                return false
            }
        }
        do {
            let data = try JSONEncoder().encode(self)
            return (try? data.write(to: file, options: .atomic)) != nil
        } catch {
            return false
        }
    }
}
