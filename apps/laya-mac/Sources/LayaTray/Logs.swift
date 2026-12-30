import AppKit
import SwiftUI
import ServiceCore

/// 日志面板的数据源（issue #11）。
///
/// 面板读的是磁盘上的日志文件，不是内存里攒出来的副本：过滤切换、每轮刷新、
/// 重新打开窗口，走的都是同一条读取路径，所以"面板内容与磁盘一致"不是一句
/// 承诺，而是结构上就没有第二个来源。
///
/// 导出前一定过 `Diagnostics.contents`：脱敏在那里做。界面这一层拿不到明文
/// 凭据，也不该拿到。
@MainActor
final class LogPanel: ObservableObject {

    /// 面板上的级别过滤。
    enum Filter: Hashable, CaseIterable {
        case all
        case info
        case warning
        case error

        var title: String {
            switch self {
            case .all: return "全部"
            case .info: return "信息"
            case .warning: return "警告"
            case .error: return "错误"
            }
        }

        var level: LogLevel? {
            switch self {
            case .all: return nil
            case .info: return .info
            case .warning: return .warning
            case .error: return .error
            }
        }
    }

    @Published private(set) var lines: [String] = []

    @Published var filter: Filter = .all {
        didSet { if filter != oldValue { refresh() } }
    }

    /// 诊断包里带不带绝对路径。#11 的验收：带环境信息时要先提示，用户可以选择
    /// 关掉之后重新导出，所以这是一个开关而不是写死的行为。
    @Published var includePaths = true

    @Published private(set) var notice: String?

    private let store: LogStore
    private let state: TrayState

    /// 要整段打掉的值。用户自己填的 Bearer 凭据没有形状可循，只有列进来才打得掉。
    private let secrets: [String]

    private var stream: Task<Void, Never>?

    init(state: TrayState, paths: LayaPaths, secrets: [String]) {
        self.state = state
        self.secrets = secrets
        store = LogStore(file: paths.logFile)
    }

    /// 读一遍磁盘。窗口开着的时候每 2s 一次，过滤切换时也来一次。
    func refresh() {
        lines = store.tail(level: filter.level)
    }

    /// 把面板里显示的内容写进剪贴板。复制的是过滤之后的内容：用户按"只看错误"
    /// 打开面板，贴出去的就该是那几行错误。
    func copyVisible() {
        let text = lines.joined(separator: "\n")
        guard !text.isEmpty else {
            notice = "面板里没有内容可复制"
            return
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        notice = "已复制 \(lines.count) 行"
    }

    /// 在访达里打开日志所在目录。
    func revealFolder() {
        NSWorkspace.shared.open(store.file.deletingLastPathComponent())
    }

    /// 问用户导到哪儿，然后打包。
    func chooseDestination() {
        let saver = NSSavePanel()
        saver.title = "导出诊断包"
        saver.nameFieldStringValue = "laya-diagnostics.zip"
        saver.canCreateDirectories = true
        saver.begin { [weak self] response in
            guard response == .OK, let folder = saver.url?.deletingLastPathComponent() else { return }
            Task { @MainActor in
                self?.export(to: folder)
            }
        }
    }

    private func export(to directory: URL) {
        let options = Diagnostics.Options(includePaths: includePaths, secrets: secrets)
        let contents = Diagnostics.contents(of: store, status: state.reading.status, options: options)
        switch Diagnostics.export(contents, to: directory) {
        case let .success(archive):
            notice = "已导出 \(archive.lastPathComponent)：里面有日志、状态与环境信息"
            NSWorkspace.shared.activateFileViewerSelecting([archive])
        case let .failure(failure):
            notice = "导出失败：\(failure.description)"
        }
    }

    /// 窗口开着才读盘。没有窗口在看的时候不占磁盘。
    func beginStreaming() {
        stream?.cancel()
        refresh()
        stream = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                self?.refresh()
            }
        }
    }

    func stopStreaming() {
        stream?.cancel()
        stream = nil
    }
}

/// 日志面板的界面（issue #11）：实时日志、级别过滤、复制、打开目录、导出诊断包。
@MainActor
struct LogPanelView: View {
    @ObservedObject var panel: LogPanel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Picker("显示", selection: $panel.filter) {
                    ForEach(LogPanel.Filter.allCases, id: \.self) { filter in
                        Text(filter.title).tag(filter)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 240)

                Spacer()

                Button("复制当前内容") { panel.copyVisible() }
                Button("打开日志目录") { panel.revealFolder() }
                Button("导出诊断包") { panel.chooseDestination() }
            }

            // 导出内容里带不带绝对路径，是这里唯一一个会走出去的开关，
            // 所以把它摆在面上，而不是藏在某个菜单里。
            Toggle("诊断包带上绝对路径（导出给他人前请关掉）", isOn: $panel.includePaths)
                .font(.system(.caption, design: .monospaced))

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(panel.lines.enumerated()), id: \.offset) { index, line in
                            Text(line)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(LogPanelView.tint(for: line))
                                .id(index)
                        }
                    }
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                }
                .frame(minHeight: 320)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .onAppear { panel.beginStreaming() }
                .onDisappear { panel.stopStreaming() }
                .onChange(of: panel.lines.count) { _, _ in
                    guard panel.filter != .all || !panel.lines.isEmpty else { return }
                    if let last = panel.lines.indices.last {
                        proxy.scrollTo(last, anchor: .bottom)
                    }
                }
            }

            if let notice = panel.notice {
                Text(notice)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(width: 720, alignment: .leading)
    }

    /// 错误与警告用主题里的错误色：深色模式下纯红字看不清，而这一层要防的
    /// 恰恰是"扫一眼以为一切正常"。
    private static func tint(for line: String) -> Color {
        switch LogLevel.infer(from: line) {
        case .error: return Color(nsColor: .systemRed)
        case .warning: return Color(nsColor: .systemYellow)
        case .info: return Color(nsColor: .secondaryLabelColor)
        }
    }
}
