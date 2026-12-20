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

    private static func normalizePhone(_ value: String) -> String {
        return value.filter { $0.isNumber || $0 == "+" }
    }

    /// 同步模式下的通讯录合并：本地号码在前，服务器独有号码追加为第 2、3… 个；
    /// 结果回写手机通讯录并上传到服务器（与 Android 端规则一致）。
    static func mergeWithServer(api: ApiClient, deviceName: String) async -> String {
        guard CNContactStore.authorizationStatus(for: .contacts) == .authorized else {
            return "通讯录未授权，未合并"
        }
        var serverByName: [String: [String]] = [:]
        if let (data, _) = try? await api.raw(method: "GET", path: "contacts"),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let array = obj["contacts"] as? [[String: Any]] {
            for item in array {
                let name = (item["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { continue }
                var list = serverByName[name] ?? []
                for raw in (item["phones"] as? [String]) ?? [] {
                    let number = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !number.isEmpty && !list.contains(where: { normalizePhone($0) == normalizePhone(number) }) {
                        list.append(number)
                    }
                }
                serverByName[name] = list
            }
        }

        let store = CNContactStore()
        let keys: [CNKeyDescriptor] = [
            CNContactIdentifierKey as CNKeyDescriptor,
            CNContactGivenNameKey as CNKeyDescriptor,
            CNContactFamilyNameKey as CNKeyDescriptor,
            CNContactOrganizationNameKey as CNKeyDescriptor,
            CNContactNicknameKey as CNKeyDescriptor,
            CNContactPhoneNumbersKey as CNKeyDescriptor
        ]
        let request = CNContactFetchRequest(keysToFetch: keys)
        var contacts: [CNContact] = []
        do {
            try store.enumerateContacts(with: request) { contact, _ in
                contacts.append(contact)
            }
        } catch {
            return "通讯录读取失败"
        }
        var localByName: [String: [String]] = [:]
        var firstContactByName: [String: CNContact] = [:]
        var existingByContact: [String: Set<String>] = [:]
        for contact in contacts {
            let name = displayName(contact)
            guard !name.isEmpty else { continue }
            let numbers = contact.phoneNumbers.map { $0.value.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            guard !numbers.isEmpty else { continue }
            if localByName[name] == nil {
                localByName[name] = []
                firstContactByName[name] = contact
            }
            localByName[name]?.append(contentsOf: numbers)
            var set = Set<String>()
            for number in numbers { set.insert(normalizePhone(number)) }
            existingByContact[contact.identifier] = set
        }

        var order = Array(localByName.keys)
        for name in serverByName.keys where !localByName.keys.contains(name) {
            order.append(name)
        }
        var merged: [(String, [String])] = []
        for name in order {
            var list: [String] = []
            var seen = Set<String>()
            for number in (localByName[name] ?? []) + (serverByName[name] ?? []) {
                let key = normalizePhone(number)
                if !key.isEmpty && seen.insert(key).inserted {
                    list.append(number)
                }
            }
            merged.append((name, list))
        }

        let save = CNSaveRequest()
        var addedNumbers = 0
        var createdContacts = 0
        for (name, numbers) in merged {
            if let contact = firstContactByName[name] {
                let existing = existingByContact[contact.identifier] ?? []
                let missing = numbers.filter { !existing.contains(normalizePhone($0)) }
                if !missing.isEmpty, let mutable = contact.mutableCopy() as? CNMutableContact {
                    for number in missing {
                        mutable.phoneNumbers.append(CNLabeledValue(
                            label: CNLabelOther, value: CNPhoneNumber(stringValue: number)
                        ))
                    }
                    save.update(mutable)
                    addedNumbers += missing.count
                }
            } else if !numbers.isEmpty {
                let created = CNMutableContact()
                created.givenName = name
                created.phoneNumbers = numbers.map {
                    CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: $0))
                }
                save.add(created, toContainerWithIdentifier: nil)
                createdContacts += 1
                addedNumbers += numbers.count
            }
        }
        do {
            try store.execute(save)
        } catch {
            return "通讯录回写失败：\(error.localizedDescription)"
        }

        var payload: [[String: Any]] = []
        for (name, numbers) in merged {
            payload.append(["name": name, "phones": numbers])
        }
        let body: [String: Any] = [
            "deviceName": deviceName,
            "savedAt": Int64(Date().timeIntervalSince1970 * 1000),
            "contactCount": merged.count,
            "phoneCount": merged.reduce(0) { $0 + $1.1.count },
            "contacts": payload
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else {
            return "通讯录上传失败"
        }
        _ = try? await api.raw(method: "POST", path: "contacts", body: data,
                               contentType: "application/json; charset=UTF-8", timeout: 60)
        var text = "通讯录合并 \(merged.count) 位"
        if addedNumbers > 0 { text += "，新增号码 \(addedNumbers) 个" }
        if createdContacts > 0 { text += "，新建联系人 \(createdContacts) 位" }
        return text
    }
}
