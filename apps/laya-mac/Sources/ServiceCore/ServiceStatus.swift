import Foundation

/// 四层状态协议（issue #7）。
///
/// 为什么拆成四层：`process` 只回答"子进程在不在"，`service` 只回答"HTTP 答不答"，
/// `model` 只回答"目标模型加载了没有"。上游 `/health` 在模型没加载时照样回 200，
/// 混成一个"启动失败"用户就没法区分"服务挂了"与"模型还没下完"。
///
/// 这个类型同时供 Tray UI 与 CLI `status` 使用：两边读同一份 `summary`，
/// 不各写一套判断。
public struct ServiceStatus: Codable, Equatable, Sendable {

    /// 第一层：进程是否存在。
    public enum ProcessState: String, Codable, Sendable {
        /// 没有我们启动的子进程。
        case absent
        /// 已 fork，还没过第一次健康检查。
        case starting
        /// 子进程活着。
        case running
        /// 已发终止信号，还在等子进程树退出。
        case stopping
        /// 非预期退出：崩溃、被杀、或启动后立刻退出。
        case failed
    }

    /// 第二层：HTTP 服务是否能响应。与模型是否就绪无关。
    public enum ServiceState: String, Codable, Sendable {
        /// 还没探过，或子进程根本不在。
        case unknown
        /// `/health` 回 200。
        case reachable
        /// 503：进程活着但 admission 槽位满了。不是故障。
        case busy
        /// 401/403：配了 `LAYA_API_KEY` 而探测没带凭据。服务是活的。
        case unauthenticated
        /// 超时或连不上。
        case unresponsive
    }

    /// 第三层：目标模型是否已加载。
    public enum ModelState: String, Codable, Sendable {
        /// 没配置任何模型，服务不需要加载。
        case notConfigured
        /// 服务不可达，无从判断。
        case unknown
        /// 配置里有，但 `/health` 的 `loaded` 里没有它。
        case notLoaded
        /// 已加载。
        case loaded
        /// 曾经加载过，之后被 `LAYA_IDLE_UNLOAD_SECONDS` 卸载了。
        case unloaded
    }

    /// 第四层：模型下载是否完成。与"是否已加载进内存"是两件事。
    public enum DownloadState: String, Codable, Sendable {
        /// 没有下载任务。
        case none
        case queued
        case downloading
        /// 字节下完了，在校验哈希。
        case verifying
        case ready
        case failed
    }

    public var process: ProcessState = .absent
    public var service: ServiceState = .unknown
    public var model: ModelState = .notConfigured
    public var download: DownloadState = .none

    /// 上一次探到的已加载模型。与 `model` 那一层是一对：一个是"看不看得出来"，
    /// 一个是"具体是哪几个"（issue #10 的模型面板要按名字标出来）。
    public var loaded: [String] = []

    /// 服务实际监听的端口。端口冲突时这里填的是**冲突的那个端口**，
    /// 不是我们换过去的那个（issue #8：不许静默换端口）。
    public var port: UInt16?
    public var pid: Int32?

    /// 一行原因，给 UI 与 CLI 直接显示用。
    public var detail: String?

    public init() {}

    /// 服务可用且模型就绪。UI 的"就绪"徽章与 CLI 的 `status` 都问这个。
    ///
    /// `notConfigured` 也算就绪：没配模型时根本没有"模型就绪"可等，服务能答话
    /// 就是就绪。把它算作未就绪会让一个空载的服务永远停在"启动中"，
    /// 并把自动重启的预算耗在一个没坏的服务上。
    public var isReady: Bool {
        guard process == .running, service == .reachable || service == .busy else { return false }
        return model == .loaded || model == .notConfigured
    }

    /// 是否处于"还在起来"的中间态：UI 不该在这时候显示"启动失败"。
    public var isStarting: Bool {
        process == .starting || process == .stopping
    }

    /// 给用户看的一行摘要。顺序按"最该知道的事"排：先进程，再服务，再模型。
    public var summary: String {
        var pieces: [String] = []

        switch process {
        case .absent:
            pieces.append("服务未运行")
        case .starting:
            pieces.append("服务启动中")
        case .running:
            pieces.append("服务运行中")
        case .stopping:
            pieces.append("服务停止中")
        case .failed:
            if let pid {
                pieces.append("服务进程已退出（pid \(pid)）")
            } else {
                pieces.append("服务进程已退出")
            }
        }

        switch service {
        case .unknown:
            break
        case .reachable:
            break
        case .busy:
            pieces.append("并发已满，请求会被拒绝")
        case .unauthenticated:
            pieces.append("健康检查未带凭据，看不到模型状态")
        case .unresponsive:
            pieces.append("服务无响应")
        }

        switch model {
        case .notConfigured:
            break
        case .unknown:
            break
        case .notLoaded:
            pieces.append("模型未加载")
        case .loaded:
            pieces.append("模型已加载")
        case .unloaded:
            pieces.append("模型已卸载")
        }

        switch download {
        case .downloading:
            pieces.append("模型下载中")
        case .verifying:
            pieces.append("模型校验中")
        case .failed:
            pieces.append("模型下载失败")
        case .none, .queued, .ready:
            break
        }

        if let detail, !detail.isEmpty {
            pieces.append(detail)
        }
        return pieces.joined(separator: "，")
    }

    /// 给 `laya-ctl status` 与诊断包用的键值形式。
    public var machineRepresentation: String {
        var lines = [
            "process  \(process.rawValue)",
            "service  \(service.rawValue)",
            "model    \(model.rawValue)",
            "download \(download.rawValue)",
        ]
        lines.append("port     \(port.map(String.init) ?? "—")")
        lines.append("pid      \(pid.map(String.init) ?? "—")")
        if let detail, !detail.isEmpty {
            lines.append("detail   \(detail)")
        }
        return lines.joined(separator: "\n")
    }
}
