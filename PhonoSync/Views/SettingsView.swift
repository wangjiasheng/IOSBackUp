import SwiftUI
import PhonoSyncCore

/// 设置页：用户名、服务器地址（手填 / 发现）、同步开关。
struct SettingsView: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss

    private let chunkOptions: [(String, Int)] = [
        ("跟随服务端（4 MB）", 0),
        ("2 MB（省内存）", 2 * 1024 * 1024),
        ("4 MB", 4 * 1024 * 1024),
        ("8 MB", 8 * 1024 * 1024),
    ]

    var body: some View {
        NavigationStack {
            Form {
                identitySection
                serverSection
                behaviorSection
                contactsSection
                statusSection
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .task { await state.refreshContactsInfo() }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        state.saveSettings()
                        dismiss()
                    }
                    .disabled(!settings.isReady)
                }
            }
        }
    }

    private var identitySection: some View {
        Section {
            TextField("中文名，例如：王家胜", text: $settings.userName)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        } header: {
            Text("用户名")
        } footer: {
            Text("服务端按这个名字隔离照片（名字的 MD5 就是用户 id），必须和你在服务器上用的名字一致。")
        }
    }

    private var serverSection: some View {
        Section {
            TextField("192.168.0.116:8080", text: $settings.serverAddress)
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
            Text("服务器地址")
        } footer: {
            Text(state.serverStatus)
        }
    }

    private var behaviorSection: some View {
        Section {
            Toggle("把云端独有的照片下载到本机", isOn: $settings.downloadFromCloud)
            Toggle("云端删除后，本机也删除", isOn: $settings.deleteLocalWhenCloudGone)
            Toggle("本机删除后，云端也删除", isOn: $settings.deleteCloudWhenLocalGone)
            Toggle("打开 App 时自动同步", isOn: $settings.autoSyncOnOpen)
            Picker("分片大小", selection: $settings.chunkSize) {
                ForEach(chunkOptions, id: \.1) { option in
                    Text(option.0).tag(option.1)
                }
            }
        } header: {
            Text("同步行为")
        } footer: {
            Text("两端都开着删除就是完整双向同步；只想单向备份可关掉对应的开关。")
        }
    }

    private var contactsSection: some View {
        Section {
            Text(state.localContactsLine)
                .font(.footnote)
            Text(state.cloudContactsLine)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button {
                state.backupContacts()
            } label: {
                HStack {
                    Label("备份手机里的所有电话号码", systemImage: "person.crop.circle.badge.arrow.up")
                    if state.contactsBusy {
                        Spacer()
                        ProgressView().controlSize(.small)
                    }
                }
            }
            .disabled(state.contactsBusy)
            if !state.contactsStatus.isEmpty {
                Text(state.contactsStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("通讯录备份")
        } footer: {
            Text("读取本机通讯录里所有联系人的姓名与电话号码，上传到你的服务器按用户名保存。")
        }
    }

    private var statusSection: some View {
        Section("当前状态") {
            LabeledContent("版本", value: state.appVersionText)
            LabeledContent("已映射", value: "\(state.journalCount) 项")
            LabeledContent("映射体积", value: ByteCountFormatter.string(fromByteCount: state.journalBytes, countStyle: .file))
            LabeledContent("设备", value: settings.deviceName)
            Button("检查更新") {
                Task { await state.checkForUpdate(showResult: true) }
            }
            if !state.updateStatus.isEmpty {
                Text(state.updateStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
