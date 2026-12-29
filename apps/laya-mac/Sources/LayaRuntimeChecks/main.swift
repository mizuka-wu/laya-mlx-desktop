import Foundation
import LayaRuntime

// LayaRuntime 自检：在临时目录里搭出几种 Runtime 布局，检查解析结果。
//
//   swift run LayaRuntimeChecks
//
// 退出码：0 全部通过 / 1 有失败项。这些检查覆盖 issue #5 的验收条件：
// 解析器不许依赖开发机的 Python，也不许在解析失败时回退到系统 Python。

final class CheckRunner {
    private let files = FileManager.default
    private var failures: [String] = []
    private let scratch: URL

    init() {
        scratch = files.temporaryDirectory
            .appendingPathComponent("laya-checks-\(UUID().uuidString)", isDirectory: true)
        try? files.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    func run() -> Int32 {
        check("完整布局能解析出解释器、依赖层与 ABI") {
            guard case let .success(layout) = self.resolve(
                self.fixture("full", interpreter: "python3.13", layer: "3.13")
            ) else { return false }
            return layout.interpreter.lastPathComponent == "python3.13"
                && layout.sitePackages.path.hasSuffix("layers/service/lib/python3.13/site-packages")
                && layout.layerABI == "3.13"
        }

        check("子进程环境由我们重建：带 PYTHONPATH，不带 PYTHONHOME") {
            guard case let .success(layout) = self.resolve(
                self.fixture("env", interpreter: "python3.13", layer: "3.13")
            ) else { return false }
            let environment = layout.environment(extra: ["LAYA_HOST": "127.0.0.1"])
            return environment["PYTHONPATH"] == layout.sitePackages.path
                && environment["PYTHONDONTWRITEBYTECODE"] == "1"
                && environment["LAYA_HOST"] == "127.0.0.1"
                && environment["PYTHONHOME"] == nil
        }

        // 没有内嵌 Runtime 的 .app 必须失败，而且不能去 PATH 里抓一个系统
        // Python——那正是本次改造要消灭的失败模式（INS-02）。
        check("没有内嵌 Runtime 的 .app 解析失败，且不回退到系统 Python") {
            let bundle = self.scratch.appendingPathComponent("Empty.app", isDirectory: true)
            try? self.files.createDirectory(
                at: bundle.appendingPathComponent("Contents/MacOS", isDirectory: true),
                withIntermediateDirectories: true
            )
            // 包外放一个能执行的 python3：解析器如果去找它，错误信息里会出现这个目录名。
            let outside = self.scratch.appendingPathComponent("fake-bin", isDirectory: true)
            try? self.files.createDirectory(at: outside, withIntermediateDirectories: true)
            let systemPython = outside.appendingPathComponent("python3")
            try? Data("#!/bin/sh\n".utf8).write(to: systemPython)
            try? self.files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: systemPython.path)

            guard case let .failure(error) = RuntimeResolver.resolve(bundleURL: bundle, override: nil) else {
                return false
            }
            return !error.description.contains("fake-bin") && !error.description.contains("/usr/bin")
        }

        check("解释器 3.13 而依赖层是 3.12 时失败，不拼出指向空目录的布局") {
            guard case let .failure(error) = self.resolve(
                self.fixture("abi", interpreter: "python3.13", layer: "3.12")
            ) else { return false }
            return error.description.contains("依赖层")
        }

        check("不带版本号的 python3 不算内嵌 Runtime") {
            if case .success = self.resolve(
                self.fixture("unversioned", interpreter: "python3", layer: "3.13")
            ) { return false }
            return true
        }

        check("没有 bundle 布局时，显式 override 指向的 Runtime 生效") {
            let root = self.fixture("override", interpreter: "python3.13", layer: "3.13")
            guard case let .success(layout) = RuntimeResolver.resolve(bundleURL: nil, override: root.path) else {
                return false
            }
            return layout.root.path == root.path
        }

        // 开发机上残留的 LAYA_RUNTIME_DIR 不该能把 App 指到包外的 Python。
        check("bundle 里有内嵌 Runtime 时，override 不会把它换掉") {
            let bundle = self.fixture("bundle", interpreter: "python3.13", layer: "3.13")
            let outside = self.fixture("outside", interpreter: "python3.12", layer: "3.12")
            guard case let .success(layout) = RuntimeResolver.resolve(bundleURL: bundle, override: outside.path) else {
                return false
            }
            return layout.root.path == bundle.path && layout.layerABI == "3.13"
        }

        try? files.removeItem(at: scratch)
        return failures.isEmpty ? 0 : 1
    }

    private func check(_ name: String, _ body: () -> Bool) {
        if body() {
            print("  ok   \(name)")
        } else {
            print("  FAIL \(name)")
            failures.append(name)
        }
    }

    /// 搭一套 Runtime 布局：`runtime/bin/pythonX.Y` + `layers/service/lib/pythonX.Y/site-packages`。
    /// `layer` 传 nil 表示没有依赖层。
    private func fixture(_ name: String, interpreter: String, layer: String?) -> URL {
        let root = scratch.appendingPathComponent(name, isDirectory: true)
        let bin = root.appendingPathComponent("runtime/bin", isDirectory: true)
        try? files.createDirectory(at: bin, withIntermediateDirectories: true)
        let executable = bin.appendingPathComponent(interpreter)
        try? Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
        try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        if let layer {
            try? files.createDirectory(
                at: root.appendingPathComponent("layers/service/lib/python\(layer)/site-packages", isDirectory: true),
                withIntermediateDirectories: true
            )
        }
        return root
    }

    private func resolve(_ root: URL) -> Result<RuntimeLayout, RuntimeError> {
        RuntimeResolver.resolve(bundleURL: root, override: nil)
    }
}

exit(CheckRunner().run())
