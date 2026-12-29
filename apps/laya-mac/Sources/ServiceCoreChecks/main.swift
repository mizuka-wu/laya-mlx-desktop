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
