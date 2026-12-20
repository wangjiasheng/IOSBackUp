import SwiftUI
import PhonoSyncCore

/// 设置页：卡片式布局、功能与顺序完全对齐 Android（备份 / 同步 / 服务器磁盘 / 相册整理 / 账户 / 连接 / 关于）。
struct SettingsView: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var settings: AppSettings
    @State private var showManualDialog = false
    @State private var showCleanupAlert = false
    @State private var manualInput = ""

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                backupCard
                syncCard
                storageCard
                cleanupCard
                accountCard
                connectionCard
                aboutCard
            }
            .padding(.horizontal, 14).padding(.top, 4).padding(.bottom, 20)
        }
        .background(PBColors.bg)
        .task {
            await state.verifyServer()
            await state.refreshContactsInfo()
        }
        .onChange(of: settings.serverAddress) { _ in state.saveSettings() }
        .onChange(of: settings.userName) { _ in state.saveSettings() }
        .alert("手动填写服务器地址", isPresented: $showManualDialog) {
            TextField("例如 192.168.0.114:8080", text: $manualInput)
                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("保存") {
                let value = manualInput.trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty {
                    settings.serverAddress = value
                    state.saveSettings()
                }
            }
            Button("取消", role: .cancel) {}
        }
        .alert("垃圾清理", isPresented: $showCleanupAlert) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text("iOS 端暂未接入重复照片与云端已删除副本的清理页面。")
        }
    }

    // ------------------------------------------------------------ 备份

    private var backupCard: some View {
        PBCard {
            PBSectionTitle("备份")
            HStack {
                Text("自动备份新照片和视频").font(.system(size: 13)).foregroundStyle(PBColors.textPrimary)
                Spacer()
                PBSwitch(isOn: Binding(
                    get: { settings.autoBackupEnabled },
                    set: { enabled in
                        if enabled {
                            settings.syncEnabled = false
                            state.syncStatusText = "同步已关闭"
                            settings.autoBackupEnabled = true
                            state.autoBackupStatus = "备份已开启"
                            if settings.isReady { state.backupNow() }
                        } else {
                            settings.autoBackupEnabled = false
                            state.autoBackupStatus = "自动备份已关闭"
                        }
                    }
                ))
            }
            .padding(.top, 8)
            Text(settings.autoBackupEnabled ? state.autoBackupStatus : "自动备份已关闭")
                .font(.system(size: 12)).foregroundStyle(PBColors.textSecondary).padding(.top, 4)
        }
    }

    // ------------------------------------------------------------ 同步

    private var syncCard: some View {
        PBCard {
            PBSectionTitle("同步")
            HStack {
                Text("开启同步（与自动备份互斥）").font(.system(size: 13)).foregroundStyle(PBColors.textPrimary)
                Spacer()
                PBSwitch(isOn: Binding(
                    get: { settings.syncEnabled },
                    set: { enabled in
                        if enabled {
                            settings.autoBackupEnabled = false
                            state.autoBackupStatus = "自动备份已关闭"
                            settings.syncEnabled = true
                            if settings.isReady {
                                state.syncEnabledNow()
                            } else {
                                state.syncStatusText = "请先填写用户名和服务器地址"
                            }
                        } else {
                            settings.syncEnabled = false
                            state.syncStatusText = "同步已关闭"
                        }
                    }
                ), enabled: !state.syncing)
            }
            .padding(.top, 8)
            Text(state.syncStatusText).font(.system(size: 12)).foregroundStyle(PBColors.textSecondary).padding(.top, 4)
            if state.syncing {
                Button("停止同步") { state.cancelSync() }
                    .font(.system(size: 13)).foregroundStyle(PBColors.danger).padding(.top, 6)
            }
            Text("同步让服务器和手机内容一致：手机独有的照片上传、服务器独有的照片下载到相册；通讯录按姓名合并，本地号码排在前面，服务器独有号码追加为第 2、3 个号码，并回写手机与服务器。")
                .font(.system(size: 12)).foregroundStyle(PBColors.textSecondary).padding(.top, 6)
        }
    }

    // ------------------------------------------------------------ 服务器磁盘

    private var storageCard: some View {
        Group {
            if let ping = state.diskPing, ping.diskTotalBytes > 0 {
                PBCard {
                    PBSectionTitle("服务器磁盘")
                    PBCaption("整盘容量（含系统与其他数据）").padding(.top, 6)
                    let usedFraction = min(max(Double(ping.diskUsedBytes) / Double(ping.diskTotalBytes), 0), 1)
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            PBColors.capacityTotal
                            PBColors.capacityUsed.frame(width: geo.size.width * CGFloat(usedFraction))
                        }
                    }
                    .frame(height: 10)
                    .clipShape(Capsule())
                    .padding(.top, 10)
                    Text("总容量 \(bytes(ping.diskTotalBytes)) · 可用 \(bytes(ping.diskFreeBytes))")
                        .font(.system(size: 12)).foregroundStyle(PBColors.textSecondary).padding(.top, 8)
                    Text("已用 \(bytes(ping.diskUsedBytes))")
                        .font(.system(size: 12)).foregroundStyle(PBColors.textSecondary).padding(.top, 4)
                }
            }
        }
    }

    // ------------------------------------------------------------ 相册整理

    private var cleanupCard: some View {
        PBCard {
            PBSectionTitle("相册整理")
            PBCaption("统一管理「重复照片」与「云端已删除、本地仍在」的文件；确认后再删除本地副本，删除走系统确认。")
                .padding(.top, 8)
            Text("暂无需要清理的内容")
                .font(.system(size: 12)).foregroundStyle(PBColors.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 10).padding(.vertical, 6)
                .contentShape(Rectangle())
                .onTapGesture { showCleanupAlert = true }
            Button {
                showCleanupAlert = true
            } label: {
                Text("打开垃圾清理")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(PBColors.textPrimary)
                    .frame(maxWidth: .infinity).padding(.vertical, 10)
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(PBColors.divider, lineWidth: 1))
            }
            .padding(.top, 8)
        }
    }

    // ------------------------------------------------------------ 账户

    private var accountCard: some View {
        PBCard {
            PBSectionTitle("账户")
            let name = settings.userName.trimmingCharacters(in: .whitespacesAndNewlines)
            if name.isEmpty {
                TextField("填写中文名，例如：王家胜", text: $settings.userName)
                    .font(.system(size: 13))
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .padding(.top, 8)
            } else {
                PBInfoRow(label: "当前用户", value: name)
            }
        }
    }

    // ------------------------------------------------------------ 连接

    private var connectionCard: some View {
        PBCard {
            PBSectionTitle("连接")
            Text(state.discovering ? "正在通过局域网广播搜索服务器…"
                 : (state.serverOnline ? "已连接 \(settings.serverAddress)" : "未发现服务器"))
                .font(.system(size: 12))
                .foregroundStyle(state.serverOnline ? PBColors.textSecondary : PBColors.textSecondary)
                .padding(.top, 6)
            PBInfoRow(label: "服务器 IP:端口", value: settings.serverAddress.isEmpty ? "-" : settings.serverAddress)
            PBInfoRow(label: "服务清单", value: serviceSummary)
            PBInfoRow(label: "广播发现端口", value: String(DiscoveryClient.defaultPort))
            HStack(spacing: 12) {
                Button("重新发现") { state.discoverServers() }
                    .font(.system(size: 13)).foregroundStyle(PBColors.accent)
                Button("手动填写服务器地址") {
                    manualInput = settings.serverAddress
                    showManualDialog = true
                }.font(.system(size: 13)).foregroundStyle(PBColors.accent)
            }
            .padding(.top, 12)
            ForEach(state.discovered, id: \.addressLabel) { info in
                Button {
                    state.useServer(info)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(info.addressLabel)  \(info.name)")
                            .font(.system(size: 13)).foregroundStyle(PBColors.textPrimary)
                        Text(info.services.map { $0.id }.joined(separator: " · "))
                            .font(.system(size: 11)).foregroundStyle(PBColors.textSecondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 8)
                }.buttonStyle(.plain)
            }
            Text(state.serverStatus).font(.system(size: 12)).foregroundStyle(PBColors.textSecondary).padding(.top, 8)
            Text(state.localContactsLine).font(.system(size: 12)).foregroundStyle(PBColors.textSecondary).padding(.top, 6)
            Text(state.cloudContactsLine).font(.system(size: 12)).foregroundStyle(PBColors.textSecondary).padding(.top, 4)
        }
    }

    private var serviceSummary: String {
        let ids = state.discovered.first?.services.map { $0.id } ?? []
        return ids.isEmpty ? "-" : ids.joined(separator: "、")
    }

    // ------------------------------------------------------------ 关于

    private var aboutCard: some View {
        PBCard {
            PBSectionTitle("关于")
            PBInfoRow(label: "当前版本", value: state.appVersionText)
            Text(state.updateStatus.isEmpty ? state.serverStatus : state.updateStatus)
                .font(.system(size: 13)).foregroundStyle(PBColors.textSecondary).padding(.top, 8)
            Button {
                Task { await state.checkForUpdate(showResult: true) }
            } label: {
                Text("检查更新")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(PBColors.textPrimary)
                    .frame(maxWidth: .infinity).padding(.vertical, 10)
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(PBColors.divider, lineWidth: 1))
            }
            .padding(.top, 14)
        }
    }

    private func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }
}
