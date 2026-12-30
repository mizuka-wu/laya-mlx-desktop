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

    @Published private(set) var notice: String?

    private let state: TrayState

    private var stream: Task<Void, Never>?

    init(state: TrayState) {
        self.state = state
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
