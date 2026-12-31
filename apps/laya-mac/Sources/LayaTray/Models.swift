import AppKit
import SwiftUI
import ServiceCore

/// 模型面板的数据源（issue #10）。
///
/// 与日志面板同一条原则：这一屏只读，不自己维护状态。"正在下载"、"下坏了"、
/// "已经加载进内存"这三件事每轮都从磁盘与 `/health` 现取——下载进度是算出来的，
/// 不是攒出来的。
///
/// 三件事要分开，混在一起就看不出问题：
///
/// - 缓存里**有没有**（`ModelCache.readiness`）；
/// - 服务里**加载了没有**（`ServiceStatus.loaded`）；
/// - 设置里**要不要预载**（`ServiceSettings.defaultModel`）。
@MainActor
final class ModelsModel: ObservableObject {

    /// 面板上的一行。
    struct Row: Identifiable, Equatable {
        var id: String { entry.id }
        var entry: ModelCache.Entry
        /// 缓存里的东西完不完整。
        var readiness: ModelCache.Readiness
        /// 下载进度。单文件模型没有清单，这时是 nil：没有"总共多大"这个事实。
        var progress: Double?
        /// 设置里要求预载的就是它。
        var isDefault: Bool
        /// 服务里现在加载着它。
        var isLoaded: Bool
    }

    @Published private(set) var rows: [Row] = []

    /// Active download tasks.
    @Published private(set) var downloadTasks: [ModelDownloadService.DownloadTask] = []

    /// 下载输入框的内容与选中的源。放这里而不是视图的 `@State`：
    /// 本项目的构建机只装 Command Line Tools，SwiftUI 宏插件（`SwiftUIMacros`）
    /// 不在，`@State` 编译不过。状态统一进 `ObservableObject`，视图只 `@ObservedObject`。
    @Published var downloadRepoId = ""
    @Published var downloadSource: ModelDownloadService.Source = .huggingface

    @Published private(set) var notice: String?

    private let state: TrayState
    private let downloadService: ModelDownloadService?

    private var stream: Task<Void, Never>?

    init(state: TrayState, downloadService: ModelDownloadService? = nil) {
        self.state = state
        self.downloadService = downloadService
    }

    /// 缓存目录。给"打开缓存目录"与标题栏用。
    var cacheDirectory: String {
        state.paths.hubCache.path
    }

    /// 服务里现在加载着哪几个。服务没在跑时是 nil，不是空表——"没在跑"与
    /// "一个都没加载"是两件事，混起来用户就分不清该重启还是该去下载。
    var loaded: [String]? {
        state.reading.status.pid == nil ? nil : state.reading.status.loaded
    }

    /// 读一遍缓存与服务。
    func refresh() {
        let cache = ModelCache(root: state.paths.hubCache)
        let loaded = state.reading.status.loaded
        rows = cache.entries().map { entry in
            Row(
                entry: entry,
                readiness: cache.readiness(of: entry.id),
                progress: cache.progress(of: entry.id),
                isDefault: state.settings.defaultModel == entry.id,
                isLoaded: loaded.contains(entry.id)
            )
        }
    }

    /// 删掉一个模型的缓存（MOD-02：一次下坏了的下载要能清掉重来）。
    func delete(_ row: Row) {
        let cache = ModelCache(root: state.paths.hubCache)
        guard cache.remove(row.id) else {
            notice = "删不掉 \(row.id)：可能正被别的程序用着"
            return
        }
        notice = "已删掉 \(row.id) 的缓存（\(Self.bytes(row.entry.bytes))）"
        refresh()
    }

    /// 把某个模型设成默认，或者取消默认。
    ///
    /// 改的是 `LAYA_MODELS`：下一轮启动会预载它，而"要不要等它就绪"、"下载状态
    /// 按哪一个判断"也都跟着它走。正在跑的服务不受影响——这里只换下一轮的配置。
    func setDefault(_ row: Row) {
        var settings = state.settings
        let clearing = settings.defaultModel == row.id
        settings.defaultModel = clearing ? nil : row.id
        state.reload(settings: settings)
        notice = clearing ? "已取消默认模型" : "已把 \(row.id) 设为默认，下一轮启动会预载它"
        refresh()
    }

    func openCache() {
        NSWorkspace.shared.open(state.paths.hubCache)
    }

    /// 面板开着的时候每 2s 重读一次。
    func beginStreaming() {
        stream?.cancel()
        refresh()
        Task { await refreshDownloads() }
        stream = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                self?.refresh()
                await self?.refreshDownloads()
            }
        }
    }

    func stopStreaming() {
        stream?.cancel()
        stream = nil
    }

    // MARK: - Downloads

    /// Start a model download.
    func startDownload(repoId: String, source: ModelDownloadService.Source) async {
        guard let service = downloadService else {
            notice = "下载服务不可用"
            return
        }

        do {
            _ = try await service.startDownload(repoId: repoId, source: source)
            notice = "已开始下载 \(repoId)"
            await refreshDownloads()
        } catch {
            notice = "下载失败：\(error.localizedDescription)"
        }
    }

    /// Cancel a download.
    func cancelDownload(taskId: String) async {
        guard let service = downloadService else { return }

        do {
            try await service.cancel(taskId: taskId)
            notice = "已取消下载"
            await refreshDownloads()
        } catch {
            notice = "取消失败：\(error.localizedDescription)"
        }
    }

    /// Refresh download task list.
    func refreshDownloads() async {
        guard let service = downloadService else { return }

        do {
            downloadTasks = try await service.listTasks()
        } catch {
            // Silent: polling is best-effort
        }
    }

    // MARK: - 文案

    /// 一行状态。"未下完"与"下坏了"要分开写：前者再等等就好，后者要人动手。
    static func state(_ row: Row) -> String {
        switch row.readiness {
        case .absent: return "空"
        case .partial: return "未下完"
        case .truncated: return "下坏了"
        case .ready: return "完整"
        }
    }

    static func bytes(_ count: Int) -> String {
        let counter = ByteCountFormatter()
        counter.countStyle = .file
        return counter.string(fromByteCount: Int64(count))
    }
}

/// 模型面板的界面（issue #10）。
@MainActor
struct ModelsView: View {
    @ObservedObject var model: ModelsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("缓存  \(model.cacheDirectory)")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("刷新") { model.refresh() }
                Button("打开缓存目录") { model.openCache() }
            }

            if let loaded = model.loaded {
                Text(loaded.isEmpty ? "服务里现在没有加载任何模型" : "服务里已加载  \(loaded.joined(separator: ", "))")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
            } else {
                Text("服务没有在跑，看不出加载了什么")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            if model.rows.isEmpty {
                Text("缓存里是空的。下载一个模型之后回到这一屏就能看到它。")
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(model.rows) { row in
                            ModelsRow(
                                title: row.id,
                                detail: "\(ModelsModel.bytes(row.entry.bytes)) · \(ModelsModel.state(row))",
                                progress: row.progress,
                                isDefault: row.isDefault,
                                isLoaded: row.isLoaded,
                                onDefault: { model.setDefault(row) },
                                onDelete: { model.delete(row) }
                            )
                        }
                    }
                    .padding(4)
                }
                .frame(minHeight: 280)
            }

            // Download section
            Divider()

            Text("下载模型")
                .font(.system(.subheadline, design: .monospaced).bold())
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                TextField("模型 ID (如 mlx-community/Qwen2.5-7B-Instruct-4bit)", text: $model.downloadRepoId)
                    .textFieldStyle(.roundedBorder)

                Picker("源", selection: $model.downloadSource) {
                    Text("HuggingFace").tag(ModelDownloadService.Source.huggingface)
                    Text("ModelScope").tag(ModelDownloadService.Source.modelscope)
                }
                .pickerStyle(.menu)
                .frame(width: 140)

                Button("下载") {
                    let repoId = model.downloadRepoId
                    let source = model.downloadSource
                    Task {
                        await model.startDownload(repoId: repoId, source: source)
                        model.downloadRepoId = ""
                    }
                }
                .disabled(model.downloadRepoId.isEmpty)
            }

            // Active downloads
            if !model.downloadTasks.isEmpty {
                Text("下载任务")
                    .font(.system(.caption, design: .monospaced).bold())
                    .foregroundStyle(.secondary)

                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(model.downloadTasks) { task in
                            DownloadTaskRow(task: task) {
                                Task {
                                    await model.cancelDownload(taskId: task.id)
                                }
                            }
                        }
                    }
                    .padding(4)
                }
                .frame(maxHeight: 200)
            }

            if let notice = model.notice {
                Text(notice)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(width: 560, alignment: .leading)
        .onAppear { model.beginStreaming() }
        .onDisappear { model.stopStreaming() }
    }
}

/// 一行模型。
@MainActor
private struct ModelsRow: View {
    let title: String
    let detail: String
    let progress: Double?
    let isDefault: Bool
    let isLoaded: Bool
    let onDefault: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(.body, design: .monospaced))
                Text(detail)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                // 进度条只在看不出来"总共多大"时不画：画一条没有起点的进度条
                // 比不画更容易骗人。
                if let progress {
                    ProgressView(value: progress)
                        .controlSize(.small)
                        .frame(width: 200)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                if isLoaded {
                    Text("已加载").font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                }
                Button(isDefault ? "取消默认" : "设为默认", action: onDefault)
                    .buttonStyle(.borderless)
                Button("删除缓存", action: onDelete)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.red)
            }
        }
        .padding(8)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 5))
    }
}

/// 一行下载任务。
@MainActor
private struct DownloadTaskRow: View {
    let task: ModelDownloadService.DownloadTask
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(task.repoId)
                    .font(.system(.caption, design: .monospaced))
                    .lineLimit(1)
                Spacer()
                Text(task.source.rawValue)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                ProgressView(value: task.progress, total: 100)
                    .controlSize(.small)
                    .frame(width: 200)

                Text("\(Int(task.progress))%")
                    .font(.system(.caption, design: .monospaced))
                    .frame(width: 40, alignment: .trailing)

                if task.status == .downloading, task.speedBps > 0 {
                    Text(Self.formatSpeed(task.speedBps))
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                if let eta = task.etaSeconds, task.status == .downloading {
                    Text(Self.formatETA(eta))
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if task.status == .downloading || task.status == .pending {
                    Button("取消", action: onCancel)
                        .buttonStyle(.borderless)
                        .foregroundStyle(.red)
                } else if task.status == .failed, !task.error.isEmpty {
                    Text(task.error)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.red)
                        .lineLimit(1)
                }
            }
        }
        .padding(6)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }

    static func formatSpeed(_ bps: Double) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return "\(formatter.string(fromByteCount: Int64(bps)))/s"
    }

    static func formatETA(_ seconds: Int) -> String {
        if seconds < 60 {
            return "\(seconds)s"
        } else if seconds < 3600 {
            return "\(seconds / 60)m"
        } else {
            return "\(seconds / 3600)h\((seconds % 3600) / 60)m"
        }
    }
}
