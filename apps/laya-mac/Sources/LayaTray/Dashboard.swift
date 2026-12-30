import SwiftUI
import ServiceCore

/// Dashboard 面板（issue #9）：服务状态、API 地址、运行时间、当前模型、
/// 内存占用、最近错误。
///
/// 这里只有"读"。每一行都从 `TrayState.Reading` 现取——界面自己判断出来的状态
/// 不算状态，#9 的验收要防的就是这个。
@MainActor
struct DashboardView: View {
    @ObservedObject var state: TrayState
    let host: String

    var body: some View {
        let reading = state.reading
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(reading.status.summary)
                    .font(.system(.headline, design: .monospaced))
                // 最近错误：状态机里那条 lastError，不给它另编一句文案。
                if let detail = reading.status.detail {
                    Text(detail)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }

            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 7) {
                row("服务", serviceText(reading.status))
                row("模型", modelText(reading.status))
                row("地址", reading.address(host: host))
                row("运行时间", reading.uptime ?? "看不出来")
                row("内存", reading.memory ?? "看不出来")
            }
            .font(.system(.body, design: .monospaced))

            HStack(spacing: 10) {
                ForEach(TrayAction.allCases, id: \.rawValue) { action in
                    Button(action.rawValue) {
                        Task { await state.perform(action) }
                    }
                }
                Spacer()
                Button("刷新") {
                    Task { await state.refresh() }
                }
            }
            .disabled(state.isBusy)
        }
        .padding(16)
        .frame(width: 380, alignment: .leading)
    }

    @ViewBuilder
    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label)
                .foregroundStyle(.secondary)
            Text(value)
        }
    }

    /// 第二层：HTTP 答不答。与"模型加载了没有"是两件事（#7）。
    private func serviceText(_ status: ServiceStatus) -> String {
        switch status.service {
        case .reachable: return "可访问"
        case .busy: return "繁忙（并发槽位已满）"
        case .unresponsive: return "无响应"
        case .unauthenticated: return "需要凭据"
        case .unknown: return "看不出来"
        }
    }

    /// 第三层：目标模型是不是已经加载进内存。
    private func modelText(_ status: ServiceStatus) -> String {
        switch status.model {
        case .notConfigured: return "未配置"
        case .unknown: return "看不出来"
        case .loaded: return "已就绪"
        case .notLoaded: return "未加载"
        case .unloaded: return "已卸载"
        }
    }
}
