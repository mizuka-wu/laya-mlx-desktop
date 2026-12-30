import AppKit

/// 菜单栏客户端的入口（issue #9）。
///
/// 两种跑法都要能跑：开发机上 `swift run LayaTray`（没有 .app 包，Runtime 从
/// `./build/runtime` 找），以及装好之后作为 Laya.app 的主程序（Runtime 在
/// `Contents/Resources/Python` 里）。
///
/// 这里刻意不猜系统 Python：解析不到内嵌 Runtime 时，菜单第一行就写原因，
/// 起停按钮也不给点（#5 的验收：解析失败就报错，绝不回退到系统解释器）。
@main
@MainActor
struct LayaTray {
    static func main() {
        let application = NSApplication.shared
        // .accessory：菜单栏图标，不在 Dock 里占一个位置。
        application.setActivationPolicy(.accessory)
        let shell = TrayApplication()
        application.delegate = shell
        application.run()
    }
}
