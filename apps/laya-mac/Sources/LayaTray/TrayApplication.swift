import AppKit
import SwiftUI
import LayaRuntime
import ServiceCore

/// 菜单栏的壳：一个 NSStatusItem、一份每轮重算的菜单、一个 Dashboard 窗口。
///
/// 菜单在每次展开前重建（`menuNeedsUpdate`）：状态行、地址、模型、按钮的可用性
/// 全部现读 `TrayState`。菜单上写的就是刚探到的事实，不是上一次缓存的文案。
///
/// 退出 Tray **不顺手停掉服务**：服务是独立子进程，用户关的是管理器，
/// 不是推理运行时（#6 的约束）。
@MainActor
final class TrayApplication: NSObject, NSApplicationDelegate, NSMenuDelegate {

    private var item: NSStatusItem?
    private var menu: NSMenu?
    private var window: NSWindow?
    private var logsWindow: NSWindow?
    private var logPanel: LogPanel?
    private var state: TrayState?
    private var target = ServiceTarget()

    // MARK: - 启动

    func applicationDidFinishLaunching(_ note: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        item.menu = menu
        self.item = item
        self.menu = menu

        let layout = Self.resolveRuntime()
        let state = TrayState(layout: layout.value, target: target, paths: LayaPaths())
        self.state = state

        if layout.value == nil {
            // 环境不满足也要说清楚，而不是让菜单显示"启动服务"然后失败。
            item.button?.title = "Laya 不支持"
            state.lastError = layout.reason
        } else {
            item.button?.title = "Laya"
        }

        Task {
            await state.adopt()
            await state.refresh()
            state.beginPumping()
        }
    }

    /// 内嵌 Runtime 的位置。
    ///
    /// 先看 bundle（装好的 .app），再退回开发机布局（`./build/runtime`，
    /// `build_runtime.sh` 的产物）。**找不到就报错，不回退到系统 Python**：
    /// 那正是本次改造要消灭的失败模式（#5 的验收）。
    private static func resolveRuntime() -> (value: RuntimeLayout?, reason: String) {
        // 开发机上 `swift run LayaTray` 没有 .app 包，Runtime 在仓库的
        // build/runtime 下（build_runtime.sh 的产物），所以把它当 override 传进去。
        let development = FileManager.default.currentDirectoryPath + "/build/runtime"
        switch RuntimeResolver.resolve(bundleURL: Bundle.main.bundleURL, override: development) {
        case let .success(layout):
            return (layout, "")
        case let .failure(error):
            return (nil, "找不到内嵌 Python Runtime：\(error.description)")
        }
    }

    // MARK: - 菜单

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let state else { return }
        menu.removeAllItems()
        let reading = state.reading

        for line in [
            reading.status.summary,
            "地址  " + reading.address(host: target.host),
            "模型  " + modelText(reading.status),
        ] {
            menu.addItem(disabled(line))
        }
        if let memory = reading.memory {
            menu.addItem(disabled("内存  " + memory))
        }
        menu.addItem(.separator())

        if state.lastError == nil {
            for action in TrayAction.allCases {
                let item = NSMenuItem(title: action.rawValue, action: #selector(act(_:)), keyEquivalent: "")
                item.target = self
                // 只在一轮起停还没结束时置灰。一个还在起来的服务要能立刻停掉：
                // 卡住的启动比崩掉的服务更需要这个按钮。
                item.isEnabled = !state.isBusy
                menu.addItem(item)
            }
            menu.addItem(.separator())
        } else if let reason = state.lastError {
            menu.addItem(disabled(reason))
            menu.addItem(.separator())
        }

        let dashboard = NSMenuItem(title: "打开 Dashboard", action: #selector(showDashboard), keyEquivalent: "d")
        dashboard.target = self
        menu.addItem(dashboard)

        // 日志面板与"在访达里打开目录"是两个动作：前者看，后者翻文件。
        let panel = NSMenuItem(title: "日志面板", action: #selector(showLogs), keyEquivalent: "l")
        panel.target = self
        menu.addItem(panel)

        let folder = NSMenuItem(title: "打开日志目录", action: #selector(openLogFolder), keyEquivalent: "")
        folder.target = self
        menu.addItem(folder)

        menu.addItem(.separator())
        let quit = NSMenuItem(title: "退出 Laya", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        item?.button?.title = "Laya · " + reading.status.summary
    }

    private func disabled(_ text: String) -> NSMenuItem {
        let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    /// 模型那一层给用户看的文案。四层状态各自判断，这里只负责说人话。
    private func modelText(_ status: ServiceStatus) -> String {
        switch status.model {
        case .notConfigured: return "未配置"
        case .unknown: return "看不出来"
        case .loaded: return "已就绪"
        case .notLoaded: return "未加载"
        case .unloaded: return "已卸载"
        }
    }

    // MARK: - 动作

    @objc private func act(_ sender: NSMenuItem) {
        guard let state, let action = TrayAction(rawValue: sender.title) else { return }
        Task { await state.perform(action) }
    }

    @objc private func showDashboard() {
        guard let state else { return }
        if window == nil {
            let host = NSHostingController(rootView: DashboardView(state: state, host: target.host))
            let window = NSWindow(contentViewController: host)
            window.title = "Laya Dashboard"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.center()
            window.setFrameAutosaveName("LayaDashboard")
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    @objc private func showLogs() {
        guard let state else { return }
        if logsWindow == nil {
            let panel = LogPanel(state: state, paths: LayaPaths(), secrets: secrets())
            logPanel = panel
            let shell = NSHostingController(rootView: LogPanelView(panel: panel))
            let window = NSWindow(contentViewController: shell)
            window.title = "Laya 日志"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.isReleasedWhenClosed = false
            window.setContentSize(NSSize(width: 720, height: 420))
            window.center()
            window.setFrameAutosaveName("LayaLogs")
            logsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        logsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func openLogFolder() {
        NSWorkspace.shared.open(LayaPaths().logFile.deletingLastPathComponent())
    }

    /// 诊断包里要整段打掉的值：Bearer 凭据与 Hugging Face 的读取令牌（SEC-03）。
    /// 前者是用户在设置里自己填的，后者可能从父进程环境里带进来，两个都没有
    /// 可以匹配的形状，只能把值本身交给脱敏器。
    private func secrets() -> [String] {
        [target.apiKey, ProcessInfo.processInfo.environment["HF_TOKEN"]].compactMap { $0 }
    }

    @objc private func quit() {
        // 只关管理器：服务是独立子进程，用户关掉 Tray 不该把推理运行时一起带走。
        state?.stopPumping()
        NSApp.terminate(nil)
    }
}
