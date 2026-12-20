import Foundation
import Contacts
import Photos
import UniformTypeIdentifiers
import PhonoSyncCore

/// 导出到本地临时目录的原始文件。
struct ExportedMedia {
    let url: URL
    let name: String
    let mime: String
    let size: Int64
    let takenAtMillis: Int64
    let width: Int
    let height: Int
    let durationMillis: Int64
    let kind: MediaKind
}

/// 相册访问权限状态（同步 App 需要读写：上传要读原图，下载要写相册）。
enum LibraryAccess {
    case full
    /// 用户选了「选中的照片…」，只能看到部分相册
    case limited(Int)
    case denied
    case notDetermined

    var canSync: Bool {
        if case .full = self { return true }
        return false
    }
}

/// PhotoKit 封装：枚举资源、导出原图、写入相册、删除。
final class PhotoLibraryService: @unchecked Sendable {
    private let manager: PHAssetResourceManager

    init() {
        self.manager = PHAssetResourceManager.default()
    }

    // ------------------------------------------------------------ 权限

    var access: LibraryAccess {
        Self.describe(PHPhotoLibrary.authorizationStatus(for: .readWrite))
    }

    func requestAccess() async -> LibraryAccess {
        let status = await withCheckedContinuation { (continuation: CheckedContinuation<PHAuthorizationStatus, Never>) in
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
                continuation.resume(returning: status)
            }
        }
        return Self.describe(status)
    }

    private static func describe(_ status: PHAuthorizationStatus) -> LibraryAccess {
        switch status {
        case .notDetermined: return .notDetermined
        case .restricted, .denied: return .denied
        case .authorized: return .full
        case .limited: return .limited(Int(PHAsset.fetchAssets(with: .image, options: nil).count))
        @unknown default: return .denied
        }
    }

    // ------------------------------------------------------------ 枚举

    /// 扫描相册里的全部照片和视频（只取元数据，不读文件内容，很快）。
    func scan() -> [LocalAsset] {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        let images = PHAsset.fetchAssets(with: .image, options: options)
        let videos = PHAsset.fetchAssets(with: .video, options: options)

        var result: [LocalAsset] = []
        result.reserveCapacity(images.count + videos.count)
        for collection in [images, videos] {
            collection.enumerateObjects { asset, _, _ in
                result.append(Self.described(asset, size: 0))
            }
        }
        return result
    }

    /// 补齐指定资源的字节数：服务端按「文件名 + 大小」判重，这个值能决定要不要真的导出文件。
    func sizes(for localIds: Set<String>) async -> [String: Int64] {
        guard !localIds.isEmpty else { return [:] }
        var result: [String: Int64] = [:]
        result.reserveCapacity(localIds.count)
        await withTaskGroup(of: (String, Int64).self) { group in
            var pending = Array(localIds)
            var running = 0
            while !pending.isEmpty || running > 0 {
                while running < 6, let localId = pending.first {
                    pending.removeFirst()
                    running += 1
                    group.addTask {
                        let size = await self.originalSize(of: localId)
                        return (localId, size)
                    }
                }
                if let (localId, size) = await group.next() {
                    running -= 1
                    result[localId] = size
                }
            }
        }
        return result
    }

    private static func described(_ asset: PHAsset, size: Int64) -> LocalAsset {
        let resources = PHAssetResource.assetResources(for: asset)
        let primary = primaryResource(resources)
        let kind: MediaKind = asset.mediaType == .video ? .video : .photo
        let taken = asset.creationDate.map { Int64($0.timeIntervalSince1970 * 1000) } ?? 0
        return LocalAsset(
            localId: asset.localIdentifier,
            kind: kind,
            filename: primary?.originalFilename ?? fallbackName(asset, kind: kind),
            byteSize: size,
            takenAtMillis: taken,
            width: asset.pixelWidth,
            height: asset.pixelHeight,
            durationMillis: Int64(max(0, asset.duration) * 1000)
        )
    }

    private static func fallbackName(_ asset: PHAsset, kind: MediaKind) -> String {
        "PHOTO-\(asset.localIdentifier.components(separatedBy: "/").first ?? asset.localIdentifier).\(kind == .video ? "mov" : "jpg")"
    }

    /// 取原始资源：视频优先 `fullVideo`/`video`，图片优先 `photo`（原图，不是降级版本）。
    private static func primaryResource(_ resources: [PHAssetResource]) -> PHAssetResource? {
        let order: [PHAssetResourceType] = [.fullSizeVideo, .video, .photo, .fullSizePhoto, .alternatePhoto]
        for type in order {
            if let match = resources.first(where: { $0.type == type }) { return match }
        }
        return resources.first
    }

    private func originalSize(of localId: String) async -> Int64 {
        guard let asset = asset(for: localId),
              let resource = Self.primaryResource(PHAssetResource.assetResources(for: asset)) else { return 0 }
        return Self.fileSize(of: resource)
    }

    /// `PHAssetResource` 没有公开的文件大小字段，这里读取系统资源对象上常用的 `fileSize`；
    /// 取不到就返回 0，上传时导出文件后以实际字节数为准。
    static func fileSize(of resource: PHAssetResource) -> Int64 {
        if let number = resource.value(forKey: "fileSize") as? NSNumber, number.int64Value > 0 {
            return number.int64Value
        }
        return 0
    }

    func asset(for localId: String) -> PHAsset? {
        PHAsset.fetchAssets(withLocalIdentifiers: [localId], options: nil).firstObject
    }

    // ------------------------------------------------------------ 导出 / 写入 / 删除

    /// 把相册资源导出成临时文件（保留原始格式与 EXIF，服务端会按内容判重）。
    func export(_ asset: PHAsset, to directory: URL) async throws -> ExportedMedia {
        guard let resource = Self.primaryResource(PHAssetResource.assetResources(for: asset)) else {
            throw SyncEngineError.missingAsset(asset.localIdentifier)
        }
        let safeName = Self.sanitize(resource.originalFilename)
        let target = directory.appendingPathComponent("\(UUID().uuidString)-\(safeName)")
        let kind: MediaKind = asset.mediaType == .video ? .video : .photo

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            manager.writeData(for: resource, toFile: target, options: PHAssetResourceRequestOptions()) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: ())
                }
            }
        }

        let attributes = try? FileManager.default.attributesOfItem(atPath: target.path)
        let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        let mime = UTType(resource.uniformTypeIdentifier)?.preferredMIMEType
            ?? (kind == .video ? "video/quicktime" : "image/jpeg")
        return ExportedMedia(
            url: target,
            name: safeName,
            mime: mime,
            size: size,
            takenAtMillis: asset.creationDate.map { Int64($0.timeIntervalSince1970 * 1000) } ?? 0,
            width: asset.pixelWidth,
            height: asset.pixelHeight,
            durationMillis: Int64(max(0, asset.duration) * 1000),
            kind: kind
        )
    }

    /// 把云端下载下来的文件写进相册，返回新的 localIdentifier。
    func importMedia(from url: URL, kind: MediaKind, takenAtMillis: Int64) async throws -> String {
        var placeholder: PHObjectPlaceholder?
        let date = takenAtMillis > 0 ? Date(timeIntervalSince1970: Double(takenAtMillis) / 1000) : nil
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: kind == .video ? .video : .photo, fileURL: url, options: nil)
            if let date { request.creationDate = date }
            placeholder = request.placeholderForCreatedAsset
        }
        guard let identifier = placeholder?.localIdentifier else {
            throw SyncEngineError.importFailed(url.lastPathComponent)
        }
        return identifier
    }

    func deleteAssets(localIds: [String]) async throws {
        guard !localIds.isEmpty else { return }
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: localIds, options: nil)
        guard assets.count > 0 else { return }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.deleteAssets(assets)
        }
    }

    static func sanitize(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? "photo" : trimmed
        let allowed = CharacterSet(charactersIn: "/\\?%*|\"<>:")
        return base.components(separatedBy: allowed).joined(separator: "_")
    }
}

// MARK: - 通讯录（电话号码）备份

/// 一个联系人的姓名与所有电话号码
struct ContactBackupItem: Codable, Sendable {
    let name: String
    let phones: [String]
}

/// 上传到服务器的通讯录备份报文（POST /photobackup/api/contacts）
struct ContactsBackupPayload: Codable, Sendable {
    let deviceName: String
    let savedAt: Int64
    let contactCount: Int
    let phoneCount: Int
    let contacts: [ContactBackupItem]
}

/// 通讯录授权状态（界面展示用）
enum ContactsAuthorization {
    case notDetermined
    case denied
    case authorized
}

enum ContactsBackup {
    static func requestAccess() async -> Bool {
        await withCheckedContinuation { continuation in
            CNContactStore().requestAccess(for: .contacts) { granted, _ in
                continuation.resume(returning: granted)
            }
        }
    }

    /// 读取手机通讯录里的所有联系人及其全部电话号码。
    static func collect(deviceName: String) throws -> ContactsBackupPayload {
        let keys: [CNKeyDescriptor] = [
            CNContactGivenNameKey as CNKeyDescriptor,
            CNContactFamilyNameKey as CNKeyDescriptor,
            CNContactMiddleNameKey as CNKeyDescriptor,
            CNContactNicknameKey as CNKeyDescriptor,
            CNContactOrganizationNameKey as CNKeyDescriptor,
            CNContactPhoneNumbersKey as CNKeyDescriptor
        ]
        let request = CNContactFetchRequest(keysToFetch: keys)
        var items: [ContactBackupItem] = []
        try CNContactStore().enumerateContacts(with: request) { contact, _ in
            let name = displayName(contact)
            var seen = Set<String>()
            var phones: [String] = []
            for phone in contact.phoneNumbers {
                let number = phone.value.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if !number.isEmpty, seen.insert(number).inserted {
                    phones.append(number)
                }
            }
            if !name.isEmpty || !phones.isEmpty {
                items.append(ContactBackupItem(name: name.isEmpty ? "未命名" : name, phones: phones))
            }
        }
        items.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let phoneCount = items.reduce(0) { $0 + $1.phones.count }
        return ContactsBackupPayload(
            deviceName: deviceName,
            savedAt: Int64(Date().timeIntervalSince1970 * 1000),
            contactCount: items.count,
            phoneCount: phoneCount,
            contacts: items
        )
    }

    /// 本机通讯录统计（联系人数量 / 电话号码数量）
    struct LocalSummary: Sendable, Equatable {
        let contactCount: Int
        let phoneCount: Int
    }

    /// 当前通讯录权限（只读系统状态，不弹授权框）
    static var authorization: ContactsAuthorization {
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .authorized: return .authorized
        case .notDetermined: return .notDetermined
        default: return .denied
        }
    }

    /// 统计本机通讯录里的联系人 / 电话号码数量（需已授权；只读取，不上传）
    static func localSummary() throws -> LocalSummary {
        let payload = try collect(deviceName: "")
        return LocalSummary(contactCount: payload.contactCount, phoneCount: payload.phoneCount)
    }

    private static func displayName(_ contact: CNContact) -> String {
        let family = contact.familyName.trimmingCharacters(in: .whitespacesAndNewlines)
        let given = contact.givenName.trimmingCharacters(in: .whitespacesAndNewlines)
        var name = family + given
        if name.isEmpty {
            name = contact.organizationName.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if name.isEmpty {
            name = contact.nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return name
    }
}
