import Foundation

/// 用户数据目录里的固定位置（issue #14）。
///
/// 为什么单独放一个类型：PID 记录、日志、模型缓存这三样东西 CLI 与 Tray 都
/// 要找，路径写两遍就会漂移（一边写 `Application Support`，一边写 `Caches`）。
///
/// 为什么不用 `~/Library/Caches`：模型缓存要跨重启保留，而磁盘清理工具会把
/// `Caches` 当成可丢弃的；删掉 `Application Support/Laya` 才是干净的卸载。
///
/// 这是一个**布局**，不是全局单例：产品代码用 `LayaPaths()`，自检与测试用
/// `LayaPaths(dataDirectory:)` 指到临时目录，不去碰真的用户目录。
public struct LayaPaths: Equatable, Sendable {

    /// 产品默认位置。
    public static var defaultDataDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)
            .appendingPathComponent("Laya", isDirectory: true)
    }

    public let dataDirectory: URL

    /// 服务身份记录：PID、可执行文件、端口、启动时间。
    ///
    /// 放磁盘上而不是放内存里，是因为 CLI 是一次性进程：`start` 退出之后
    /// 服务还得继续跑，下一次 `status` 与 `stop` 要能重新认出同一个服务。
    public let runFile: URL

    /// 服务进程的 stdout 与 stderr。
    public let logFile: URL

    /// 模型缓存根目录，即 `HF_HOME`。下载的文件在它的 `hub` 子目录下。
    ///
    /// 可以被设置改掉（#12）：一块 512 GB 的外置盘上放模型是这台机器的常见用法。
    public let modelCache: URL

    /// 设置文件（#12）。与 PID 记录一样放在数据目录下，删掉这个目录就是干净的卸载。
    public let settingsFile: URL

    public init(
        dataDirectory: URL = LayaPaths.defaultDataDirectory,
        modelCacheOverride: URL? = nil
    ) {
        self.dataDirectory = dataDirectory
        runFile = dataDirectory
            .appendingPathComponent("run", isDirectory: true)
            .appendingPathComponent("service.json", isDirectory: false)
        logFile = dataDirectory
            .appendingPathComponent("logs", isDirectory: true)
            .appendingPathComponent("service.log", isDirectory: false)
        settingsFile = dataDirectory
            .appendingPathComponent("settings.json", isDirectory: false)
        modelCache = modelCacheOverride
            ?? dataDirectory.appendingPathComponent("models", isDirectory: true)
    }

    /// 把设置里写的路径展开成目录。`~` 开头的写法也算：手改 `settings.json` 的
    /// 人写的就是这种写法。
    public static func directory(_ path: String) -> URL {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
    }

    /// 按一份设置组布局：缓存目录那一项跟着设置走（#12）。
    public init(settings: ServiceSettings) {
        self.init(modelCacheOverride: settings.modelCache.map(Self.directory))
    }

    /// `HF_HOME/hub`：huggingface_hub 真正往里写快照的目录。
    public var hubCache: URL {
        modelCache.appendingPathComponent("hub", isDirectory: true)
    }

}
