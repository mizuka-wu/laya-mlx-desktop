import Foundation
import Darwin

/// `/health` 的载荷。上游 `laya_mlx/serve.py` 的 `health()` 就是这个形状：
///
/// ```text
/// {"status": "ok", "loaded": [...], "revisions": {...}, "device": "metal",
///  "device_is_preference": false, "checkpoint_devices": {...}, "cpu_fallbacks": {...}}
/// ```
///
/// 配了 `LAYA_API_KEY` 而调用方没带凭据时，`/health` **不返回 401**，返回
/// `{"status":"ok"}`（`LIVENESS_ONLY`）。所以"没有 loaded 键"不等于"模型没加载"，
/// 只等于"我看不出来"——这条区分是 `HealthProbe.modelState` 存在的理由。
public struct HealthSample: Equatable, Sendable {
    public var status: String?
    /// `loaded` 键**存在与否**要单独记：`LIVENESS_ONLY` 没有这个键。
    public var hasLoadedField: Bool
    public var loaded: [String]
    public var device: String?
    /// true = 没有 resident checkpoint，`device` 只是配置偏好，不是实际算力的位置。
    public var deviceIsPreference: Bool

    public init(
        status: String? = nil,
        hasLoadedField: Bool = false,
        loaded: [String] = [],
        device: String? = nil,
        deviceIsPreference: Bool = false
    ) {
        self.status = status
        self.hasLoadedField = hasLoadedField
        self.loaded = loaded
        self.device = device
        self.deviceIsPreference = deviceIsPreference
    }

    /// 只有 `{"status":"ok"}`：服务活着，但模型状态看不出来。
    public var isLivenessOnly: Bool { !hasLoadedField }
}

/// 探不到时的原因。区分它们才有办法判断"重试有没有用"。
public enum HealthFailure: Equatable, Sendable {
    /// 连不上：端口上没人听，或者连接被拒。
    case connectionRefused
    case http(status: Int)
    case payload(String)
    case other(String)
}

public enum HealthOutcome: Equatable, Sendable {
    /// 200 且带 `loaded`：模型状态可以据此判断。
    case reachable(HealthSample)
    /// 200 但没有 `loaded` 键：服务活着，模型状态看不出来。
    case livenessOnly
    /// 503：admission 槽位满了。进程是好的，别按故障重启。
    case busy
    /// 401/403：凭据不对（`/health` 本身不会走到这里，前置代理会）。
    case unauthenticated
    case unreachable(HealthFailure)
}

/// 一条阻塞的 TCP 连接，只在健康检查里活一次探测的时间。
///
/// 为什么是裸 socket 而不是 URLSession：这个探针只需要知道"127.0.0.1 上那个
/// 端口答不答、答的是不是我们要的东西"。裸 socket 没有会话状态也没有线程池，
/// 还能把"连接被拒"（端口上没人听）与"超时"（有人听但挤不进去）分开——
/// 单 worker 池上 `/health` 会被一个大请求挤到排队，一次超时不代表服务死了。
///
/// 只支持 IPv4 字面量与 `localhost`。`LAYA_HOST=::1` 这类 IPv6 绑定不在
/// 首发范围内（默认只监听 127.0.0.1，见 issue #17）。
final class TCPStream {
    private let descriptor: Int32
    private let timeout: TimeInterval
    /// 请求头里的 `Host:`。HTTP/1.1 里没有它就不算一个合法请求：
    /// uvicorn 背后的 h11 直接回 `400 Invalid HTTP request received`，
    /// 于是健康检查会把一个完全正常的服务读成"无响应"，
    /// 而自动重启会去重启一个根本没坏的服务。
    private let authority: String

    private init(descriptor: Int32, timeout: TimeInterval, authority: String) {
        self.descriptor = descriptor
        self.timeout = timeout
        self.authority = authority
    }

    /// 连上 host:port。连不上返回 nil：调用方只需要知道"这里没有服务"。
    static func connect(host: String, port: UInt16, timeout: TimeInterval) -> TCPStream? {
        let literal = host == "localhost" ? "127.0.0.1" : host
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        guard inet_pton(AF_INET, literal, &address.sin_addr) == 1 else {
            return nil
        }

        let descriptor = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard descriptor >= 0 else { return nil }

        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { pointer in
                Darwin.connect(descriptor, pointer, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if connected != 0 {
            Darwin.close(descriptor)
            return nil
        }
        return TCPStream(descriptor: descriptor, timeout: timeout, authority: "\(host):\(port)")
    }

    /// 发一个 GET 并读完响应。返回 nil = 中途断了或读超时。
    func get(path: String, bearer: String?) -> (status: Int, body: String)? {
        applyReadTimeout()

        var request = "GET \(path) HTTP/1.1\r\nHost: \(authority)\r\n"
            + "Accept: application/json\r\nConnection: close\r\n"
        if let bearer, !bearer.isEmpty {
            request += "Authorization: Bearer \(bearer)\r\n"
        }
        request += "\r\n"

        guard sendAll(Data(request.utf8)) else { return nil }
        guard let response = read(), let split = response.range(of: "\r\n\r\n") else { return nil }

        let head = String(response[response.startIndex ..< split.lowerBound])
        guard let status = head.split(separator: "\r\n").first?
            .split(separator: " ").dropFirst().first, let code = Int(status.prefix(3))
        else {
            return nil
        }
        let body = String(response[split.upperBound...])
        return (code, body)
    }

    private func applyReadTimeout() {
        var limit = timeval(
            tv_sec: Int(Int32(timeout)),
            tv_usec: Int32((timeout - Double(Int(timeout))) * 1_000_000)
        )
        // 读超时必须有：连上了但挤不进去时（单 worker 池被大请求占满），
        // 没有这个就会一直挂在 recv 上，健康检查反而成了拖垮服务的那个请求。
        setsockopt(
            descriptor,
            SOL_SOCKET,
            SO_RCVTIMEO,
            &limit,
            socklen_t(MemoryLayout<timeval>.size)
        )
    }

    private func sendAll(_ payload: Data) -> Bool {
        var remaining = payload
        while !remaining.isEmpty {
            let written = remaining.withUnsafeBytes { buffer in
                send(descriptor, buffer.baseAddress!, buffer.count, 0)
            }
            guard written > 0 else { return false }
            remaining.removeFirst(written)
        }
        return true
    }

    /// 读到 Content-Length 够了就停。服务端不回闭连接时，等到 EOF 会白等一个超时。
    private func read() -> String? {
        var received = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while received.count < 65_536 {
            let read = recv(descriptor, &buffer, buffer.count, 0)
            if read <= 0 { break }
            received.append(contentsOf: buffer[0 ..< read])
            if let text = String(data: received, encoding: .utf8),
                let end = text.range(of: "\r\n\r\n"),
                let length = contentLength(in: String(text[..<end.lowerBound])),
                text.distance(from: end.upperBound, to: text.endIndex) >= length
            {
                break
            }
        }
        return String(data: received, encoding: .utf8)
    }

    private func contentLength(in head: String) -> Int? {
        for line in head.split(separator: "\r\n").dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2,
                parts[0].lowercased().replacingOccurrences(of: " ", with: "") == "content-length"
            else { continue }
            return Int(parts[1].trimmingCharacters(in: .whitespaces))
        }
        return nil
    }

    func close() {
        Darwin.close(descriptor)
    }
}

/// 健康检查。同步阻塞，只在后台队列上调用。
public struct HealthProbe: Sendable {
    /// 单次请求超时。默认 3s：`/health` 不占 admission 槽位，正常应在毫秒级返回。
    public var timeout: TimeInterval

    public init(timeout: TimeInterval = 3) {
        self.timeout = timeout
    }

    /// 探测目标。`LAYA_HOST` 绑成 `0.0.0.0` 时仍然走 loopback：要知道的是
    /// "这台机器上的这个服务"，不是"网络上有没有什么东西"。
    /// `localhost` 与 `::1` 也归到 `127.0.0.1`：TCPStream 只走 IPv4，
    /// 不归一化的话 `LAYA_HOST=::1` 会连不上而不是走 loopback。
    public static func probeHost(bindHost: String) -> String {
        switch bindHost {
        case "", "0.0.0.0", "localhost", "::1", "[::1]": return "127.0.0.1"
        default: return bindHost
        }
    }

    /// 端口上有没有人在听。只用于**启动前**的冲突检测（issue #8）：
    /// 我们自己启动的服务也在这里返回 true，调用方要先把自己排除掉。
    public static func isListening(host: String, port: UInt16, timeout: TimeInterval = 0.5) -> Bool {
        guard let socket = TCPStream.connect(host: host, port: port, timeout: timeout) else {
            return false
        }
        socket.close()
        return true
    }

    public func probe(host: String, port: UInt16, bearer: String?) -> HealthOutcome {
        guard let socket = TCPStream.connect(host: host, port: port, timeout: timeout) else {
            return .unreachable(.connectionRefused)
        }
        defer { socket.close() }

        guard let response = socket.get(path: "/health", bearer: bearer) else {
            return .unreachable(.payload("读不到响应"))
        }
        switch response.status {
        case 200 ... 299:
            guard let object = try? JSONSerialization
                .jsonObject(with: Data(response.body.utf8)) as? [String: Any]
            else {
                return .unreachable(.payload("响应不是 JSON 对象"))
            }
            return .reachable(
                HealthSample(
                    status: object["status"] as? String,
                    hasLoadedField: object["loaded"] != nil,
                    loaded: (object["loaded"] as? [String]) ?? [],
                    device: object["device"] as? String,
                    deviceIsPreference: (object["device_is_preference"] as? Bool) ?? false
                )
            )
        case 401, 403:
            return .unauthenticated
        case 503:
            return .busy
        default:
            return .unreachable(.http(status: response.status))
        }
    }

    /// 由 `/health` 的结果推 model_status（#7：服务健康与模型就绪分开表达）。
    ///
    /// - 看不出来时返回 `.unknown`，不返回 `.notLoaded`：配了 `LAYA_API_KEY`
    ///   的部署上 `/health` 只有 `{"status":"ok"}`，把它读成"模型未加载"会让
    ///   Tray 在模型明明已加载时长期报错。
    /// - `previouslyLoaded` 用来区分"从来没加载过"与"被 idle_unload 卸载了"。
    public static func modelState(
        expected: [String],
        outcome: HealthOutcome?,
        previouslyLoaded: [String] = []
    ) -> ServiceStatus.ModelState {
        guard !expected.isEmpty else { return .notConfigured }
        guard let outcome else { return .unknown }

        let sample: HealthSample
        switch outcome {
        case let .reachable(loaded):
            sample = loaded
        case .livenessOnly, .busy, .unauthenticated, .unreachable:
            return .unknown
        }

        // 没有 loaded 键 = 看不出来，不是"没加载"。
        guard !sample.isLivenessOnly else { return .unknown }
        let missing = Set(expected).subtracting(sample.loaded)
        guard !missing.isEmpty else { return .loaded }
        if !Set(missing).isDisjoint(with: Set(previouslyLoaded)) {
            return .unloaded
        }
        return .notLoaded
    }
}
