import AppKit
import SwiftUI
import ServiceCore

/// 设置界面（issue #12）。
///
/// 界面编辑的是一份 `ServiceSettings` 草稿，保存时整份写回 `settings.json`。
/// 正在跑的服务用的还是它启动时那一份，所以改完端口、绑定地址、缓存目录之后
/// 界面会直接说"要重启服务才生效"，而不是让用户以为已经改好了。
@MainActor
final class SettingsModel: ObservableObject {

    @Published var draft: ServiceSettings

    /// 界面上填的凭据。空串 = 不设凭据。`draft.apiKey` 只在保存时写，这样
    /// "填了一半又清空"不会留下一个空字符串当成凭据。
    @Published var credential: String

    /// 界面上填的模型缓存目录。空串 = 用默认位置。
    @Published var cacheDirectory: String

    /// HuggingFace endpoint (mirror). Empty = default.
    @Published var hfEndpoint: String = ""

    /// HuggingFace token. Empty = no token.
    @Published var hfToken: String = ""

    /// ModelScope endpoint (mirror). Empty = default.
    @Published var msEndpoint: String = ""

    @Published private(set) var notice: String?

    private let state: TrayState
    private let paths: LayaPaths

    init(state: TrayState, paths: LayaPaths) {
        self.state = state
        self.paths = paths
        draft = state.settings
        credential = state.settings.apiKey ?? ""
        cacheDirectory = state.settings.modelCache ?? ""
    }

    /// 这份草稿能不能拿去启动。判断在 `ServiceTarget.securityProblem` 里，
    /// 与命令行上 `laya-ctl service start` 走的是同一条规则。
    var problem: String? {
        draft.target().securityProblem
    }

    /// 正在跑的服务绑在哪个端口。没有服务在跑时为 nil。
    ///
    /// 界面显示的是这个值而不是输入框里的数字：#12 的验收要求"修改端口后，
    /// 实际监听端口与 UI 显示一致"，所以这里给的是事实，不是期望。
    var runningPort: UInt16? {
        state.reading.status.port
    }

    /// 打开设置时该先看见的几句话。
    var warnings: [String] {
        var warnings: [String] = []
        if let problem = problem {
            warnings.append(problem)
        }
        if let running = runningPort, running != draft.port {
            warnings.append("服务现在绑在 \(running)，改端口要重启服务才生效")
        }
        if draft.networkScope == .openToLAN, draft.apiKey?.isEmpty != false {
            warnings.append("同一网络里的任何机器都能连进来，所以必须有访问令牌")
        }
        return warnings
    }

    /// 改了这些项之后必须重启服务：它们是在启动那一刻交给子进程的。
    var needsRestart: Bool {
        draft.port != state.settings.port
            || draft.networkScope != state.settings.networkScope
            || draft.apiKey != (credential.isEmpty ? nil : credential)
            || draft.modelCache != (cacheDirectory.isEmpty ? nil : cacheDirectory)
    }

    /// 挑一个模型缓存目录。
    func chooseCache() {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.allowsMultipleSelection = false
        picker.prompt = "用这个目录"
        picker.begin { [weak self] response in
            guard response == .OK, let path = picker.url?.path else { return }
            Task { @MainActor in
                self?.cacheDirectory = path
            }
        }
    }

    /// 写盘。写不进去时说清楚，不静默丢掉用户刚填的东西。
    func save() {
        guard problem == nil else {
            notice = "没有保存：\(problem ?? "")"
            return
        }
        // 必须在改 draft 之前问：改完之后两边永远相等，这个判断就永远是"不用重启"。
        let restartNeeded = needsRestart
        draft.apiKey = credential.isEmpty ? nil : credential
        draft.modelCache = cacheDirectory.isEmpty ? nil : cacheDirectory
        guard draft.write(to: paths.settingsFile) else {
            notice = "没有保存：写不进去 \(paths.settingsFile.path)"
            return
        }
        // 换掉运行时：不然下一次自动重启还是按旧的端口与旧的凭据去探，
        // 用户看到的就是一条他刚改掉、但没人照着的配置。
        state.reload(settings: draft)
        notice = restartNeeded ? "已保存。这些改动要重启服务才生效" : "已保存"
    }
}

/// 设置面板的界面。
@MainActor
struct SettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(model.warnings, id: \.self) { warning in
                Text(warning)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.red)
            }

            section("服务", [
                AnyView(Toggle("登录时启动 Laya", isOn: $model.draft.launchAtLogin)),
                AnyView(Toggle("退出 Laya 后让服务继续运行", isOn: $model.draft.keepRunningOnQuit)),
                AnyView(Toggle("服务掉了自动重启（最多 3 次，递增退避）", isOn: $model.draft.autoRestart)),
            ])

            section("网络", [
                AnyView(Picker("监听范围", selection: $model.draft.networkScope) {
                    Text("只允许本机（127.0.0.1）").tag(ServiceSettings.NetworkScope.localOnly)
                    Text("允许局域网访问（0.0.0.0）").tag(ServiceSettings.NetworkScope.openToLAN)
                }
                .pickerStyle(.radioGroup)
                .horizontalRadioGroupLayout()),
                AnyView(TextField("访问令牌（开放局域网时必填）", text: $model.credential)),
            ])

            section("端口与目录", [
                AnyView(HStack(spacing: 8) {
                    Text("端口")
                    TextField("", value: $model.draft.port, format: .number)
                        .frame(width: 70)
                    // 没有步进按钮：端口不是往上数出来的数字，填错一次就是一次
                    // "端口被占用"，而这一版不允许静默换个端口重试。
                    Text(model.runningPort.map { "服务现在绑在 \($0)" } ?? "服务没在跑")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                }),
                AnyView(HStack(spacing: 8) {
                    TextField("模型缓存目录", text: $model.cacheDirectory)
                    Button("选择…") { model.chooseCache() }
                }),
            ])

            section("模型下载", [
                AnyView(TextField("HuggingFace Endpoint（镜像地址，留空用默认）", text: $model.hfEndpoint)),
                AnyView(SecureField("HuggingFace Token（可选）", text: $model.hfToken)),
                AnyView(TextField("ModelScope Endpoint（镜像地址，留空用默认）", text: $model.msEndpoint)),
            ])

            section("日志", [
                AnyView(Picker("默认只看", selection: $model.draft.logLevel) {
                    Text("全部").tag(LogLevel.info)
                    Text("警告与错误").tag(LogLevel.warning)
                    Text("只看错误").tag(LogLevel.error)
                }
                .pickerStyle(.radioGroup)
                .horizontalRadioGroupLayout()),
            ])

            HStack {
                if let notice = model.notice {
                    Text(notice)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("保存") { model.save() }
                    .keyboardShortcut("s", modifiers: .command)
            }
        }
        .padding(16)
        .frame(width: 460, alignment: .leading)
    }

    /// 一节。标题与内容之间留白，是因为这一屏里全是开关，挤在一起就分不清
    /// 哪一行属于哪一节。
    private func section(_ title: String, _ content: [AnyView]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(.subheadline, design: .monospaced).bold())
                .foregroundStyle(.secondary)
            ForEach(Array(content.enumerated()), id: \.offset) { _, view in
                view
            }
        }
    }
}
