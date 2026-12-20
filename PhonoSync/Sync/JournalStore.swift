import Foundation
import PhonoSyncCore

/// 映射表的文件存储。放在沙盒 Application Support 里，跟着 App 走、不会被系统当缓存清掉。
actor JournalStore {
    private let fileURL: URL
    private var cached: SyncJournal?

    init(directory: URL) {
        fileURL = directory.appendingPathComponent(SyncJournal.fileName)
    }

    func current() -> SyncJournal {
        if let cached { return cached }
        guard let data = try? Data(contentsOf: fileURL) else {
            let empty = SyncJournal()
            cached = empty
            return empty
        }
        let loaded = SyncJournal.decode(data)
        cached = loaded
        return loaded
    }

    func replace(_ journal: SyncJournal) {
        cached = journal
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try journal.encoded().write(to: fileURL, options: .atomic)
        } catch {
            // 写盘失败只影响下次同步要不要重新比对，不打断当前流程
            NSLog("PhonoSync: 映射表保存失败：\(error.localizedDescription)")
        }
    }
}
