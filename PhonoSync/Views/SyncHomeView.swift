import SwiftUI
import PhonoSyncCore

/// 首页：服务器状态、同步进度、计数、最近一次报告。
struct SyncHomeView: View {
    @EnvironmentObject private var state: AppState
    @Binding var showSettings: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                serverCard
                if let warning = permissionWarning {
                    banner(warning, color: .orange)
                }
                progressCard
                counterRow
                contactsCard
                actionRow
                if let toast = state.toast {
                    banner(toast, color: .red)
                }
                reportCard
                footer
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
        .refreshable {
            await state.verifyServer()
            await state.refreshContactsInfo()
        }
    }

    // ------------------------------------------------------------ 服务器

    private var serverCard: some View {
        HStack(alignment: .center, spacing: 10) {
            Circle()
                .fill(state.serverOnline ? Color.green : Color.gray.opacity(0.5))
                .frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(state.settings.serverAddress.isEmpty ? "未填写服务器地址" : state.settings.serverAddress)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Text(state.serverStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            Button("设置") { showSettings = true }
                .font(.subheadline)
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var permissionWarning: String? {
        switch state.access {
        case .full: return nil
        case .limited: return "相册权限是「选中的照片」，只能同步部分内容。请到 设置 → 隐私与安全性 → 照片 里改成「完全访问」。"
        case .denied: return "没有相册权限，请到 设置 → 隐私与安全性 → 照片 里打开。"
        case .notDetermined: return "正在申请相册权限…"
        }
    }

    // ------------------------------------------------------------ 进度

    private var progressCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(state.progress.phase.title)
                    .font(.headline)
                Spacer()
                if state.progress.running {
                    ProgressView().controlSize(.small)
                }
            }
            if state.progress.totalTasks > 0 {
                ProgressView(value: state.progress.overallFraction)
                    .tint(.accentColor)
                HStack {
                    Text("\(state.progress.finishedTasks)/\(state.progress.totalTasks) 项")
                    Spacer()
                    Text("\(Int(state.progress.overallFraction * 100))%")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            if !state.progress.itemName.isEmpty {
                Text(state.progress.itemName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if !state.progress.lastMessage.isEmpty {
                Text(state.progress.lastMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            if state.progress.failedCount > 0 {
                Text("失败 \(state.progress.failedCount) 项")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var counterRow: some View {
        HStack(spacing: 8) {
            StatTile(title: "上传", value: "\(state.progress.uploadedCount)")
            StatTile(title: "下载", value: "\(state.progress.downloadedCount)")
            StatTile(title: "本地删除", value: "\(state.progress.localDeletedCount)")
            StatTile(title: "云端删除", value: "\(state.progress.cloudDeletedCount)")
        }
    }

    /// 通讯录备份：本机电话簿统计 + 服务器上已备份的概况
    private var contactsCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("通讯录备份")
                    .font(.subheadline.weight(.medium))
                Spacer()
                if state.contactsBusy {
                    ProgressView().controlSize(.small)
                } else {
                    Button("备份") {
                        state.backupContacts()
                    }
                    .font(.caption)
                }
            }
            Text(state.localContactsLine)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(state.cloudContactsLine)
                .font(.caption)
                .foregroundStyle(.secondary)
            if !state.contactsStatus.isEmpty {
                Text(state.contactsStatus)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var actionRow: some View {
        VStack(spacing: 8) {
            Button {
                state.syncNow()
            } label: {
                Text(state.syncing ? "正在同步…" : "开始同步")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .disabled(state.syncing)

            if state.syncing {
                Button(role: .cancel) {
                    state.cancelSync()
                } label: {
                    Text("停止").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        }
    }

    // ------------------------------------------------------------ 报告

    private var reportCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("最近一次同步")
                .font(.subheadline.weight(.medium))
            if let report = state.lastReport {
                Text(report.summaryText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let fatal = report.fatalMessage {
                    Text(fatal).font(.caption).foregroundStyle(.red)
                }
                if report.cancelled {
                    Text("已取消（下次继续）").font(.caption).foregroundStyle(.orange)
                }
                ForEach(Array(state.issues.prefix(8).enumerated()), id: \.offset) { _, issue in
                    Text("· \(issue.target)：\(issue.message)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                if state.issues.count > 8 {
                    Text("…另有 \(state.issues.count - 8) 条问题")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("还没有同步记录").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var footer: some View {
        Text("已映射 \(state.journalCount) 项 · \(ByteCountFormatter.string(fromByteCount: state.journalBytes, countStyle: .file))")
            .font(.caption2)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .center)
    }

    private func banner(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(color)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(color.opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

struct StatTile: View {
    let title: String
    let value: String

    var body: some View {
        VStack(spacing: 2) {
            Text(value).font(.title3.weight(.semibold)).monospacedDigit()
            Text(title).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

extension SyncPhase {
    var title: String {
        switch self {
        case .idle: return "空闲"
        case .scanningLocal: return "读取本机相册"
        case .contactingServer: return "连接服务器"
        case .planning: return "计算同步计划"
        case .uploading: return "上传中"
        case .downloading: return "下载中"
        case .deletingLocal: return "删除本机照片"
        case .deletingCloud: return "删除云端照片"
        case .purging: return "清理云端删除记录"
        case .finished: return "同步完成"
        case .failed: return "同步失败"
        case .cancelled: return "已取消"
        }
    }
}
