import Foundation
import Darwin
import ServiceCore

/// ServiceCore 的自检：状态机、健康检查、端口冲突、进程树终止。
///
///     swift run ServiceCoreChecks
///
/// 退出码：0 全部通过 / 1 有失败项。覆盖的是 issue #6 #7 #8 的验收条件：
/// 启动超时、递增退避、重启上限、503/401 不算故障、端口冲突要报实际端口、
/// 终止时连子进程树一起死、凭据不落盘。
///
/// 这里刻意用真的 socket 与真的子进程，不用假的替身：端口冲突和进程树这两件
/// 事出错的地方就在"与内核打交道"的那一层，替身测不到。

/// 一个真的监听套接字，用来制造"端口被占用"。
final class FakeListener {
    private var descriptor: Int32 = -1
    let port: UInt16

    private init(descriptor: Int32, port: UInt16) {
        self.descriptor = descriptor
        self.port = port
    }
    /// 在 127.0.0.1 上占一个端口。`port = 0` 让内核分配一个空闲端口。
    /// `close()` 之后这个端口就是空闲的。
    static func open(port requested: UInt16 = 0) -> FakeListener? {
        let descriptor = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard descriptor >= 0 else { return nil }

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        guard inet_pton(AF_INET, "127.0.0.1", &address.sin_addr) == 1 else {
            Darwin.close(descriptor)
            return nil
        }
        address.sin_port = requested.bigEndian

        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(descriptor, 4) == 0 else {
            Darwin.close(descriptor)
            return nil
        }

        var assigned = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &assigned) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(descriptor, $0, &length)
            }
        }
        guard named == 0 else {
            Darwin.close(descriptor)
            return nil
        }

        return FakeListener(descriptor: descriptor, port: UInt16(bigEndian: assigned.sin_port))
    }

    func close() {
        if descriptor >= 0 { Darwin.close(descriptor) }
        descriptor = -1
    }
}

/// 一个会答 /health 的假服务：真的监听套接字加一条后台队列。
/// 用来测"探到 200 之后运行时怎么走"，不测推理本身。
final class FakeService {
    private var descriptor: Int32 = -1
    let port: UInt16
    private let queue = DispatchQueue(label: "laya.checks.fake-service")

    /// 与上游 /health 同形：status / loaded / device / device_is_preference。
    static let payload =
        #"{"status":"ok","loaded":["laya"],"device":"metal","device_is_preference":false}"#

    /// 缺 `Host:` 头时按 uvicorn 的样子回 400。
    ///
    /// 这不是为了逼真：HTTP/1.1 里没有 Host 不算一个合法请求，真的 uvicorn
    /// 就是这么答的（第一次跑真机时探针就是这样被读成"服务无响应"的）。
    /// 让替身也这么做，探针哪天不把 Host 带上，下面的检查就会红。
    static let rejected = "Invalid HTTP request received."

    init?(port requested: UInt16 = 0) {
        let descriptor = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard descriptor >= 0 else { return nil }

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        guard inet_pton(AF_INET, "127.0.0.1", &address.sin_addr) == 1 else {
            Darwin.close(descriptor)
            return nil
        }
        address.sin_port = requested.bigEndian

        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(descriptor, 16) == 0 else {
            Darwin.close(descriptor)
            return nil
        }

        var assigned = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &assigned) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(descriptor, $0, &length)
            }
        }
        guard named == 0 else {
            Darwin.close(descriptor)
            return nil
        }

        self.descriptor = descriptor
        port = UInt16(bigEndian: assigned.sin_port)

        queue.async {
            while true {
                let client = accept(descriptor, nil, nil)
                if client < 0 { break }
                // 每条连接都单独关：健康检查发的是 Connection: close，
                // 服务端不关的话探测要一直等到读超时才拿得到响应。
                var incoming = [UInt8](repeating: 0, count: 2048)
                let read = Darwin.recv(client, &incoming, incoming.count, 0)
                let request = read > 0 ? String(decoding: incoming[0..<read], as: UTF8.self) : ""
                let accepted = request.contains("\r\nHost: ")
                let body = accepted ? Self.payload : Self.rejected
                let head = accepted
                    ? "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n"
                    : "HTTP/1.1 400 Bad Request\r\nContent-Type: text/plain\r\n"
                let response = Data((head + "Content-Length: \(body.utf8.count)\r\n"
                    + "Connection: close\r\n\r\n" + body).utf8)
                response.withUnsafeBytes { buffer in
                    _ = Darwin.send(client, buffer.baseAddress!, buffer.count, 0)
                }
                Darwin.close(client)
            }
        }
    }

    func close() {
        if descriptor >= 0 { Darwin.close(descriptor) }
        descriptor = -1
    }
}

/// 跑完所有检查，失败时非 0 退出。
final class CheckRunner {
    private let files = FileManager.default
    private let scratch: URL
    private var failures: [String] = []

    init() {
        scratch = files.temporaryDirectory
            .appendingPathComponent("laya-service-checks-\(UUID().uuidString)", isDirectory: true)
        try? files.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    private func check(_ name: String, _ body: () -> Bool) {
        if body() {
            print("  ok   \(name)")
        } else {
            print("  FAIL \(name)")
            failures.append(name)
        }
    }

    /// 一个能答 /health 的 HTTP 服务，用 python 起。拿不到 Runtime 时返回 nil，
    /// 相关检查按"跳过"处理，不算失败。
    private var python: URL? {
        ["/opt/homebrew/bin/python3", "/usr/bin/python3"]
            .map { URL(fileURLWithPath: $0) }
            .first { files.isExecutableFile(atPath: $0.path) }
    }

    func run() -> Int32 {
        print("ServiceCore 自检")

        // ---- 状态机（issue #6）----

        check("Start 之后走 Starting → CheckingHealth → Running") {
            var machine = ServiceStateMachine()
            machine.handle(.startRequested(now: 0))
            machine.handle(.processStarted(pid: 4321, now: 1))
            machine.handle(.healthProbed(.reachable(HealthSample(hasLoadedField: true, loaded: ["laya"])), now: 2))
            return machine.snapshot.state == .running && machine.snapshot.service == .reachable
        }

        check("进程起来但一直不答话，60s 后判启动超时") {
            var machine = ServiceStateMachine()
            machine.handle(.startRequested(now: 0))
            machine.handle(.processStarted(pid: 1, now: 1))
            machine.handle(.tick(now: 30))
            let stillWaiting = machine.snapshot.state == .checkingHealth
            machine.handle(.tick(now: 62))
            return stillWaiting && machine.snapshot.state == .recovering
                && (machine.snapshot.lastError ?? "").contains("启动超时")
        }

        check("退避是递增的：第一次重试等 2s，不到点不动手") {
            var machine = ServiceStateMachine()
            machine.handle(.startRequested(now: 0))
            machine.handle(.processStarted(pid: 1, now: 1))
            machine.handle(.processExited(code: 1, now: 10))
            machine.handle(.tick(now: 11.9))
            let notYet = machine.snapshot.state == .recovering
            machine.handle(.tick(now: 12.1))
            return notYet && machine.snapshot.state == .starting
        }

        check("自动重启 3 次之后停止自动重启（SVC-08）") {
            var machine = ServiceStateMachine()
            machine.handle(.startRequested(now: 0))
            machine.handle(.processStarted(pid: 1, now: 1))
            var now: TimeInterval = 10
            for _ in 0 ..< 6 {
                machine.handle(.processExited(code: 1, now: now))
                if machine.snapshot.gaveUp { break }
                now += 120
                machine.handle(.tick(now: now))
                now += 1
            }
            return machine.snapshot.restarts == 3
                && machine.snapshot.gaveUp
                && (machine.snapshot.lastError ?? "").contains("停止自动重启")
        }

        check("503 与 401 不算健康丢失，不触发重启") {
            var machine = ServiceStateMachine()
            machine.handle(.startRequested(now: 0))
            machine.handle(.processStarted(pid: 1, now: 1))
            machine.handle(.healthProbed(.reachable(HealthSample(hasLoadedField: true, loaded: ["laya"])), now: 2))
            machine.handle(.healthProbed(.busy, now: 7))
            machine.handle(.healthProbed(.unauthenticated, now: 12))
            return machine.snapshot.state == .running && machine.snapshot.healthFailures == 0
        }

        check("一次超时不算掉，连续 3 次探不到才算（SVC-07）") {
            var machine = ServiceStateMachine()
            machine.handle(.startRequested(now: 0))
            machine.handle(.processStarted(pid: 1, now: 1))
            let alive = HealthSample(hasLoadedField: true, loaded: ["laya"])
            machine.handle(.healthProbed(.reachable(alive), now: 2))
            machine.handle(.healthProbed(.unreachable(.connectionRefused), now: 7))
            let singleTimeoutIsNotDown = machine.snapshot.state == .running
            machine.handle(.healthProbed(.reachable(alive), now: 12))
            machine.handle(.healthProbed(.unreachable(.connectionRefused), now: 17))
            machine.handle(.healthProbed(.unreachable(.connectionRefused), now: 22))
            machine.handle(.healthProbed(.unreachable(.connectionRefused), now: 27))
            return singleTimeoutIsNotDown && machine.snapshot.state == .recovering
        }

        check("手动 Stop 之后重新 Start 会重置重启预算") {
            var machine = ServiceStateMachine()
            machine.handle(.startRequested(now: 0))
            machine.handle(.processStarted(pid: 1, now: 1))
            machine.handle(.stopRequested(now: 5))
            machine.handle(.processExited(code: nil, now: 6))
            machine.handle(.startRequested(now: 7))
            return machine.snapshot.restarts == 0 && machine.snapshot.state == .starting
        }

        check("重启 20 次之后仍然停在\"已放弃\"，不会无限重试") {
            var machine = ServiceStateMachine()
            machine.handle(.startRequested(now: 0))
            machine.handle(.processStarted(pid: 1, now: 1))
            var now: TimeInterval = 10
            for _ in 0 ..< 40 {
                machine.handle(.processExited(code: 1, now: now))
                now += 120
                machine.handle(.tick(now: now))
                if machine.snapshot.gaveUp { break }
            }
            return machine.snapshot.restarts == 3 && machine.snapshot.gaveUp
        }

        // ---- 四层状态协议（issue #7）----

        check("模型没下载时服务仍算可用：service 与 model 分开判") {
            // /health 回 200 但 loaded 是空的：服务活着，模型没就绪。
            let outcome: HealthOutcome = .reachable(HealthSample(status: "ok", hasLoadedField: true, loaded: []))
            return HealthProbe.modelState(expected: ["laya"], outcome: outcome) == .notLoaded
        }

        check("配了 API key 时 /health 只有 status，不能读成\"模型未加载\"") {
            // 上游的 LIVENESS_ONLY：{"status":"ok"}，没有 loaded 键。
            let outcome: HealthOutcome = .reachable(HealthSample(status: "ok"))
            return HealthProbe.modelState(expected: ["laya"], outcome: outcome) == .unknown
        }

        check("被 idle_unload 卸载与从来没加载过，是两件事") {
            let gone: HealthOutcome = .reachable(HealthSample(hasLoadedField: true, loaded: []))
            return HealthProbe.modelState(expected: ["laya"], outcome: gone, previouslyLoaded: ["laya"]) == .unloaded
                && HealthProbe.modelState(expected: ["laya"], outcome: gone) == .notLoaded
        }

        check("四层各自独立：进程在、服务繁忙、模型状态看不出来") {
            var machine = ServiceStateMachine()
            machine.expectedModels = ["laya"]
            machine.handle(.startRequested(now: 0))
            machine.handle(.processStarted(pid: 1, now: 1))
            machine.handle(.healthProbed(.reachable(HealthSample(hasLoadedField: true, loaded: ["laya"])), now: 2))
            machine.handle(.healthProbed(.busy, now: 7))
            let status = machine.status(port: 8000)
            return status.process == .running
                && status.service == .busy
                && status.model == .unknown
                && !status.isReady
        }

        check("模型就绪时 isReady 为真，摘要里能看出来") {
            var machine = ServiceStateMachine()
            machine.expectedModels = ["laya"]
            machine.handle(.startRequested(now: 0))
            machine.handle(.processStarted(pid: 1, now: 1))
            machine.handle(.healthProbed(.reachable(HealthSample(hasLoadedField: true, loaded: ["laya"])), now: 2))
            let status = machine.status(port: 8000)
            return status.isReady
                && status.summary.contains("服务运行中")
                && status.summary.contains("模型已加载")
                && status.machineRepresentation.contains("model    loaded")
        }

        // ---- 健康检查（真 socket）----

        check("端口空闲时判定为可用") {
            guard let listener = FakeListener.open() else { return false }
            let port = listener.port
            listener.close()
            return PortCheck.conflict(at: "127.0.0.1", port: port) == nil
        }

        check("端口被占用时报冲突，并且报的是实际端口（SVC-06）") {
            guard let listener = FakeListener.open() else { return false }
            defer { listener.close() }
            guard case let .occupied(port)? = PortCheck.conflict(at: "127.0.0.1", port: listener.port) else {
                return false
            }
            return port == listener.port
        }

        check("探测目标始终走 loopback") {
            HealthProbe.probeHost(bindHost: "0.0.0.0") == "127.0.0.1"
                && HealthProbe.probeHost(bindHost: "localhost") == "127.0.0.1"
                && HealthProbe.probeHost(bindHost: "192.168.1.20") == "192.168.1.20"
        }

        // ---- 进程树与身份（issue #6）----

        check("终止服务时子进程树一起死（SVC-02）") {
            let marker = scratch.appendingPathComponent("child-pid")
            // sh 把 sleep 放到后台再 wait：只杀掉 sh 的话，sleep 会活下来继续
            // 占着资源，下一次启动就会撞上端口冲突。
            let launch = ServiceLaunch(
                executable: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", "sleep 300 & echo $! > \(marker.path); wait"]
            )
            guard case let .success(service) = ServiceLauncher.launch(launch) else { return false }
            Thread.sleep(forTimeInterval: 0.5)

            guard let text = try? String(contentsOf: marker, encoding: .utf8),
                let child = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                return false
            }
            let childAlive = ProcessTree.isAlive(of: child)
            let groupGone = service.terminate(timeout: 2)
            return childAlive && groupGone && !ProcessTree.isAlive(of: child)
        }

        check("PID 不等于服务正常：能认出 pid 上跑的不是我们的服务") {
            let launch = ServiceLaunch(
                executable: URL(fileURLWithPath: "/bin/sleep"),
                arguments: ["300"]
            )
            guard case let .success(service) = ServiceLauncher.launch(launch) else { return false }
            // 等 exec 完成：posix_spawn 返回时子进程可能还没换掉镜像，这时
            // proc_pidpath 读到的不是最终的可执行文件。
            Thread.sleep(forTimeInterval: 0.3)
            let isOurs = service.isStillOurs
            _ = service.terminate(timeout: 2)
            Thread.sleep(forTimeInterval: 0.2)
            // 进程已经退出：这时再拿同一个 pid 去问，答案必须是"不是我们的服务"。
            return isOurs && !service.isStillOurs && !service.isAlive
        }

        check("启动一个不存在的解释器时给出原因，不换端口重试") {
            let launch = ServiceLaunch(executable: URL(fileURLWithPath: "/nonexistent/python3"))
            guard case let .failure(error) = ServiceLauncher.launch(launch) else { return false }
            guard case .executableMissing = error else { return false }
            return true
        }

        // ---- 日志脱敏（issue #8 的 SEC-03）----

        check("HF token 与 Bearer 头不落盘") {
            let redactor = LogRedactor(secrets: ["sk-very-secret-value-123"])
            let line = """
            download failed for https://huggingface.co/x/resolve/main/model.safetensors?token=hf_AAAAAAAAAAAAAAAAAAAAAA
            request failed with Authorization: Bearer sk-very-secret-value-123
            """
            let result = redactor.redact(line)
            return !result.contains("hf_AAAAAAAAAAAAAAAAAAAAAA")
                && !result.contains("sk-very-secret-value-123")
                && result.contains("Bearer ***")
        }

        check("脱敏只动凭据，不吃正常文本") {
            let redactor = LogRedactor()
            let line = "2026-12-30 10:00:00 健康检查超时，端口 8000 上无人监听"
            return redactor.redact(line) == line
        }

        // ---- 服务运行时（issue #6 的起停、恢复、重新发现）----

        check("端口上已有 Laya 服务时不重复启动（SVC-05）") {
            guard let service = FakeService() else { return false }
            defer { service.close() }
            let controller = ServiceController(configuration: ServiceController.Configuration(
                interpreter: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", "sleep 300"],
                port: service.port,
                expectedModels: ["laya"]
            ))
            switch controller.start(now: 0) {
            case let .portOccupied(conflict):
                guard case let .answeredHealth(port, loaded) = conflict else { return false }
                return port == service.port && loaded == ["laya"] && !controller.isRunning
            default:
                return false
            }
        }

        check("认出已有服务，探到 /health 之后才算 Running") {
            guard let service = FakeService() else { return false }
            defer { service.close() }
            let controller = ServiceController(configuration: ServiceController.Configuration(
                interpreter: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", "sleep 300"],
                port: service.port,
                expectedModels: ["laya"]
            ))
            guard case let .success(child) = ServiceLauncher.launch(
                ServiceLaunch(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "sleep 300"])
            ) else { return false }

            let record = ServiceDiscovery.Record(
                pid: child.pid,
                executable: "/bin/sh",
                host: "127.0.0.1",
                port: service.port,
                startedAt: Date()
            )
            guard controller.attach(record: record, now: 1) else { return false }
            let status = controller.check(now: 2)
            _ = controller.stop(now: 3)
            return status.process == .running && status.model == .loaded && status.isReady
        }

        check("服务崩了能认出来，并按退避自动重启（SVC-07）") {
            guard let listener = FakeListener.open() else { return false }
            let port = listener.port
            listener.close()
            let controller = ServiceController(configuration: ServiceController.Configuration(
                interpreter: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", "sleep 300"],
                port: port
            ))
            guard case let .launched(pid) = controller.start(now: 0) else { return false }
            Thread.sleep(forTimeInterval: 0.4)
            kill(pid, SIGKILL)
            Thread.sleep(forTimeInterval: 0.4)

            // 进程已经不在了：这一轮必须判为故障，不能报"还在跑"。
            let crashed = controller.check(now: 100)
            // 退避（2s）到点之后应当自己重来一次。
            let revived = controller.check(now: 200)
            let restarted = controller.isRunning
            _ = controller.stop(now: 201)
            return crashed.process == .failed && !crashed.isReady
                && revived.process == .starting && restarted
        }

        check("停服时子进程树一起退出，状态回到未运行（SVC-02）") {
            guard let listener = FakeListener.open() else { return false }
            let port = listener.port
            listener.close()
            let controller = ServiceController(configuration: ServiceController.Configuration(
                interpreter: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", "sleep 300 & sleep 600; wait"],
                port: port
            ))
            guard case .launched = controller.start(now: 0) else { return false }
            Thread.sleep(forTimeInterval: 0.4)
            let stopped = controller.stop(now: 1)
            let status = controller.check(now: 2)
            return stopped && status.process == .absent && !controller.isRunning
        }

        check("PID 对不上可执行文件时不把它当成服务") {
            // 起一个真的 sleep 占住这个 PID：路径对得上才算"我们的服务"。
            guard case let .success(sleeper) = ServiceLauncher.launch(
                ServiceLaunch(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["300"])
            ) else { return false }
            Thread.sleep(forTimeInterval: 0.2)

            let file = scratch.appendingPathComponent("record.json")
            guard case .nothing = ServiceDiscovery.discover(at: file) else { return false }

            let record = ServiceDiscovery.Record(
                pid: sleeper.pid,
                executable: "/bin/sleep",
                host: "127.0.0.1",
                port: 8000,
                startedAt: Date()
            )
            // 可执行文件对不上：这个 PID 可能已经被别的程序拿去用了。
            var wrong = record
            wrong.executable = "/bin/cat"
            guard ServiceDiscovery.write(wrong, to: file) else { return false }
            guard case .stale = ServiceDiscovery.discover(at: file) else { return false }

            guard ServiceDiscovery.write(record, to: file) else { return false }
            guard case .alive = ServiceDiscovery.discover(at: file) else { return false }

            // 进程退出之后同一个 PID 不能再算服务（PID 会被回收）。
            _ = sleeper.terminate(timeout: 2)
            Thread.sleep(forTimeInterval: 0.3)
            guard case .stale = ServiceDiscovery.discover(at: file) else { return false }
            return true
        }

        // ---- 会话（issue #15：CLI 与 Tray 共用的那一层）----

        check("子进程的 stdout 与 stderr 落进日志文件") {
            let paths = LayaPaths(dataDirectory: scratch.appendingPathComponent("日志"))
            let launch = ServiceLaunch(
                executable: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", "echo 标准输出; echo 标准错误 >&2"],
                logFile: paths.logFile
            )
            guard case let .success(child) = ServiceLauncher.launch(launch) else { return false }
            var waited = 0.0
            while child.isAlive, waited < 5 {
                Thread.sleep(forTimeInterval: 0.05)
                waited += 0.05
            }
            guard let text = try? String(contentsOf: paths.logFile, encoding: .utf8) else {
                return false
            }
            return text.contains("标准输出") && text.contains("标准错误")
        }

        check("会话认得出已经在跑的服务，不再启动第二个（SVC-05）") {
            guard case let .success(sleeper) = ServiceLauncher.launch(
                ServiceLaunch(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["300"])
            ) else { return false }
            Thread.sleep(forTimeInterval: 0.2)

            let paths = LayaPaths(dataDirectory: scratch.appendingPathComponent("会话"))
            let session = ServiceSession(target: ServiceTarget(port: 8902), paths: paths)
            guard ServiceDiscovery.write(
                ServiceDiscovery.Record(
                    pid: sleeper.pid,
                    executable: "/bin/sleep",
                    host: "127.0.0.1",
                    port: 8902,
                    startedAt: Date()
                ),
                to: paths.runFile
            ) else { return false }

            guard case .adopted(let pid) = session.start() else { return false }
            let stopped = session.stop()
            return pid == sleeper.pid && stopped
        }

        check("停服之后清掉记录，不让下一次查询认一个来路不明的 PID") {
            guard case let .success(sleeper) = ServiceLauncher.launch(
                ServiceLaunch(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["300"])
            ) else { return false }
            Thread.sleep(forTimeInterval: 0.2)

            let paths = LayaPaths(dataDirectory: scratch.appendingPathComponent("停服"))
            let session = ServiceSession(target: ServiceTarget(port: 8903), paths: paths)
            guard ServiceDiscovery.write(
                ServiceDiscovery.Record(
                    pid: sleeper.pid,
                    executable: "/bin/sleep",
                    host: "127.0.0.1",
                    port: 8903,
                    startedAt: Date()
                ),
                to: paths.runFile
            ) else { return false }
            guard session.stop() else { return false }
            return session.discover() == .nothing && !files.fileExists(atPath: paths.runFile.path)
        }

        check("Tray 起的服务会在磁盘上留记录，CLI 那一侧才认得出来") {
            let paths = LayaPaths(dataDirectory: scratch.appendingPathComponent("跨进程"))
            let configuration = ServiceController.Configuration(
                paths: paths,
                interpreter: URL(fileURLWithPath: "/bin/sleep"),
                arguments: ["300"],
                port: 8904
            )
            let tray = ServiceController(configuration: configuration)
            guard case let .launched(pid) = tray.start(now: 0) else { return false }
            // 没有这条记录，CLI 的 status 与 stop 都无从下手：它是个跑完就退的
            // 进程，除了这个文件没有别的办法知道服务在哪儿。
            guard files.fileExists(atPath: paths.runFile.path) else { return false }

            let cli = ServiceSession(target: ServiceTarget(port: 8904), paths: paths)
            guard case let .alive(record) = cli.discover(), record.pid == pid,
                record.executable == "/bin/sleep", record.port == 8904
            else { return false }
            guard cli.stop() else { return false }
            guard !files.fileExists(atPath: paths.runFile.path) else { return false }

            // 记录没了之后，同一份配置再启动一次不该还认那个 PID。
            let again = ServiceController(configuration: configuration)
            guard case .launched = again.start(now: 1) else { return false }
            _ = again.stop(now: 2)
            return true
        }

        check("日志按级别过滤：Traceback 这种没有级别词的行算错误") {
            let paths = LayaPaths(dataDirectory: scratch.appendingPathComponent("级别过滤"))
            try? files.createDirectory(at: paths.logFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            let text = """
            INFO:     Application startup complete.
            WARNING: 模型 routing 还在加载，稍后重试
            ERROR: Connection refused
            Traceback (most recent call last):
            """
            try? text.write(to: paths.logFile, atomically: true, encoding: .utf8)
            let store = LogStore(file: paths.logFile)
            let errors = store.tail(level: .error)
            guard errors.count == 2,
                errors.contains(where: { $0.contains("refused") }),
                errors.contains(where: { $0.contains("Traceback") })
            else { return false }
            // 面板显示的是过滤之后的内容，复制的也是它：这里漏一行，用户就少看一行。
            return store.tail(level: .warning).count == 1 && store.tail().count == 4
        }

        check("窗口切在行中间时丢掉半行，面板里的每一行都是磁盘上的整行") {
            let paths = LayaPaths(dataDirectory: scratch.appendingPathComponent("滚动不丢行"))
            try? files.createDirectory(at: paths.logFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            let text = (0..<200).map {
                "第 \($0) 行：这一行足够长，长到 200 字节的窗口一定会把它从中间切开"
            }.joined(separator: "\n")
            try? text.write(to: paths.logFile, atomically: true, encoding: .utf8)
            let store = LogStore(file: paths.logFile)
            let window = store.tail(maxBytes: 200, level: nil)
            let onDisk = text.split(separator: "\n").map(String.init)
            guard !window.isEmpty, window.count < onDisk.count else { return false }
            return window.allSatisfy { onDisk.contains($0) }
        }

        check("诊断包默认打掉凭据，关掉调试模式之后连绝对路径也不带（SEC-03）") {
            let paths = LayaPaths(dataDirectory: scratch.appendingPathComponent("诊断包"))
            try? files.createDirectory(at: paths.logFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            let token = "hf_abcdefghijklmnopqrstuvwxyz123456"
            let key = "laya-secret-api-key-value"
            let home = NSHomeDirectory()
            let text = """
            读取 \(home)/Library/Application Support/Laya/models 失败，Authorization: Bearer \(key)
            下载失败：hf_abcdefghijklmnopqrstuvwxyz123456
            """
            try? text.write(to: paths.logFile, atomically: true, encoding: .utf8)
            let store = LogStore(file: paths.logFile)
            let status = ServiceStatus()

            let open = Diagnostics.contents(
                of: store, status: status, options: Diagnostics.Options(secrets: [key]))
            guard !open.log.contains(token), !open.log.contains(key) else { return false }
            guard open.log.contains(home) else { return false }

            let closed = Diagnostics.contents(
                of: store, status: status,
                options: Diagnostics.Options(includePaths: false, secrets: [key]))
            guard !closed.log.contains(home), !closed.environment.contains(home) else { return false }
            return closed.log.contains("~")
        }

        check("诊断包打成 zip，用户双击就能解开") {
            let paths = LayaPaths(dataDirectory: scratch.appendingPathComponent("打包"))
            try? files.createDirectory(at: paths.logFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? "INFO: 启动完成\n".write(to: paths.logFile, atomically: true, encoding: .utf8)
            let contents = Diagnostics.contents(
                of: LogStore(file: paths.logFile), status: ServiceStatus())
            let out = scratch.appendingPathComponent("导出")
            try? files.createDirectory(at: out, withIntermediateDirectories: true)
            guard case let .success(archive) = Diagnostics.export(contents, to: out) else { return false }
            guard archive.lastPathComponent.hasSuffix(".zip"),
                let size = try? FileManager.default.attributesOfItem(atPath: archive.path)[.size] as? Int
            else { return false }
            return size > 200
        }

        check("关掉自动重启之后一次都不重试；开着时按递增退避重试（#12）") {
            var off = ServiceStateMachine(policy: ServiceSettings(autoRestart: false).policy)
            off.handle(.processExited(code: 1, now: 0))
            // 预算为零：第一次崩完就停手，不进退避等待，也不给"已自动重启 3 次"这种假话。
            guard off.snapshot.gaveUp, off.nextAttemptAt == nil else { return false }

            var open = ServiceStateMachine(policy: ServiceSettings().policy)
            open.handle(.processExited(code: 1, now: 0))
            guard !open.snapshot.gaveUp, open.nextAttemptAt == 2 else { return false }
            open.handle(.tick(now: 3))
            guard open.snapshot.state == .starting else { return false }
            open.handle(.processExited(code: 1, now: 4))
            guard open.nextAttemptAt == 14 else { return false }

            // 预算用完就停手：无限重试的机器会一直把模型往内存里灌。
            var spent = ServiceStateMachine(policy: ServiceSettings().policy)
            spent.handle(.processExited(code: 1, now: 0))
            spent.handle(.tick(now: 3))
            spent.handle(.processExited(code: 1, now: 4))
            spent.handle(.tick(now: 15))
            spent.handle(.processExited(code: 1, now: 16))
            guard spent.snapshot.restarts == 3, spent.snapshot.gaveUp, spent.nextAttemptAt == nil else {
                return false
            }
            // 预算用完之后再来一次也不该重新给满 3 次机会：那正是"重启 20 次"
            // 那种把机器钉死在 100% 磁盘占用上的形态。
            spent.handle(.tick(now: 78))
            return spent.snapshot.state == .recovering && spent.nextAttemptAt == nil
        }

        check("设置写下去再读回来还是同一份；缺键的旧文件回默认值") {
            let paths = LayaPaths(dataDirectory: scratch.appendingPathComponent("设置"))
            try? files.createDirectory(at: paths.dataDirectory, withIntermediateDirectories: true)
            var settings = ServiceSettings()
            settings.port = 8123
            settings.networkScope = .openToLAN
            settings.apiKey = "Bearer-ish-value"
            settings.logLevel = .error
            guard settings.write(to: paths.settingsFile) else { return false }

            let (again, problem) = ServiceSettings.load(from: paths.settingsFile)
            guard problem == nil, again == settings else { return false }

            // 只有 port 的旧文件：缺的键回默认值，而不是整份设置一起作废。
            try? #"{"port": 9000}"#.write(to: paths.settingsFile, atomically: true, encoding: .utf8)
            let (partial, partialProblem) = ServiceSettings.load(from: paths.settingsFile)
            guard partialProblem == nil, partial.port == 9000,
                partial.autoRestart, partial.networkScope == .localOnly else { return false }

            // 坏文件要给出原因：静默回默认值等于把用户改过的端口悄悄改回去。
            try? "不是 JSON".write(to: paths.settingsFile, atomically: true, encoding: .utf8)
            let (broken, reason) = ServiceSettings.load(from: paths.settingsFile)
            return broken == ServiceSettings() && reason != nil
        }

        check("默认只绑 127.0.0.1；开放局域网必须有凭据（#12 #17）") {
            // 默认档位是这一条的底线：上游 LAYA_HOST 的默认值是 0.0.0.0。
            guard ServiceSettings().target().host == "127.0.0.1" else { return false }
            let open = ServiceSettings(networkScope: .openToLAN)
            guard open.target().securityProblem != nil, open.target().host == "0.0.0.0" else { return false }
            let keyed = ServiceSettings(networkScope: .openToLAN, apiKey: "0123456789abcdef")
            guard keyed.target().securityProblem == nil else { return false }
            // 命令行上把 --host 改成 0.0.0.0 也算：这一条不能只拦设置里的那条路。
            var overridden = ServiceTarget(host: "0.0.0.0")
            guard overridden.securityProblem != nil else { return false }
            overridden.apiKey = "0123456789abcdef"
            return overridden.securityProblem == nil
        }

        check("缓存校验分得清完整、没下完、下坏了（#13 MOD-03）") {
            let hub = scratch.appendingPathComponent("缓存/hub", isDirectory: true)
            let cache = ModelCache(root: hub)
            try? files.createDirectory(at: hub, withIntermediateDirectories: true)
            let manifest = #"{"metadata":{"total_size":200}}"#

            func seed(_ id: String, _ body: (URL, URL) -> Void) {
                let directory = cache.directory(for: id)
                let blobs = directory.appendingPathComponent("blobs", isDirectory: true)
                let snapshot = directory.appendingPathComponent("snapshots/main", isDirectory: true)
                for url in [blobs, snapshot] {
                    try? files.createDirectory(at: url, withIntermediateDirectories: true)
                }
                body(blobs, snapshot)
            }

            /// 快照里放的是别名，真数据在 blobs 里：跟着符号链接走才算得出大小。
            func link(_ name: String, _ blob: String, _ bytes: Int, from blobs: URL, to snapshot: URL) {
                let target = blobs.appendingPathComponent(blob)
                try? String(repeating: "x", count: bytes).write(to: target, atomically: true, encoding: .utf8)
                try? files.createSymbolicLink(
                    atPath: snapshot.appendingPathComponent(name).path, withDestinationPath: target.path)
            }

            seed("complete/model") { blobs, snapshot in
                try? manifest.write(to: snapshot.appendingPathComponent("model.safetensors.index.json"),
                                    atomically: true, encoding: .utf8)
                link("part-0.safetensors", "sha-a", 100, from: blobs, to: snapshot)
                link("part-1.safetensors", "sha-b", 100, from: blobs, to: snapshot)
            }
            seed("broken/model") { blobs, snapshot in
                try? manifest.write(to: snapshot.appendingPathComponent("model.safetensors.index.json"),
                                    atomically: true, encoding: .utf8)
                link("part-0.safetensors", "sha-c", 60, from: blobs, to: snapshot)
            }
            seed("partial/model") { blobs, _ in
                try? String(repeating: "x", count: 60)
                    .write(to: blobs.appendingPathComponent("sha-d.incomplete"), atomically: true, encoding: .utf8)
            }

            guard cache.readiness(of: "complete/model") == .ready,
                cache.readiness(of: "broken/model") == .truncated(expected: 200, actual: 60),
                cache.readiness(of: "partial/model") == .partial(bytes: 60),
                cache.readiness(of: "absent/model") == .absent
            else { return false }

            // 一个下坏了的模型不该被报成就绪：那正是"看起来是好的，其实加载不上"。
            guard cache.state(for: ["complete/model"]) == .ready,
                cache.state(for: ["broken/model"]) == .failed,
                cache.state(for: ["absent/model"]) == .queued
            else { return false }

            // 五分钟之内动过手算"正在下"：一个还在下的模型不该被报成坏了，
            // 那会让自动重启去杀一个正在下 12 GB 权重的进程。
            guard cache.state(for: ["partial/model"]) == .downloading else { return false }

            // 一小时没动过手的 .incomplete 不会再自己动，这一条算坏了。
            let stale = cache.directory(for: "partial/model").appendingPathComponent("blobs/sha-d.incomplete")
            try? files.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: stale.path)
            guard cache.state(for: ["partial/model"]) == .failed else { return false }

            // 删得掉才算"失败之后能重来"（MOD-02）。
            guard cache.remove("partial/model") else { return false }
            return !files.fileExists(atPath: cache.directory(for: "partial/model").path)
        }

        check("下载进度算得出百分比；算不出来的那一种会明说（#10 #13）") {
            let hub = scratch.appendingPathComponent("进度/hub", isDirectory: true)
            let cache = ModelCache(root: hub)
            try? files.createDirectory(at: hub, withIntermediateDirectories: true)

            let manifest = #"{"metadata":{"total_size":200}}"#

            /// 快照里放的是别名，真数据在 blobs 里。`links` 里第三项是"已经链接进
            /// 快照"的那些，`downloading` 是还在 `.incomplete` 里续写的那些。
            func seed(
                _ id: String,
                manifest: String?,
                links: [(name: String, blob: String, bytes: Int)],
                downloading: [String: Int] = [:]
            ) {
                let directory = cache.directory(for: id)
                let blobs = directory.appendingPathComponent("blobs", isDirectory: true)
                let snapshot = directory.appendingPathComponent("snapshots/main", isDirectory: true)
                for url in [blobs, snapshot] {
                    try? files.createDirectory(at: url, withIntermediateDirectories: true)
                }
                if let manifest {
                    try? manifest.write(to: snapshot.appendingPathComponent("model.safetensors.index.json"),
                                        atomically: true, encoding: .utf8)
                }
                for link in links {
                    let target = blobs.appendingPathComponent(link.blob)
                    try? String(repeating: "x", count: link.bytes).write(to: target, atomically: true, encoding: .utf8)
                    try? files.createSymbolicLink(
                        atPath: snapshot.appendingPathComponent(link.name).path, withDestinationPath: target.path)
                }
                for (blob, bytes) in downloading {
                    try? String(repeating: "x", count: bytes)
                        .write(to: blobs.appendingPathComponent("\(blob).incomplete"), atomically: true, encoding: .utf8)
                }
            }

            // 一半已经下完并链接好了，另一半还在 `.incomplete` 里续写：那 50 字节
            // 也是下下来的，不算进去就会把一条 75% 的进度条画成 50%。
            seed("half/model",
                 manifest: manifest,
                 links: [("part-0.safetensors", "sha-a", 100)],
                 downloading: ["sha-b": 50])
            // 单文件模型没有清单：没有"总共多大"这个事实，宁可不报。
            seed("single/model", manifest: nil, links: [("model.safetensors", "sha-c", 4096)])

            guard let down = cache.progress(of: "half/model"), abs(down - 0.75) < 0.001 else { return false }
            guard cache.progress(of: "single/model") == nil, cache.progress(of: "absent/model") == nil else {
                return false
            }
            // 大小也只数 blobs/：同一个 4 KB 的权重在界面上不该显示成 8 KB。
            return cache.entries().allSatisfy { $0.bytes == 150 || $0.bytes == 4096 }
        }

        check("服务答话但没配模型：仍算就绪，wait 也不会干等到超时") {
            guard let service = FakeService() else { return false }
            defer { service.close() }
            guard case let .success(sleeper) = ServiceLauncher.launch(
                ServiceLaunch(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["300"])
            ) else { return false }
            Thread.sleep(forTimeInterval: 0.2)

            let paths = LayaPaths(dataDirectory: scratch.appendingPathComponent("就绪"))
            let session = ServiceSession(target: ServiceTarget(port: service.port), paths: paths)
            guard ServiceDiscovery.write(
                ServiceDiscovery.Record(
                    pid: sleeper.pid,
                    executable: "/bin/sleep",
                    host: "127.0.0.1",
                    port: service.port,
                    startedAt: Date()
                ),
                to: paths.runFile
            ) else { return false }

            let status = session.inspect()
            let waited = session.wait(timeout: 3, interval: 0.2)
            _ = session.stop()
            // 少了 Host 头，假服务会像 uvicorn 一样回 400，这里就什么都读不到。
            guard status.isReady, status.service == .reachable, status.model == .notConfigured else {
                return false
            }
            guard case .ready = waited else { return false }
            return true
        }

        try? files.removeItem(at: scratch)

        if failures.isEmpty {
            print("全部通过")
            return 0
        }
        print("失败 \(failures.count) 项")
        return 1
    }
}

exit(CheckRunner().run())
