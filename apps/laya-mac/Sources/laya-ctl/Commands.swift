import Foundation
import LayaRuntime
import ServiceCore

/// 命令行参数。`--port 8000`、`--port=8000`、`--no-wait` 三种写法都认。
struct Arguments {
    let words: [String]

    init(_ words: [String] = []) {
        self.words = words
    }

    /// `--port 8000` 与 `--port=8000` 都认。`name` 按命令行上敲的样子写
    /// （带 `--`），与 `flag` 一致：少一层拼装，就少一处写错的地方。
    func option(_ name: String) -> String? {
        for index in words.indices {
            if words[index] == name, index + 1 < words.count {
                return words[index + 1]
            }
            if words[index].hasPrefix("\(name)=") {
                return String(words[index].dropFirst(name.count + 1))
            }
        }
        return nil
    }

    func flag(_ names: String...) -> Bool {
        names.contains { words.contains($0) }
    }

    func number<T: LosslessStringConvertible>(_ name: String, as type: T.Type) -> T? {
        option(name).flatMap { T($0) }
    }
}

enum Commands {

    // MARK: - service

    static func service(verb: String, arguments: Arguments) -> Int32 {
        switch verb {
        case "start":
            return start(arguments: arguments, restarting: false)
        case "restart":
            return start(arguments: arguments, restarting: true)
        case "status":
            return status(arguments: arguments)
        case "stop":
            return stop(arguments: arguments)
        default:
            return deny("未知操作：service \(verb)")
        }
    }

    private static func start(arguments: Arguments, restarting: Bool) -> Int32 {
        let paths = LayaPaths()

        let resolved = resolve(arguments)
        guard case let .success(layout) = resolved else {
            // 环境不满足停在 78：Intel、Rosetta、系统版本过低这些情况下，重试
            // 不会改变结果，所以脚本也不该拿它去进重启循环。
            // RuntimeError 的 description 自己就带"找不到内嵌 Python Runtime"，
            // 前面别再拼一遍。
            if case let .failure(error) = resolved { return deny("\(error)") }
            return deny("找不到可用的内嵌 Python Runtime")
        }

        let target = target(arguments, paths: paths)
        if let problem = target.securityProblem {
            return deny(problem)
        }

        let session = ServiceSession(target: target, layout: layout, paths: paths)
        if restarting {
            // 停不干净也继续往下走：端口没空下来的话，下面会把它报成端口冲突。
            _ = session.stop()
        }

        print("runtime  \(layout.root.path)")
        switch session.start() {
        case .adopted(let pid):
            print("服务     已经有一个在跑了（pid \(pid)），没有启动第二个")
            return 0
        case let .portOccupied(conflict):
            switch conflict {
            case let .answeredHealth(port, loaded):
                return notReady(
                    "端口 \(port) 上已经有一个 Laya 服务（已加载：\(loaded.joined(separator: ", "))）"
                )
            case let .occupied(port):
                return notReady("端口 \(port) 已经被别的东西占用")
            }
        case let .failed(reason):
            return notReady(reason)
        case .launched(let pid):
            print("服务     已启动（pid \(pid)），等待健康检查…")
        }

        guard !arguments.flag("--no-wait") else {
            print("服务     没有等待健康检查，用 `laya-ctl service status` 复查")
            return 0
        }

        let timeout = arguments.number("--timeout", as: Double.self) ?? 120
        switch session.wait(timeout: timeout) {
        case let .ready(status):
            print("就绪     \(status.summary)")
            return 0
        case let .timedOut(status):
            return notReady("\(Int(timeout))s 内没到就绪：\(status.summary)")
        }
    }

    /// 读一份状态。**只查不重启**：`status` 是查询，重启是 `restart` 的事。
    ///
    /// 这里不解析 Runtime 位置：查询不需要解释器，只要知道端口上有没有人答话。
    private static func status(arguments: Arguments) -> Int32 {
        let session = ServiceSession(target: target(arguments), paths: LayaPaths())
        let status = session.inspect()
        print(arguments.flag("--machine") ? status.machineRepresentation : status.summary)
        return status.isReady ? 0 : 3
    }

    private static func stop(arguments: Arguments) -> Int32 {
        let session = ServiceSession(target: target(arguments), paths: LayaPaths())
        guard case let .alive(record) = session.discover() else {
            return notReady("服务没有在跑")
        }
        guard session.stop() else {
            return notReady("pid \(record.pid) 那一组里还有活着的进程，端口可能还占着")
        }
        print("服务     已停止（pid \(record.pid)）")
        return 0
    }

    // MARK: - logs

    /// 读服务日志。日志里可能出现凭据，所以这里只打印，不往别处复制。
    static func logs(arguments: Arguments) -> Int32 {
        let path = LayaPaths().logFile.path
        guard let handle = FileHandle(forReadingAtPath: path) else {
            return notReady("还没有日志文件：\(path)")
        }

        if arguments.flag("-f", "--follow") {
            print("（跟着日志尾部走，Ctrl-C 退出）")
            while true {
                let chunk = (try? handle.read(upToCount: 4096)) ?? Data()
                if chunk.isEmpty {
                    Thread.sleep(forTimeInterval: 0.5)
                } else {
                    FileHandle.standardOutput.write(chunk)
                }
            }
        }

        let lines = arguments.number("-n", as: Int.self)
            ?? arguments.number("--lines", as: Int.self)
            ?? 50
        handle.seek(toFileOffset: 0)
        let text = String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self)
        for line in text.split(separator: "\n").suffix(lines) {
            print(line)
        }
        return 0
    }

    // MARK: - models

    /// 缓存里有什么、服务里已经加载了什么。这两件事分开列：
    /// 下载完不等于已经加载进内存，反过来也不等于没下过（#7 的四层协议）。
    static func models(arguments: Arguments) -> Int32 {
        let paths = LayaPaths()
        let session = ServiceSession(target: target(arguments), paths: paths)
        let counter = ByteCountFormatter()
        counter.countStyle = .file

        print("缓存     \(paths.hubCache.path)")
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: paths.hubCache.path)) ?? []
        for entry in entries.sorted() where entry.hasPrefix("models--") {
            let directory = paths.hubCache.appendingPathComponent(entry, isDirectory: true)
            let name = entry
                .replacingOccurrences(of: "models--", with: "")
                .replacingOccurrences(of: "--", with: "/")
            print("  \(name)  \(counter.string(fromByteCount: bytes(in: directory)))")
        }
        if entries.isEmpty { print("  （空）") }

        guard case let .alive(record) = session.discover() else {
            // 没在跑不等于这条命令失败了：缓存照样列得出来。
            print("已加载   服务没有在跑，看不出来")
            return 0
        }
        let outcome = HealthProbe().probe(
            host: HealthProbe.probeHost(bindHost: record.host),
            port: record.port,
            bearer: arguments.option("--api-key")
        )
        print("已加载   \(loaded(in: outcome))")
        return 0
    }

    /// `blobs` 里才是真的文件；`snapshots` 下面全是软链接，两边都数会重复计数。
    private static func bytes(in directory: URL) -> Int64 {
        let blobs = directory.appendingPathComponent("blobs", isDirectory: true)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: blobs.path) else {
            return 0
        }
        return names.reduce(Int64(0)) { total, name in
            let attributes = try? FileManager.default.attributesOfItem(
                atPath: blobs.appendingPathComponent(name, isDirectory: false).path
            )
            return total + ((attributes?[.size] as? NSNumber)?.int64Value ?? 0)
        }
    }

    private static func loaded(in outcome: HealthOutcome) -> String {
        guard case let .reachable(sample) = outcome else {
            return "看不出来（探不到 /health，或者它没有返回 loaded 字段）"
        }
        return sample.loaded.isEmpty ? "（没有加载任何模型）" : sample.loaded.joined(separator: ", ")
    }

    // MARK: - doctor

    /// 环境自检。与 `packaging/scripts/check_env.sh` 同一套语义：环境不满足时
    /// 以 78 退出，不与"服务崩了"混成一类。
    static func doctorRuntime(arguments: Arguments) -> Int32 {
        switch resolve(arguments) {
        case let .success(layout):
            print("runtime  \(layout.root.path)")
            print("python   \(layout.interpreter.path)")
            print("site     \(layout.sitePackages.path)")
            print("abi      python\(layout.layerABI)")
            return 0
        case let .failure(error):
            return deny("\(error)")
        }
    }

    // MARK: - 公共部分

    /// 组装一次会话要用的目标。
    ///
    /// 起点是 `settings.json`：用户在设置里把端口改成 8123 之后，命令行不该还
    /// 去敲 8000——那会让一条健康的服务在 `status` 里显示成"没就绪"。命令行参数
    /// 仍然优先：脚本里写死的端口是显式意图，比一份磁盘上的文件更硬。
    private static func target(_ arguments: Arguments, paths: LayaPaths = LayaPaths()) -> ServiceTarget {
        let (settings, _) = ServiceSettings.load(from: paths.settingsFile)
        var target = settings.target(
            models: arguments.option("--models")?.split(separator: ",").map {
                $0.trimmingCharacters(in: .whitespaces)
            } ?? []
        )
        if let host = arguments.option("--host") { target.host = host }
        if let port = arguments.number("--port", as: UInt16.self) { target.port = port }
        if arguments.flag("--no-preload") { target.preload = false }
        if let key = arguments.option("--api-key") { target.apiKey = key }
        return target
    }

    /// 找 Runtime。
    ///
    /// 只认命令行参数，不读 `LAYA_RUNTIME_DIR`：这台机器上残留的环境变量不该
    /// 改变"用哪个 Python"这个判断。**找不到就报错，绝不回退到系统 Python**
    /// （#5 的验收）：那正是本次改造要消灭的失败模式。
    private static func resolve(_ arguments: Arguments) -> Result<RuntimeLayout, RuntimeError> {
        if let bundle = arguments.option("--bundle") {
            return RuntimeResolver.resolve(bundleURL: URL(fileURLWithPath: bundle))
        }
        if let runtime = arguments.option("--runtime") {
            return RuntimeResolver.resolve(bundleURL: nil, override: runtime)
        }
        if Bundle.main.bundlePath.hasSuffix(".app") {
            return RuntimeResolver.resolve(bundleURL: Bundle.main.bundleURL)
        }
        // 开发机：build_runtime.sh 的产物就在 ./build/runtime。
        let development = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("build/runtime", isDirectory: true)
        return RuntimeResolver.resolve(bundleURL: development)
    }

    private static func deny(_ message: String) -> Int32 {
        FileHandle.standardError.write(Data("不支持：\(message)\n".utf8))
        return 78
    }

    private static func notReady(_ message: String) -> Int32 {
        FileHandle.standardError.write(Data("不行：\(message)\n".utf8))
        return 3
    }
}
