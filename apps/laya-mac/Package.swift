// swift-tools-version:6.0
//
// laya-mac 的 Swift 侧代码。这里刻意不用 Xcode 工程：Command Line Tools
// 就能 swift build / swift run，CI 与本地跑同一条命令。
//
// 测试为什么不是 XCTest / swift-testing：只装 Command Line Tools 的机器上
// 两个都不可用（XCTest.framework 不随 CLT 分发，swift-testing 的宏插件也找不
// 到），`swift test` 直接编译失败。LayaRuntimeChecks 是一个可执行 target，
// 跑法一样（swift run），失败时非 0 退出，因此 CI 与本地仍然同一条命令。
//
// 目标系统只有最新的 macOS 主版本（见 docs/platform-matrix.md），deployment
// target 仍写宽：Swift 二进制是本机编译的，写宽不会让它变大。
import PackageDescription

let package = Package(
    name: "laya-mac",
    platforms: [
        .macOS(.v14)
    ],
    targets: [
        // Runtime 解析：纯 Foundation，不依赖 AppKit，可以单独跑。
        .target(name: "LayaRuntime"),
        // 服务生命周期状态机 + 四层状态协议 + 健康检查 + 会话
        // （issue #6 #7 #8 #15）。仍然不依赖 AppKit：这一层 CLI 与 Tray 共用，
        // 所以它只依赖 LayaRuntime，不反过来。
        .target(name: "ServiceCore", dependencies: ["LayaRuntime"]),
        // 统一控制入口（issue #15）：doctor / service / logs / models。
        .executableTarget(
            name: "laya-ctl",
            dependencies: ["LayaRuntime", "ServiceCore"]
        ),
        // 菜单栏客户端（issue #9）：AppKit 的 NSStatusItem 壳 + SwiftUI 面板。
        // 与 ServiceCore 一样不引 Xcode 工程，`swift build` 就能出二进制。
        .executableTarget(
            name: "LayaTray",
            dependencies: ["LayaRuntime", "ServiceCore"]
        ),
        // LayaRuntime 的自检；`swift run LayaRuntimeChecks` 失败时非 0 退出。
        .executableTarget(
            name: "LayaRuntimeChecks",
            dependencies: ["LayaRuntime"]
        ),
        // ServiceCore 的自检；`swift run ServiceCoreChecks` 失败时非 0 退出。
        .executableTarget(
            name: "ServiceCoreChecks",
            dependencies: ["ServiceCore"]
        ),
    ]
)
