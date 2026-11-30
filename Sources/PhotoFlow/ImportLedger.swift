import Combine
import Foundation

/// 记录已经成功导入（下载）到本机的素材，用于在瀑布流卡片上显示“已导入”角标。
///
/// 以 `MediaItem.id`（`目录/文件名-文件大小`）作为键持久化到 UserDefaults，
/// 因此同一台设备、同一目录下的同名同尺寸素材跨启动仍能识别。
final class ImportLedger: ObservableObject {
    static let shared = ImportLedger()

    @Published private(set) var importedIDs: Set<String> = []

    private let defaultsKey = "PhotoFlow.importedIDs.v1"

    private init() {
        if let stored = UserDefaults.standard.array(forKey: defaultsKey) as? [String] {
            importedIDs = Set(stored)
        }
    }

    func contains(_ id: String) -> Bool {
        importedIDs.contains(id)
    }

    func markImported(_ id: String) {
        onMain { ledger in
            guard !ledger.importedIDs.contains(id) else { return }
            ledger.importedIDs.insert(id)
            ledger.persist()
        }
    }

    func markImported(_ ids: [String]) {
        onMain { ledger in
            guard !ids.isEmpty else { return }
            let before = ledger.importedIDs.count
            ledger.importedIDs.formUnion(ids)
            if ledger.importedIDs.count != before {
                ledger.persist()
            }
        }
    }

    func markRemoved(_ id: String) {
        onMain { ledger in
            guard ledger.importedIDs.contains(id) else { return }
            ledger.importedIDs.remove(id)
            ledger.persist()
        }
    }

    func reset() {
        onMain { ledger in
            guard !ledger.importedIDs.isEmpty else { return }
            ledger.importedIDs.removeAll()
            ledger.persist()
        }
    }

    /// 相机下载回调来自后台线程，@Published 必须在主线程改，否则卡片角标刷新会丢
    private func onMain(_ mutation: @escaping (ImportLedger) -> Void) {
        if Thread.isMainThread {
            mutation(self)
        } else {
            DispatchQueue.main.async { mutation(self) }
        }
    }

    private func persist() {
        UserDefaults.standard.set(Array(importedIDs), forKey: defaultsKey)
    }
}
