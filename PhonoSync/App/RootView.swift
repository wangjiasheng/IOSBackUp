import SwiftUI
import UIKit
import Photos
import PhonoSyncCore

enum PBColors {
    static let bg = Color(hex: 0xF5F6F9)
    static let surface = Color.white
    static let textPrimary = Color(hex: 0x11161D)
    static let textSecondary = Color(hex: 0x6B7683)
    static let textTertiary = Color(hex: 0x98A2AF)
    static let accent = Color(hex: 0x2F6BFF)
    static let accentSoft = Color(hex: 0xE8EEFF)
    static let divider = Color(hex: 0xE6E9EF)
    static let danger = Color(hex: 0xE5484D)
    static let placeholder = Color(hex: 0xE4E8EF)
    static let uploadNet = Color(hex: 0xFFC107)
    static let capacityTotal = Color(hex: 0x34C759)
    static let capacityUsed = Color(hex: 0xE5484D)
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: 1)
    }
}

struct PBCard<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(PBColors.surface)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(PBColors.divider, lineWidth: 1))
    }
}

struct PBSectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.system(size: 13, weight: .semibold)).foregroundStyle(PBColors.accent) }
}

struct PBInfoRow: View {
    let label: String
    let value: String
    var body: some View {
        HStack(alignment: .top) {
            Text(label).font(.system(size: 13)).foregroundStyle(PBColors.textSecondary)
            Spacer(minLength: 12)
            Text(value).font(.system(size: 13)).foregroundStyle(PBColors.textPrimary)
                .multilineTextAlignment(.trailing)
        }.padding(.top, 8)
    }
}

struct PBCaption: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.system(size: 12)).foregroundStyle(PBColors.textSecondary) }
}

/// Android Material 风格开关：胶囊轨道 + 白色圆点，打开为强调蓝。
struct PBSwitch: View {
    @Binding var isOn: Bool
    var enabled: Bool = true

    var body: some View {
        Button {
            if enabled {
                withAnimation(.easeInOut(duration: 0.15)) { isOn.toggle() }
            }
        } label: {
            ZStack {
                Capsule()
                    .fill(isOn ? PBColors.accent : Color(hex: 0xE4E7EC))
                    .frame(width: 46, height: 26)
                if !isOn {
                    Capsule().stroke(Color(hex: 0xAEB6C2), lineWidth: 1).frame(width: 46, height: 26)
                }
                Circle()
                    .fill(Color.white)
                    .shadow(color: Color.black.opacity(0.22), radius: 1.5, x: 0, y: 1)
                    .frame(width: isOn ? 22 : 20, height: isOn ? 22 : 20)
                    .offset(x: isOn ? 10 : -10)
            }
            .frame(width: 46, height: 26)
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.5)
        .disabled(!enabled)
    }
}

/// 根视图：顶栏（标题 + 用户名/服务器胶囊）+ 内容 + 底部 3 个 Tab，与 Android 一致。
struct RootView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab = 0

    var body: some View {
        VStack(spacing: 0) {
            header
            ZStack {
                PBColors.bg.ignoresSafeArea()
                if tab == 0 { LocalAlbumTabView() }
                else if tab == 1 { RemoteAlbumTabView() }
                else { SettingsView() }
            }
            bottomTabs
        }
        .background(PBColors.bg.ignoresSafeArea())
        .task { await state.onAppear() }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                Task { await state.checkForUpdate() }
                if state.settings.syncEnabled, state.isReady, state.access.canSync, !state.syncing {
                    state.syncEnabledNow()
                }
            }
        }
        .alert(item: $state.updatePrompt) { prompt in
            Alert(title: Text(prompt.title), message: Text(prompt.message),
                  primaryButton: .default(Text("去更新")) { UIApplication.shared.open(prompt.downloadPage) },
                  secondaryButton: .cancel(Text("稍后")))
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text("相册备份").font(.system(size: 20, weight: .bold))
                .foregroundStyle(PBColors.textPrimary).lineLimit(1)
            Spacer(minLength: 8)
            Text(state.settings.userName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                 ? "未设置用户" : state.settings.userName)
                .font(.system(size: 11)).foregroundStyle(PBColors.accent).lineLimit(1)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(PBColors.surface).clipShape(Capsule())
                .overlay(Capsule().stroke(PBColors.divider, lineWidth: 1))
            Text(serverChipText).font(.system(size: 11)).foregroundStyle(PBColors.textSecondary)
                .lineLimit(1).truncationMode(.middle)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(PBColors.surface).clipShape(Capsule())
                .overlay(Capsule().stroke(PBColors.divider, lineWidth: 1))
        }
        .padding(.leading, 20).padding(.trailing, 14).padding(.top, 10).padding(.bottom, 8)
        .background(PBColors.bg)
    }

    private var serverChipText: String {
        let address = state.settings.serverAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        if !address.isEmpty { return address }
        return state.discovering ? "正在搜索服务器…" : (state.serverOnline ? "已连接" : "未发现服务器")
    }

    private var bottomTabs: some View {
        HStack(spacing: 6) {
            tabButton(0, "相册"); tabButton(1, "云端"); tabButton(2, "设置")
        }
        .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 10)
        .background(PBColors.surface)
    }

    private func tabButton(_ index: Int, _ title: String) -> some View {
        Button { tab = index } label: {
            Text(title).font(.system(size: 14, weight: tab == index ? .semibold : .regular))
                .foregroundStyle(tab == index ? PBColors.accent : PBColors.textSecondary)
                .frame(maxWidth: .infinity).padding(.vertical, 10)
                .background(tab == index ? PBColors.accentSoft : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }.buttonStyle(.plain)
    }
}

// MARK: - 相册 / 云端共用网格

private let pbThumbSide = (UIScreen.main.bounds.width - 12) / 3

private struct PBPhotoCell<Overlay: View>: View {
    let synced: Bool
    let selecting: Bool
    let selected: Bool
    let uploading: Bool
    let progress: Double
    @ViewBuilder let image: () -> Overlay

    var body: some View {
        ZStack {
            image().frame(width: pbThumbSide, height: pbThumbSide).clipped()
            if selected { PBColors.accent.opacity(0.32) }
            if uploading {
                VStack(spacing: 0) {
                    Spacer()
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Color.black.opacity(0.45)
                            PBColors.uploadNet.frame(width: geo.size.width * CGFloat(progress))
                        }
                    }.frame(height: 4)
                    Text("上传中 \(Int(progress * 100))%").font(.system(size: 10))
                        .foregroundStyle(.white).frame(maxWidth: .infinity).padding(.vertical, 2)
                        .background(Color.black.opacity(0.45))
                }
            }
            if synced && !uploading {
                VStack { Spacer(); HStack { Spacer()
                    Image(systemName: "checkmark.icloud.fill").font(.system(size: 12))
                        .foregroundStyle(.white).padding(5)
                        .background(PBColors.accent.opacity(0.9)).clipShape(Circle())
                } }.padding(4)
            }
            if selecting {
                VStack { HStack { Spacer()
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 20))
                        .foregroundStyle(selected ? PBColors.accent : Color.white).shadow(radius: 1)
                }; Spacer() }.padding(5)
            }
        }
        .frame(width: pbThumbSide, height: pbThumbSide)
        .contentShape(Rectangle())
    }
}

private func pbDayKey(_ millis: Int64) -> String {
    let date = Date(timeIntervalSince1970: Double(millis) / 1000)
    let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
    return "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)"
}

private func pbDayTitle(_ millis: Int64, _ count: Int) -> String {
    let date = Date(timeIntervalSince1970: Double(millis) / 1000)
    let cal = Calendar.current
    if cal.isDateInToday(date) { return "今天 · \(count) 项" }
    if cal.isDateInYesterday(date) { return "昨天 · \(count) 项" }
    let f = DateFormatter()
    f.locale = Locale(identifier: "zh_CN")
    f.dateFormat = cal.component(.year, from: date) == cal.component(.year, from: Date()) ? "M月d日" : "yyyy年M月d日"
    return "\(f.string(from: date)) · \(count) 项"
}

private struct PBDayGroup<Item>: Identifiable {
    let id: String
    let title: String
    let items: [Item]
}

private struct PBSelectionBar: View {
    let total: Int
    let selectedCount: Int
    let deleteTitle: String
    let onSelectAll: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack {
            Button(selectedCount == total && total > 0 ? "取消全选" : "全选", action: onSelectAll)
                .font(.system(size: 14)).foregroundStyle(PBColors.accent)
            Spacer()
            Text(selectedCount == 0 ? "已选 0 项" : "已选 \(selectedCount) 项")
                .font(.system(size: 13)).foregroundStyle(PBColors.textSecondary)
            Spacer()
            Button(deleteTitle, action: onDelete).font(.system(size: 14))
                .foregroundStyle(PBColors.danger).opacity(selectedCount == 0 ? 0.4 : 1)
                .disabled(selectedCount == 0)
        }
        .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 10)
        .background(PBColors.surface)
    }
}

private struct PBGridHeader: View {
    let title: String
    var body: some View {
        Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(PBColors.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 4)
    }
}

// MARK: - 相册（本地）

struct LocalAlbumTabView: View {
    @EnvironmentObject private var state: AppState
    @State private var assets: [PHAsset] = []
    @State private var loading = true
    @State private var selecting = false
    @State private var selected = Set<String>()
    @State private var confirmDelete = false
    @State private var viewer: PBViewerItem?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(loading && assets.isEmpty ? "正在读取相册…"
                     : (selecting ? "共 \(assets.count) 个文件 · 已选 \(selected.count) 个" : "共 \(assets.count) 个文件"))
                    .font(.system(size: 13)).foregroundStyle(PBColors.textSecondary).lineLimit(1)
                Spacer()
                Button(selecting ? "完成" : "多选") {
                    selecting.toggle()
                    if !selecting { selected.removeAll() }
                }.font(.system(size: 13)).foregroundStyle(PBColors.accent)
            }
            .padding(.leading, 20).padding(.trailing, 12).padding(.top, 4).padding(.bottom, 8)

            if !state.access.canSync && !loading {
                Text(permissionHint).font(.system(size: 12)).foregroundStyle(.orange)
                    .padding(.horizontal, 16).padding(.bottom, 6)
            }
            if assets.isEmpty && !loading {
                Spacer()
                Text("相册里还没有照片或视频").font(.system(size: 14)).foregroundStyle(PBColors.textTertiary)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(dayGroups) { group in
                            PBGridHeader(title: group.title)
                            LazyVGrid(columns: Array(repeating: GridItem(.fixed(pbThumbSide), spacing: 2), count: 3), spacing: 2) {
                                ForEach(group.items, id: \.localIdentifier) { asset in localCell(asset) }
                            }
                        }
                    }.padding(.horizontal, 4).padding(.bottom, 4)
                }.refreshable { loadAssets() }
            }
            if selecting {
                PBSelectionBar(total: assets.count, selectedCount: selected.count,
                               deleteTitle: "批量删除本地", onSelectAll: {
                    if selected.count == assets.count { selected.removeAll() }
                    else { selected = Set(assets.map { $0.localIdentifier }) }
                }, onDelete: { confirmDelete = true })
            }
        }
        .background(PBColors.bg)
        .task { loadAssets() }
        .confirmationDialog("将从手机本地删除选中的 \(selected.count) 个文件；云端已备份的内容不受影响。",
                            isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除本地", role: .destructive) { deleteSelected() }
            Button("取消", role: .cancel) {}
        }
        .fullScreenCover(item: $viewer) { item in PBViewerOverlay(item: item) }
    }

    private var dayGroups: [PBDayGroup<PHAsset>] {
        var order: [String] = []
        var map: [String: [PHAsset]] = [:]
        var millisByKey: [String: Int64] = [:]
        for asset in assets {
            let millis = Int64((asset.creationDate ?? Date()).timeIntervalSince1970 * 1000)
            let key = pbDayKey(millis)
            if map[key] == nil { order.append(key); map[key] = []; millisByKey[key] = millis }
            map[key]?.append(asset)
        }
        return order.map { PBDayGroup(id: $0, title: pbDayTitle(millisByKey[$0] ?? 0, map[$0]?.count ?? 0), items: map[$0] ?? []) }
    }

    private var permissionHint: String {
        switch state.access {
        case .denied: return "未获得相册权限，请在系统设置中允许访问照片和视频"
        case .limited: return "只授权了部分照片，其余照片与视频不会被备份。请到系统设置里改为完全访问。"
        case .notDetermined: return "正在申请相册权限…"
        default: return "未获得相册权限"
        }
    }

    private func localCell(_ asset: PHAsset) -> some View {
        let synced = state.mappedLocalIds.contains(asset.localIdentifier)
        let isSelected = selected.contains(asset.localIdentifier)
        let filename = asset.value(forKey: "filename") as? String ?? ""
        let uploading = state.progress.running && state.progress.itemName == filename
        return PBPhotoCell(synced: synced, selecting: selecting, selected: isSelected,
                           uploading: uploading, progress: state.progress.overallFraction) {
            LocalThumbView(asset: asset)
        }
        .onTapGesture {
            if selecting {
                toggle(asset.localIdentifier)
            } else {
                viewer = PBViewerItem(id: asset.localIdentifier, title: "", asset: asset, remote: nil)
            }
        }
        .onLongPressGesture { selecting = true; selected.insert(asset.localIdentifier) }
    }

    private func toggle(_ id: String) {
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }

    private func loadAssets() {
        var allowed = false
        switch state.access {
        case .full, .limited: allowed = true
        default: allowed = false
        }
        guard allowed else { assets = []; loading = false; return }
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        var found: [PHAsset] = []
        PHAsset.fetchAssets(with: .image, options: options).enumerateObjects { a, _, _ in found.append(a) }
        PHAsset.fetchAssets(with: .video, options: options).enumerateObjects { a, _, _ in found.append(a) }
        found.sort { ($0.creationDate ?? .distantPast) > ($1.creationDate ?? .distantPast) }
        assets = found
        loading = false
    }

    private func deleteSelected() {
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: Array(selected), options: nil)
        PHPhotoLibrary.shared().performChanges({ PHAssetChangeRequest.deleteAssets(fetch) }, completionHandler: { _, _ in
            DispatchQueue.main.async { selected.removeAll(); selecting = false; loadAssets() }
        })
    }
}

private struct LocalThumbView: View {
    let asset: PHAsset
    @State private var image: UIImage?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                PBColors.placeholder
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height).clipped()
                }
            }
        }
        .task(id: asset.localIdentifier) {
            let loaded: UIImage? = await withCheckedContinuation { continuation in
                let options = PHImageRequestOptions()
                options.deliveryMode = .highQualityFormat
                options.resizeMode = .fast
                options.isNetworkAccessAllowed = true
                PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 240, height: 240),
                                                      contentMode: .aspectFill, options: options) { result, _ in
                    continuation.resume(returning: result)
                }
            }
            await MainActor.run { image = loaded }
        }
    }
}

// MARK: - 云端

struct RemoteAlbumTabView: View {
    @EnvironmentObject private var state: AppState
    @State private var selecting = false
    @State private var selected = Set<String>()
    @State private var confirmDelete = false
    @State private var viewer: PBViewerItem?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(selecting ? "共 \(state.remotePhotos.count) 张 · 已选 \(selected.count) 个" : "共 \(state.remotePhotos.count) 张")
                    .font(.system(size: 13)).foregroundStyle(PBColors.textSecondary)
                Spacer()
                Button(selecting ? "完成" : "多选") {
                    selecting.toggle(); if !selecting { selected.removeAll() }
                }.font(.system(size: 13)).foregroundStyle(PBColors.accent)
            }
            .padding(.leading, 20).padding(.trailing, 12).padding(.top, 4).padding(.bottom, 8)

            if !state.remoteError.isEmpty {
                Text(state.remoteError).font(.system(size: 12)).foregroundStyle(.orange)
                    .padding(.horizontal, 16).padding(.bottom, 6)
            }
            if state.remoteLoading && state.remotePhotos.isEmpty {
                Spacer(); ProgressView(); Spacer()
            } else if state.remotePhotos.isEmpty {
                Spacer()
                Text("云端还没有照片").font(.system(size: 14)).foregroundStyle(PBColors.textTertiary)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(dayGroups) { group in
                            PBGridHeader(title: group.title)
                            LazyVGrid(columns: Array(repeating: GridItem(.fixed(pbThumbSide), spacing: 2), count: 3), spacing: 2) {
                                ForEach(group.items) { photo in remoteCell(photo) }
                            }
                        }
                    }.padding(.horizontal, 4).padding(.bottom, 4)
                }.refreshable { await state.verifyServer(); await state.loadRemote() }
            }
            if selecting {
                PBSelectionBar(total: state.remotePhotos.count, selectedCount: selected.count,
                               deleteTitle: "批量删除云端", onSelectAll: {
                    if selected.count == state.remotePhotos.count { selected.removeAll() }
                    else { selected = Set(state.remotePhotos.map { $0.id }) }
                }, onDelete: { confirmDelete = true })
            }
        }
        .background(PBColors.bg)
        .task { await state.verifyServer(); await state.loadRemote() }
        .confirmationDialog("将从服务器删除选中的 \(selected.count) 项并释放存储空间；本地文件不受影响。",
                            isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除云端", role: .destructive) {
                let chosen = state.remotePhotos.filter { selected.contains($0.id) }
                selected.removeAll(); selecting = false
                Task { await state.deleteRemote(chosen) }
            }
            Button("取消", role: .cancel) {}
        }
        .fullScreenCover(item: $viewer) { item in PBViewerOverlay(item: item) }
    }

    private var dayGroups: [PBDayGroup<RemotePhoto>] {
        var order: [String] = []
        var map: [String: [RemotePhoto]] = [:]
        var millisByKey: [String: Int64] = [:]
        for photo in state.remotePhotos {
            let millis = photo.takenAt > 0 ? photo.takenAt : photo.uploadedAt
            let key = pbDayKey(millis)
            if map[key] == nil { order.append(key); map[key] = []; millisByKey[key] = millis }
            map[key]?.append(photo)
        }
        return order.map { PBDayGroup(id: $0, title: pbDayTitle(millisByKey[$0] ?? 0, map[$0]?.count ?? 0), items: map[$0] ?? []) }
    }

    private func remoteCell(_ photo: RemotePhoto) -> some View {
        let isSelected = selected.contains(photo.id)
        return PBPhotoCell(synced: false, selecting: selecting, selected: isSelected,
                           uploading: false, progress: 0) {
            AsyncImage(url: state.remoteThumbURL(for: photo)) { phase in
                if let img = phase.image { img.resizable().scaledToFill() } else { PBColors.placeholder }
            }
        }
        .onTapGesture {
            if selecting {
                if selected.contains(photo.id) { selected.remove(photo.id) } else { selected.insert(photo.id) }
            } else {
                viewer = PBViewerItem(id: photo.id, title: photo.name, asset: nil, remote: photo)
            }
        }
        .onLongPressGesture { selecting = true; selected.insert(photo.id) }
    }
}

// MARK: - 全屏查看（点击 item 打开）

private struct PBViewerItem: Identifiable {
    let id: String
    let title: String
    let asset: PHAsset?
    let remote: RemotePhoto?
}

private struct PBViewerOverlay: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    let item: PBViewerItem

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            if let asset = item.asset {
                PBLargeAssetView(asset: asset).ignoresSafeArea()
            } else if let remote = item.remote, let url = state.remoteContentURL(for: remote) {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFit().ignoresSafeArea()
                    } else if phase.error != nil {
                        VStack(spacing: 8) {
                            Image(systemName: "photo").font(.largeTitle).foregroundStyle(.white.opacity(0.6))
                            Text("无法加载").font(.caption).foregroundStyle(.white.opacity(0.6))
                        }
                    } else {
                        ProgressView().tint(.white)
                    }
                }
            }
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(12)
                    .background(Color.black.opacity(0.45))
                    .clipShape(Circle())
            }
            .padding(.top, 14).padding(.leading, 16)
        }
    }
}

private struct PBLargeAssetView: View {
    let asset: PHAsset
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color.black
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                ProgressView().tint(.white)
            }
        }
        .task(id: asset.localIdentifier) {
            let loaded: UIImage? = await withCheckedContinuation { continuation in
                let options = PHImageRequestOptions()
                options.deliveryMode = .highQualityFormat
                options.resizeMode = .fast
                options.isNetworkAccessAllowed = true
                PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 1600, height: 1600),
                                                      contentMode: .aspectFit, options: options) { result, _ in
                    continuation.resume(returning: result)
                }
            }
            await MainActor.run { image = loaded }
        }
    }
}
