import SwiftUI
import UIKit
import Photos
import PhonoSyncCore

/// 根视图：底部三个 Tab（相册 / 云端 / 设置），与 Android 端一致。
struct RootView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            LocalAlbumTabView()
                .tabItem { Label("相册", systemImage: "photo.on.rectangle") }
                .tag(0)
            RemoteAlbumTabView()
                .tabItem { Label("云端", systemImage: "icloud") }
                .tag(1)
            SettingsView()
                .tabItem { Label("设置", systemImage: "gearshape") }
                .tag(2)
        }
        .task {
            await state.onAppear()
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                Task { await state.checkForUpdate() }
                if state.settings.syncEnabled, state.isReady, state.access.canSync, !state.syncing {
                    state.syncEnabledNow()
                }
            }
        }
        .alert(item: $state.updatePrompt) { prompt in
            Alert(
                title: Text(prompt.title),
                message: Text(prompt.message),
                primaryButton: .default(Text("去更新")) {
                    UIApplication.shared.open(prompt.downloadPage)
                },
                secondaryButton: .cancel(Text("稍后"))
            )
        }
    }
}

// MARK: - 相册（本地）

private let localThumbSide = (UIScreen.main.bounds.width - 12) / 3

struct LocalAlbumTabView: View {
    @EnvironmentObject private var state: AppState
    @State private var assets: [PHAsset] = []
    @State private var selecting = false
    @State private var selected = Set<String>()
    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    Text("共 \(assets.count) 项")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(selecting ? "完成" : "选择") {
                        selecting.toggle()
                        if !selecting { selected.removeAll() }
                    }
                    .font(.subheadline)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)

                modeBanner
                if !state.access.canSync {
                    Text(permissionHint)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .padding(8)
                }

                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(localThumbSide), spacing: 2), count: 3), spacing: 2) {
                        ForEach(assets, id: \.localIdentifier) { asset in
                            ZStack(alignment: .bottomTrailing) {
                                LocalThumbView(asset: asset)
                                    .frame(width: localThumbSide, height: localThumbSide)
                                    .clipped()
                                if state.mappedLocalIds.contains(asset.localIdentifier) {
                                    Image(systemName: "checkmark.icloud.fill")
                                        .font(.caption2)
                                        .foregroundStyle(.white)
                                        .padding(4)
                                        .background(Color.accentColor.opacity(0.85))
                                        .clipShape(Circle())
                                        .padding(4)
                                }
                                if selecting {
                                    Image(systemName: selected.contains(asset.localIdentifier) ? "checkmark.circle.fill" : "circle")
                                        .font(.title3)
                                        .foregroundStyle(selected.contains(asset.localIdentifier) ? Color.accentColor : Color.white)
                                        .padding(6)
                                }
                            }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if selecting { toggle(asset.localIdentifier) }
                            }
                            .onLongPressGesture {
                                selecting = true
                                selected.insert(asset.localIdentifier)
                            }
                        }
                    }
                    .padding(2)
                }

                if selecting {
                    HStack {
                        Button(selected.count == assets.count && !assets.isEmpty ? "取消全选" : "全选") {
                            if selected.count == assets.count {
                                selected.removeAll()
                            } else {
                                selected = Set(assets.map { $0.localIdentifier })
                            }
                        }
                        Spacer()
                        Text("已选 \(selected.count) 项")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("删除本地", role: .destructive) { confirmDelete = true }
                            .disabled(selected.isEmpty)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color(.secondarySystemGroupedBackground))
                }
            }
            .navigationTitle("相册备份")
            .navigationBarTitleDisplayMode(.inline)
            .task { loadAssets() }
            .refreshable { loadAssets() }
            .confirmationDialog("将从手机本地删除选中的 \(selected.count) 个文件；云端已备份的内容不受影响。",
                                isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("删除本地", role: .destructive) { deleteSelected() }
                Button("取消", role: .cancel) {}
            }
        }
    }

    private var permissionHint: String {
        switch state.access {
        case .denied:
            return "未获得相册权限，请在系统设置里允许访问照片"
        case .limited:
            return "只授权了部分照片，其余照片无法备份/同步，请在系统设置里改为完全访问"
        case .notDetermined:
            return "正在申请相册权限…"
        default:
            return "相册权限不足"
        }
    }

    private var modeBanner: some View {
        Group {
            if state.settings.syncEnabled {
                Text(state.syncStatusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 4)
            } else if state.settings.autoBackupEnabled {
                Text(state.autoBackupStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 4)
            }
        }
    }

    private func toggle(_ id: String) {
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }

    private func loadAssets() {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        var found: [PHAsset] = []
        PHAsset.fetchAssets(with: .image, options: options).enumerateObjects { asset, _, _ in found.append(asset) }
        PHAsset.fetchAssets(with: .video, options: options).enumerateObjects { asset, _, _ in found.append(asset) }
        found.sort { ($0.creationDate ?? .distantPast) > ($1.creationDate ?? .distantPast) }
        assets = found
    }

    private func deleteSelected() {
        let ids = Array(selected)
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        PHPhotoLibrary.shared().performChanges({
            PHAssetChangeRequest.deleteAssets(fetch)
        }, completionHandler: { _, _ in
            DispatchQueue.main.async {
                selected.removeAll()
                selecting = false
                loadAssets()
            }
        })
    }
}

private struct LocalThumbView: View {
    let asset: PHAsset
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color.secondary.opacity(0.12)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: localThumbSide, height: localThumbSide)
                    .clipped()
            }
        }
        .task(id: asset.localIdentifier) {
            let loaded: UIImage? = await withCheckedContinuation { continuation in
                let options = PHImageRequestOptions()
                options.deliveryMode = .highQualityFormat
                options.resizeMode = .fast
                options.isNetworkAccessAllowed = true
                PHImageManager.default().requestImage(
                    for: asset, targetSize: CGSize(width: 240, height: 240),
                    contentMode: .aspectFill, options: options
                ) { result, _ in
                    continuation.resume(returning: result)
                }
            }
            await MainActor.run { image = loaded }
        }
    }
}

// MARK: - 云端（服务器照片）

struct RemoteAlbumTabView: View {
    @EnvironmentObject private var state: AppState
    @State private var selecting = false
    @State private var selected = Set<String>()
    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    Text("共 \(state.remotePhotos.count) 张")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(selecting ? "完成" : "选择") {
                        selecting.toggle()
                        if !selecting { selected.removeAll() }
                    }
                    .font(.subheadline)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)

                if !state.remoteError.isEmpty {
                    Text(state.remoteError)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .padding(8)
                }
                if state.remoteLoading && state.remotePhotos.isEmpty {
                    ProgressView().padding(.top, 40)
                }

                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(localThumbSide), spacing: 2), count: 3), spacing: 2) {
                        ForEach(state.remotePhotos) { photo in
                            ZStack(alignment: .bottomTrailing) {
                                AsyncImage(url: state.remoteThumbURL(for: photo)) { phase in
                                    if let image = phase.image {
                                        image.resizable().scaledToFill()
                                    } else {
                                        Color.secondary.opacity(0.12)
                                    }
                                }
                                .frame(width: localThumbSide, height: localThumbSide)
                                .clipped()
                                if selecting {
                                    Image(systemName: selected.contains(photo.id) ? "checkmark.circle.fill" : "circle")
                                        .font(.title3)
                                        .foregroundStyle(selected.contains(photo.id) ? Color.accentColor : Color.white)
                                        .padding(6)
                                }
                            }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if selecting {
                                    if selected.contains(photo.id) { selected.remove(photo.id) } else { selected.insert(photo.id) }
                                }
                            }
                            .onLongPressGesture {
                                selecting = true
                                selected.insert(photo.id)
                            }
                        }
                    }
                    .padding(2)
                }

                if selecting {
                    HStack {
                        Button(selected.count == state.remotePhotos.count && !state.remotePhotos.isEmpty ? "取消全选" : "全选") {
                            if selected.count == state.remotePhotos.count {
                                selected.removeAll()
                            } else {
                                selected = Set(state.remotePhotos.map { $0.id })
                            }
                        }
                        Spacer()
                        Text("已选 \(selected.count) 项")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("删除云端", role: .destructive) { confirmDelete = true }
                            .disabled(selected.isEmpty)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color(.secondarySystemGroupedBackground))
                }
            }
            .navigationTitle("云端照片")
            .navigationBarTitleDisplayMode(.inline)
            .task {
                await state.verifyServer()
                await state.loadRemote()
            }
            .refreshable {
                await state.verifyServer()
                await state.loadRemote()
            }
            .confirmationDialog("将从服务器删除选中的 \(selected.count) 项并释放存储空间；本地文件不受影响。",
                                isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("删除云端", role: .destructive) {
                    let chosen = state.remotePhotos.filter { selected.contains($0.id) }
                    selected.removeAll()
                    selecting = false
                    Task { await state.deleteRemote(chosen) }
                }
                Button("取消", role: .cancel) {}
            }
        }
    }
}
