import Foundation

/// 模型缓存（issue #13）。
///
/// 缓存布局沿用 `huggingface_hub` 自己的写法，不发明第二套：
///
/// ```text
/// <HF_HOME>/hub/models--<org>--<name>/
///   refs/main                        一行 revision 号
///   snapshots/<revision>/            逻辑文件名 -> blobs 里的真数据（符号链接）
///   blobs/<etag>                     真数据
///   blobs/<etag>.incomplete          没下完的部分文件
/// ```
///
/// 为什么要认得 `.incomplete`：可恢复下载靠的就是它——`resume_download` 是往同一个
/// 文件里续写，不是从头再来。把它当垃圾删掉，等于每次重试都从 0% 重来，
/// 而 #13 的验收要的正是"中断后能接着下，最终能通过校验"。
public struct ModelCache: Sendable {

    /// 缓存里的一个模型。
    public struct Entry: Equatable, Sendable {
        /// `org/name` 形式（缓存目录名里的 `--` 还原成 `/`）。
        public var id: String
        /// 缓存里的那个目录。
        public var directory: URL
        /// 目录里现在有多少字节。
        public var bytes: Int
        /// 其中有多少在 `.incomplete` 里，也就是还没下完。
        public var incompleteBytes: Int

        public init(id: String, directory: URL, bytes: Int, incompleteBytes: Int) {
            self.id = id
            self.directory = directory
            self.bytes = bytes
            self.incompleteBytes = incompleteBytes
        }
    }

    /// 一个模型现在能不能加载。
    public enum Readiness: Equatable, Sendable {
        /// 缓存里没有这个模型，或者只有快照没有权重。
        case absent
        /// 有没下完的部分文件。还能接着下，不等于坏了。
        case partial(bytes: Int)
        /// 权重文件在，但比清单里声明的总和小：这是一次**下坏了**的下载。
        case truncated(expected: Int, actual: Int)
        /// 完整，可以加载。
        case ready
    }

    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    // MARK: - 列

    /// 缓存里有什么。
    public func entries(fileManager: FileManager = .default) -> [Entry] {
        guard let names = try? fileManager.contentsOfDirectory(atPath: root.path) else { return [] }
        return names.filter { $0.hasPrefix("models--") }.sorted().compactMap { name in
            let directory = root.appendingPathComponent(name, isDirectory: true)
            let bytes = Self.cachedBytes(in: directory, fileManager: fileManager)
            return Entry(
                id: Self.identifier(in: name),
                directory: directory,
                bytes: bytes,
                incompleteBytes: Self.incompleteBytes(in: directory, fileManager: fileManager)
            )
        }
    }

    /// 缓存里有没有这个模型。
    public func contains(_ id: String, fileManager: FileManager = .default) -> Bool {
        fileManager.fileExists(atPath: directory(for: id).path)
    }

    /// 一个模型在缓存里的目录。`org/name` 与 `models--org--name` 是同一个东西的
    /// 两种写法，这里负责后一种。
    public func directory(for id: String) -> URL {
        root.appendingPathComponent(
            "models--\(id.replacingOccurrences(of: "/", with: "--"))", isDirectory: true)
    }

    /// 一个模型现在能不能加载。
    public func readiness(of id: String, fileManager: FileManager = .default) -> Readiness {
        let directory = directory(for: id)
        guard let snapshot = Self.newestSnapshot(in: directory, fileManager: fileManager) else {
            return .absent
        }
        let incomplete = Self.incompleteBytes(in: directory, fileManager: fileManager)
        if incomplete > 0 { return .partial(bytes: incomplete) }
        guard let expected = Self.declaredSize(in: snapshot, fileManager: fileManager) else {
            // 没有清单就没有"应该多大"这个事实可查，只能确认快照目录不是空的。
            return .ready
        }
        let actual = Self.weightBytes(in: snapshot, fileManager: fileManager)
        guard actual < expected else { return .ready }
        return .truncated(expected: expected, actual: actual)
    }

    /// 下载进度，0...1。看不出来时为 nil。
    ///
    /// 下载进度，0...1。看不出来时为 nil。
    ///
    /// 只有分片模型才有 `model.safetensors.index.json`，里面写着 `total_size`；
    /// 没有这份清单就没有"总共多大"这个事实，于是只能报"在下"而报不出百分比。
    /// 分子数的是 `blobs/` 里的一切，包括还没被链接进快照的 `.incomplete`——那些
    /// 字节已经下下来了，不算进去就会把一条 75% 的进度条画成 50%。
    public func progress(of id: String, fileManager: FileManager = .default) -> Double? {
        let directory = directory(for: id)
        guard let snapshot = Self.newestSnapshot(in: directory, fileManager: fileManager),
            let expected = Self.declaredSize(in: snapshot, fileManager: fileManager), expected > 0
        else { return nil }
        let done = Self.cachedBytes(in: directory, fileManager: fileManager)
        return min(1, Double(done) / Double(expected))
    }

    /// 删掉一个模型的缓存，包括 `.incomplete`。
    ///
    /// 一次下坏了的下载要能清掉重来（MOD-02）：留着半截文件而又不认它，
    /// 用户看到的就是"这个模型永远加载不上"，而真正的原因在缓存目录里。
    public func remove(_ id: String, fileManager: FileManager = .default) -> Bool {
        let directory = directory(for: id)
        guard fileManager.fileExists(atPath: directory.path) else { return false }
        return (try? fileManager.removeItem(at: directory)) != nil
    }

    // MARK: - 上报

    /// 把缓存里的实际情况换成状态协议里的第四层（#7 #13：`model_download_status`）。
    ///
    /// `.incomplete` 的修改时间用来分"正在下"与"下坏了"：五分钟之内动过手的文件
    /// 说明有下载在跑；更老的那些不会再自己动，放着不管也不会自己续写。
    ///
    /// - Parameters:
    ///   - ids: 配置里要求就绪的模型。
    ///   - now: 现在。时间从外面进来，好让这一条能脱离真时钟单独审。
    ///   - fresh: 多新的 `.incomplete` 还算"正在下"。
    public func state(
        for ids: [String],
        now: TimeInterval = Date().timeIntervalSince1970,
        fresh: TimeInterval = 300,
        fileManager: FileManager = .default
    ) -> ServiceStatus.DownloadState {
        guard !ids.isEmpty else { return .none }
        var sawDownloading = false
        var sawBroken = false
        var sawMissing = false
        for id in ids {
            switch readiness(of: id, fileManager: fileManager) {
            case .absent:
                sawMissing = true
            case .partial:
                if Self.age(ofIncompleteIn: directory(for: id), now: now, fileManager: fileManager) <= fresh {
                    sawDownloading = true
                } else {
                    sawBroken = true
                }
            case .truncated:
                sawBroken = true
            case .ready:
                continue
            }
        }
        // 顺序有意：一个还在下的模型不该被报成"坏了"，那会让自动重启去
        // 杀一个正在下 12 GB 权重的进程。
        if sawDownloading { return .downloading }
        if sawBroken { return .failed }
        if sawMissing { return .queued }
        return .ready
    }

    // MARK: - 内部

    /// 缓存目录名 → 模型名。`models--org--name` 是 `org/name` 的转义写法。
    static func identifier(in directory: String) -> String {
        let trimmed = directory.replacingOccurrences(of: "models--", with: "")
        guard let slash = trimmed.range(of: "--") else { return trimmed }
        return "\(trimmed[trimmed.startIndex..<slash.lowerBound])/\(trimmed[slash.upperBound...])"
    }

    static func age(
        ofIncompleteIn directory: URL,
        now: TimeInterval,
        fileManager: FileManager
    ) -> TimeInterval {
        var newest: TimeInterval?
        for url in incompleteFiles(in: directory, fileManager: fileManager) {
            guard let modified = (try? fileManager.attributesOfItem(atPath: url.path)[.modificationDate])
                .flatMap({ $0 as? Date })?.timeIntervalSince1970 else { continue }
            if newest == nil || modified > newest! { newest = modified }
        }
        guard let newest else { return .infinity }
        return max(0, now - newest)
    }

    static func incompleteFiles(in directory: URL, fileManager: FileManager) -> [URL] {
        let blobs = directory.appendingPathComponent("blobs", isDirectory: true)
        guard let names = try? fileManager.contentsOfDirectory(atPath: blobs.path) else { return [] }
        return names.filter { $0.hasSuffix(".incomplete") }.map { blobs.appendingPathComponent($0) }
    }

    static func incompleteBytes(in directory: URL, fileManager: FileManager) -> Int {
        incompleteFiles(in: directory, fileManager: fileManager).reduce(0) { total, url in
            let size = (try? fileManager.attributesOfItem(atPath: url.path)[.size]) as? Int
            return total + (size ?? 0)
        }
    }

    /// 快照目录。没有 refs 时取最近动过手的那个。
    static func newestSnapshot(in directory: URL, fileManager: FileManager) -> URL? {
        let snapshots = directory.appendingPathComponent("snapshots", isDirectory: true)
        guard let names = try? fileManager.contentsOfDirectory(atPath: snapshots.path) else { return nil }
        let candidates = names.filter { name in
            var isDirectory: ObjCBool = false
            let candidate = snapshots.appendingPathComponent(name, isDirectory: true)
            return fileManager.fileExists(atPath: candidate.path, isDirectory: &isDirectory)
                && isDirectory.boolValue
        }
        let newest = candidates.max { first, second in
            date(snapshots.appendingPathComponent(first, isDirectory: true), fileManager: fileManager)
                > date(snapshots.appendingPathComponent(second, isDirectory: true), fileManager: fileManager)
        }
        return newest.map { snapshots.appendingPathComponent($0, isDirectory: true) }
    }

    static func date(_ url: URL, fileManager: FileManager) -> Date {
        ((try? fileManager.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date) ?? .distantPast
    }

    /// 清单里声明的权重总大小。只有分片模型才有这个文件，所以单文件模型
    /// 在这里是 nil：没有"应该多大"这个事实，就不做判断。
    static func declaredSize(in snapshot: URL, fileManager: FileManager) -> Int? {
        let manifest = snapshot.appendingPathComponent("model.safetensors.index.json")
        guard let text = try? String(contentsOf: manifest, encoding: .utf8),
            let data = text.data(using: .utf8),
            let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            let metadata = root["metadata"] as? [String: Any]
        else { return nil }
        return metadata["total_size"] as? Int
    }

    /// 快照里的权重文件一共有多少字节。符号链接要跟着走：缓存里放的是别名。
    static func weightBytes(in snapshot: URL, fileManager: FileManager) -> Int {
        guard let enumerator = fileManager.enumerator(at: snapshot, includingPropertiesForKeys: nil) else {
            return 0
        }
        var total = 0
        for case let url as URL in enumerator {
            let name = url.lastPathComponent
            guard name.hasSuffix(".safetensors") || name.hasSuffix(".gguf") else { continue }
            let target = url.resolvingSymlinksInPath()
            let size = (try? fileManager.attributesOfItem(atPath: target.path)[.size]) as? Int
            total += size ?? 0
        }
        return total
    }

    /// 这一份缓存占了多少字节。
    ///
    /// 只数 `blobs/`：`snapshots/` 下面全是符号链接，两边都数会把同一个权重算两遍，
    /// 于是 12 GB 的模型在界面上显示成 24 GB。进度条也用这一个数：分子分母必须
    /// 用同一把尺，否则一条 75% 的进度条说的是假话。
    static func cachedBytes(in directory: URL, fileManager: FileManager) -> Int {
        let blobs = directory.appendingPathComponent("blobs", isDirectory: true)
        guard let names = try? fileManager.contentsOfDirectory(atPath: blobs.path) else { return 0 }
        return names.reduce(0) { total, name in
            let path = blobs.appendingPathComponent(name).path
            guard let size = (try? fileManager.attributesOfItem(atPath: path)[.size]) as? Int else { return total }
            return total + size
        }
    }
}
