import Foundation

/// 内嵌 Python Runtime 的解析结果。
///
/// 与 `packaging/scripts/runtime_env.sh` 里的 `laya_prepare_runtime` 一一对应：
/// 两边必须解析出同一个解释器与同一个依赖层，否则「验证过的 Runtime」与
/// 「App 实际用的 Runtime」就不是同一套东西（issue #5 的验收）。
public struct RuntimeLayout: Sendable, Equatable {
    /// Runtime 根目录：`.app` 内是 `Contents/Resources/Python`，
    /// 开发机上是 `build/runtime`。两处的内部布局相同。
    public let root: URL
    /// 内嵌 CPython 可执行文件。
    public let interpreter: URL
    /// 依赖层（site-packages）。
    public let sitePackages: URL
    /// 依赖层声明的 Python ABI，例如 `3.13`；从 `lib/python3.13/site-packages` 取出。
    public let layerABI: String

    public init(root: URL, interpreter: URL, sitePackages: URL, layerABI: String) {
        self.root = root
        self.interpreter = interpreter
        self.sitePackages = sitePackages
        self.layerABI = layerABI
    }

    /// 启动服务进程时要设置的环境变量。
    ///
    /// 两条约束：
    /// - 不设 `PYTHONHOME`。python-build-standalone 的解释器按可执行文件自身
    ///   位置解析标准库，多设一个变量只会多一个失败点。
    /// - `PYTHONDONTWRITEBYTECODE=1`。`.app` 一旦签名，往包内写 `__pycache__`
    ///   会破坏签名密封范围。
    public func environment(extra: [String: String] = [:]) -> [String: String] {
        var values: [String: String] = [
            "PYTHONPATH": sitePackages.path,
            "PYTHONDONTWRITEBYTECODE": "1",
            "LAYA_RUNTIME_ROOT": root.path,
        ]
        for (key, value) in extra { values[key] = value }
        return values
    }
}

public enum RuntimeError: Error, CustomStringConvertible, Sendable {
    /// 找不到 Runtime 布局；括号里是尝试过的位置与失败原因。
    case noRuntime(details: [String])
    /// 布局找到了，但缺关键文件。缺依赖层通常就意味着解释器与依赖层不是
    /// 同一个 Python 版本装的（依赖层目录名里带版本号）。
    case missingFile(role: String, path: String)

    public var description: String {
        switch self {
        case .noRuntime(let details):
            return details.isEmpty
                ? "找不到内嵌 Python Runtime"
                : "找不到内嵌 Python Runtime（\(details.joined(separator: "; "))）"
        case .missingFile(let role, let path):
            return "Runtime 缺少\(role)：\(path)"
        }
    }
}

/// 解析内嵌 Runtime 的位置。
///
/// 三条规则（issue #5 的验收）：
/// 1. **不搜索 PATH，也不接受 `python3` 这类系统解释器**。解析失败就报错，
///    绝不回退到系统 Python——那正是本次改造要消灭的失败模式。
/// 2. **不读开发机的 `PYTHONPATH` / `PYTHONHOME`**。子进程环境由
///    `RuntimeLayout.environment` 重新构造，不从继承环境里继承这两个键。
/// 3. **包里有内嵌 Runtime 时，任何 override 都排在它后面**。开发机上残留的
///    `LAYA_RUNTIME_DIR` 不该能把 App 指到包外的 Python 去；override 只在
///    没有内嵌 Runtime 时生效，且必须由调用方显式传进来。
public enum RuntimeResolver {
    /// 在 `.app` 与开发机目录两种布局里找 Runtime。
    ///
    /// - Parameters:
    ///   - bundleURL: 通常传 `Bundle.main.bundleURL`；非 `.app` 时按开发机构构处理。
    ///   - override: 开发机覆盖路径，**优先级低于 bundle**，只在没有内嵌
    ///     Runtime 时生效。调用方自己决定要不要把 `LAYA_RUNTIME_DIR` 传进来。
    ///   - fileManager: 便于测试时替换成临时目录。
    public static func resolve(
        bundleURL: URL? = nil,
        override: String? = nil,
        fileManager: FileManager = .default
    ) -> Result<RuntimeLayout, RuntimeError> {
        var candidates: [URL] = []

        if let bundleURL, bundleURL.path.hasSuffix(".app") {
            // 正式产物：Contents/Resources/Python
            candidates.append(bundleURL.appendingPathComponent("Contents/Resources/Python", isDirectory: true))
            // 兼容把 Runtime 直接放在 Resources 下的临时布局。
            candidates.append(bundleURL.appendingPathComponent("Contents/Resources", isDirectory: true))
        } else if let bundleURL {
            // 开发机构建与自检：把 Runtime 目录本身指过来。
            candidates.append(bundleURL)
        }
        // 覆盖路径排在最后：包里有内嵌 Runtime 时永远先用它。
        if let override, !override.isEmpty {
            candidates.append(URL(fileURLWithPath: (override as NSString).expandingTildeInPath))
        }

        var problems: [String] = []
        for candidate in candidates {
            switch layout(at: candidate, fileManager: fileManager) {
            case .success(let layout):
                return .success(layout)
            case .failure(let error):
                problems.append("\(candidate.path)：\(error)")
            }
        }
        return .failure(.noRuntime(details: problems))
    }

    /// 校验一个候选目录。布局与 `runtime_env.sh` 一致：
    /// `<root>/runtime/bin/pythonX.Y` + `<root>/layers/service/lib/pythonX.Y/site-packages`。
    public static func layout(at root: URL, fileManager: FileManager = .default)
        -> Result<RuntimeLayout, RuntimeError>
    {
        let finder = RuntimeLayoutFinder(fileManager: fileManager)
        return finder.layout(at: root)
    }
}

/// 单个目录的布局探测；把文件访问收在这里，方便替换。
struct RuntimeLayoutFinder {
    let fileManager: FileManager

    /// 只承认 `pythonX.Y` 这种带版本号的解释器；`python`、`python3` 这类
    /// 不带版本的入口可能是软链接或外部安装，不能当成内嵌 Runtime。
    static let interpreterPattern = #"^python([3-9]\.[0-9]+)$"#

    func layout(at root: URL) -> Result<RuntimeLayout, RuntimeError> {
        let binDirectory = root.appendingPathComponent("runtime/bin", isDirectory: true)
        guard let interpreter = firstInterpreter(in: binDirectory) else {
            return .failure(.missingFile(
                role: "内嵌解释器",
                path: binDirectory.appendingPathComponent("python3.13").path
            ))
        }

        let version = interpreter.lastPathComponent.replacingOccurrences(of: "python", with: "")
        let site = root
            .appendingPathComponent("layers/service/lib/python\(version)", isDirectory: true)
            .appendingPathComponent("site-packages", isDirectory: true)
        guard fileManager.fileExists(atPath: site.path) else {
            return .failure(.missingFile(role: "依赖层", path: site.path))
        }

        // 依赖层目录名里的版本号必须与解释器一致：不一致说明依赖层是按别的
        // ABI 装的，import 原生模块时会失败。
        return .success(RuntimeLayout(
            root: root,
            interpreter: interpreter,
            sitePackages: site,
            layerABI: version
        ))
    }

    /// 只承认 `pythonX.Y` 这种带版本号的解释器；`python3` 之类的软链接不算，
    /// 避免把"随便一个能跑的 python"当成内嵌 Runtime。
    private func firstInterpreter(in directory: URL) -> URL? {
        guard let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else {
            return nil
        }
        let pattern = Self.interpreterPattern
        return names.sorted().first { name in
            name.range(of: pattern, options: .regularExpression) != nil
                && fileManager.isExecutableFile(atPath: directory.appendingPathComponent(name).path)
        }.map { directory.appendingPathComponent($0) }
    }
}
