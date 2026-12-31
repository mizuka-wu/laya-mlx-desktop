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
    private var modelsWindow: NSWindow?
    private var modelsModel: ModelsModel?
    private var state: TrayState?
    private var settingsWindow: NSWindow?
    private var settingsModel: SettingsModel?
    private var paths = LayaPaths()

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
        // 先读设置再定布局：缓存目录这一项可以被设置改掉，反过来定就永远慢一轮。
        let defaults = LayaPaths()
        let (settings, settingsProblem) = ServiceSettings.load(from: defaults.settingsFile)
        let paths = LayaPaths(settings: settings)
        self.paths = paths
        let state = TrayState(layout: layout.value, settings: settings, paths: paths)
        self.state = state

        // 模型下载走服务里的 Admin API：Tray 自己不下载，只发命令、看进度。
        // 服务没在跑时 API 探不到，下载入口照开，点了由界面报"服务没在跑"。
        let target = settings.target()
        let host = HealthProbe.probeHost(bindHost: target.host)
        if let url = URL(string: "http://\(host):\(target.port)") {
            state.downloadService = ModelDownloadService(baseURL: url)
        }

        // 这一屏要防的是"菜单显示启动服务，点下去必然失败"：跑不了的原因
        // 要么在机器上（没有内嵌 Runtime），要么在设置里（开放局域网但没凭据）。
        let blocker = [
            layout.value == nil ? layout.reason : nil,
            settingsProblem,
            settings.target().securityProblem,
        ].compactMap { $0 }.first
        if let blocker {
            item.button?.title = "Laya 不支持"
            state.lastError = blocker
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
            "地址  " + reading.address(host: state.settings.networkScope.bindHost),
            "模型  " + modelText(reading.status),
        ] {
            menu.addItem(disabled(line))
        }
        if state.downloadCount > 0 {
            menu.addItem(disabled("下载  \(state.downloadCount) 个进行中"))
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

        let settings = NSMenuItem(title: "设置…", action: #selector(showSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)

        let models = NSMenuItem(title: "模型…", action: #selector(showModels), keyEquivalent: "m")
        models.target = self
        menu.addItem(models)

        // 不占快捷键：Dashboard 已经占了 ⌘D，而下载入口点开的是同一个窗口，
        // 给它一个新键位反而让"两个入口同一件事"看起来像两条路。
        let download = NSMenuItem(title: "下载模型…", action: #selector(showModels), keyEquivalent: "")
        download.target = self
        menu.addItem(download)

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
            let host = NSHostingController(
                rootView: DashboardView(state: state, host: state.settings.networkScope.bindHost))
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

    @objc private func showSettings() {
        guard let state else { return }
        if settingsWindow == nil {
            let model = SettingsModel(state: state, paths: paths)
            settingsModel = model
            let shell = NSHostingController(rootView: SettingsView(model: model))
            let window = NSWindow(contentViewController: shell)
            window.title = "Laya 设置"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func showModels() {
        guard let state else { return }
        if modelsWindow == nil {
            let model = ModelsModel(state: state, downloadService: state.downloadService)
            modelsModel = model
            let shell = NSHostingController(rootView: ModelsView(model: model))
            let window = NSWindow(contentViewController: shell)
            window.title = "Laya 模型"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.isReleasedWhenClosed = false
            window.setContentSize(NSSize(width: 560, height: 420))
            window.center()
            modelsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        modelsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func showLogs() {
        guard let state else { return }
        if logsWindow == nil {
            let panel = LogPanel(state: state, paths: paths, secrets: secrets())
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
        NSWorkspace.shared.open(paths.logFile.deletingLastPathComponent())
    }

    /// 诊断包里要整段打掉的值：Bearer 凭据与 Hugging Face 的读取令牌（SEC-03）。
    /// 前者是用户在设置里自己填的，后者可能从父进程环境里带进来，两个都没有
    /// 可以匹配的形状，只能把值本身交给脱敏器。
    private func secrets() -> [String] {
        [state?.settings.apiKey, ProcessInfo.processInfo.environment["HF_TOKEN"]].compactMap { $0 }
    }

    @objc private func quit() {
        guard let state else {
            NSApp.terminate(nil)
            return
        }
        // #12 的验收：默认退出 Tray 之后服务继续跑，但退出前要把这件事说清楚。
        // 用户可能只是想把管理器关掉，也可能以为退出就等于把模型卸掉了。
        let keep = state.settings.keepRunningOnQuit
        let alert = NSAlert()
        alert.messageText = "退出 Laya？"
        alert.informativeText = keep
            ? "服务会继续运行。想连服务一起关掉，先在设置里关掉\"退出 Laya 后让服务继续运行\"。"
            : "服务会一起退出：推理运行时会跟着关掉。"
        alert.addButton(withTitle: "退出")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        Task { @MainActor in
            if !keep {
                // 等它停完再退。一起退等于留下一个没人管的子进程：Tray 是它唯一的
                // 观察者，观察者在，它才算"被管着的服务"。
                await state.perform(.stop)
            }
            state.stopPumping()
            NSApp.terminate(nil)
        }
    }
}
