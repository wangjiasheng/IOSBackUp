import SwiftUI
import PhonoSyncCore

/// 设置页（与 Android 端功能与顺序对应）：备份、同步、服务器磁盘、账号、连接、同步选项、更新与状态。
struct SettingsView: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var settings: AppSettings

    private let chunkOptions: [(String, Int)] = [
        ("跟随服务端（4 MB）", 0),
        ("2 MB（省内存）", 2 * 1024 * 1024),
        ("4 MB", 4 * 1024 * 1024),
        ("8 MB", 8 * 1024 * 1024),
    ]

    var body: some View {
        NavigationStack {
            Form {
                backupSection
                syncSection
                storageSection
                accountSection
                serverSection
                behaviorSection
                updateSection
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .task {
                await state.verifyServer()
                await state.refreshContactsInfo()
            }
            .onChange(of: settings.serverAddress) { _ in state.saveSettings() }
            .onChange(of: settings.userName) { _ in state.saveSettings() }
        }
    }

    // ------------------------------------------------------------ 备份

    private var backupSection: some View {
        Section {
            Toggle("自动备份新照片和视频", isOn: Binding(
                get: { settings.autoBackupEnabled },
                set: { enabled in
                    if enabled {
                        // 与同步互斥：打开备份会关闭同步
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
            Text(settings.autoBackupEnabled ? state.autoBackupStatus : "自动备份已关闭")
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            Text("备份")
        } footer: {
            Text("备份只把手机独有的新照片/视频上传到服务器，不下载也不删除；备份默认打开，与同步互斥。")
        }
    }

    // ------------------------------------------------------------ 同步

    private var syncSection: some View {
        Section {
            Toggle("开启同步（与自动备份互斥）", isOn: Binding(
                get: { settings.syncEnabled },
                set: { enabled in
                    if enabled {
                        // 与备份互斥：打开同步会关闭自动备份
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
            ))
            .disabled(state.syncing)

            Text(state.syncStatusText)
                .font(.caption)
                .foregroundStyle(.secondary)
            if state.syncing {
                Button("停止同步", role: .cancel) { state.cancelSync() }
            }
            Text("同步让服务器和手机内容一致：手机独有照片上传、服务器独有照片下载到相册；通讯录按姓名合并，本地号码排在前面，服务器独有号码追加为第 2、3 个号码，并回写手机与服务器。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        } header: {
            Text("同步")
        }
    }

    // ------------------------------------------------------------ 服务器磁盘

    private var storageSection: some View {
        Section("服务器磁盘") {
            if let ping = state.diskPing, ping.diskTotalBytes > 0 {
                let used = Double(ping.diskUsedBytes) / Double(ping.diskTotalBytes)
                ProgressView(value: min(max(used, 0), 1))
                LabeledContent("总容量", value: ByteCountFormatter.string(fromByteCount: ping.diskTotalBytes, countStyle: .file))
                LabeledContent("已用", value: ByteCountFormatter.string(fromByteCount: ping.diskUsedBytes, countStyle: .file))
                LabeledContent("可用", value: ByteCountFormatter.string(fromByteCount: ping.diskFreeBytes, countStyle: .file))
            } else {
                Text("连接服务器后显示整盘容量")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // ------------------------------------------------------------ 账号

    private var accountSection: some View {
        Section {
            TextField("中文名，例如：王家胜", text: $settings.userName)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            LabeledContent("设备", value: settings.deviceName)
        } header: {
            Text("账号")
        } footer: {
            Text("服务端按这个名字隔离照片、通讯录和同步状态，必须和你在服务器上用的名字一致。")
        }
    }

    // ------------------------------------------------------------ 连接

    private var serverSection: some View {
        Section {
            TextField("192.168.0.114:8080", text: $settings.serverAddress)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button {
                Task { await state.probeTypedAddress() }
            } label: {
                Label("探测这个地址", systemImage: "antenna.radiowaves.left.and.right")
            }
            Button {
                state.discoverServers()
            } label: {
                HStack {
                    Label("局域网发现服务器", systemImage: "wifi")
                    if state.discovering {
                        Spacer()
                        ProgressView().controlSize(.small)
                    }
                }
            }
            ForEach(state.discovered, id: \.addressLabel) { info in
                Button {
                    state.useServer(info)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(info.addressLabel)  \(info.name)")
                            .font(.subheadline)
                        Text(info.services.map { $0.id }.joined(separator: " · "))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("连接")
        } footer: {
            Text(state.serverStatus)
        }
    }

    // ------------------------------------------------------------ 同步选项

    private var behaviorSection: some View {
        Section {
            Toggle("把云端独有的照片下载到本机", isOn: $settings.downloadFromCloud)
            Toggle("云端删除后，本机也删除", isOn: $settings.deleteLocalWhenCloudGone)
            Toggle("本机删除后，云端也删除", isOn: $settings.deleteCloudWhenLocalGone)
            Picker("分片大小", selection: $settings.chunkSize) {
                ForEach(chunkOptions, id: \.1) { option in
                    Text(option.0).tag(option.1)
                }
            }
            Text(state.localContactsLine)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(state.cloudContactsLine)
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            Text("同步选项")
        } footer: {
            Text("以上开关只在「同步」模式下生效；通讯录在同步时自动合并（本地号码在前，服务器独有号码追加在后）。")
        }
    }

    // ------------------------------------------------------------ 更新 / 状态

    private var updateSection: some View {
        Section("关于与更新") {
            LabeledContent("版本", value: state.appVersionText)
            LabeledContent("已映射", value: "\(state.journalCount) 项")
            LabeledContent("映射体积", value: ByteCountFormatter.string(fromByteCount: state.journalBytes, countStyle: .file))
            Button {
                Task { await state.checkForUpdate(showResult: true) }
            } label: {
                Label("检查更新", systemImage: "arrow.down.circle")
            }
            if !state.updateStatus.isEmpty {
                Text(state.updateStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
