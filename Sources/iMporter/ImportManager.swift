import AppKit
import Foundation
import ImageCaptureCore

enum ImportError: LocalizedError {
    case cannotCreateFile(String)
    case deviceError(String)

    var errorDescription: String? {
        switch self {
        case .cannotCreateFile(let path): return "无法创建文件：\(path)"
        case .deviceError(let message): return "读取失败：\(message)"
        }
    }
}

final class ImportManager: ObservableObject {

    @Published private(set) var isImporting = false
    @Published private(set) var completedCount = 0
    @Published private(set) var totalCount = 0
    @Published private(set) var currentName = ""
    @Published private(set) var lastImportedFolder: URL?
    @Published private(set) var failures: [String] = []

    private let chunkSize: Int64 = 4 * 1024 * 1024

    func importItems(_ selected: [MediaItem], to directory: URL, completion: @escaping (Int) -> Void) {
        guard !selected.isEmpty, !isImporting else { return }

        isImporting = true
        completedCount = 0
        totalCount = selected.count
        failures = []
        lastImportedFolder = directory

        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        var queue = selected
        var successCount = 0

        func next() {
            guard !queue.isEmpty else {
                self.isImporting = false
                self.currentName = ""
                completion(successCount)
                return
            }
            let item = queue.removeFirst()
            self.currentName = item.name

            var files: [(ICCameraFile, String)] = [(item.file, item.name)]
            if let movie = item.pairedMovieFile, let movieName = item.pairedMovieName {
                files.append((movie, movieName))
            }

            self.downloadSequentially(files, index: 0, to: directory) { error in
                let finish = {
                    if let error {
                        self.failures.append("\(item.name)：\(error.localizedDescription)")
                    } else {
                        ImportLedger.shared.markImported(item.id)
                        successCount += 1
                    }
                    self.completedCount += 1
                    next()
                }
                if Thread.isMainThread {
                    finish()
                } else {
                    DispatchQueue.main.async(execute: finish)
                }
            }
        }

        next()
    }

    private func downloadSequentially(
        _ files: [(ICCameraFile, String)],
        index: Int,
        to directory: URL,
        completion: @escaping (Error?) -> Void
    ) {
        guard index < files.count else {
            completion(nil)
            return
        }
        let (file, name) = files[index]
        let target = uniqueURL(for: name, in: directory)

        download(file: file, to: target) { [weak self] error in
            guard let self else { return }
            if let error {
                completion(error)
            } else {
                self.downloadSequentially(files, index: index + 1, to: directory, completion: completion)
            }
        }
    }

    private func uniqueURL(for name: String, in directory: URL) -> URL {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = directory.appendingPathComponent(name)
        var counter = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            let newName = ext.isEmpty ? "\(base)_\(counter)" : "\(base)_\(counter).\(ext)"
            candidate = directory.appendingPathComponent(newName)
            counter += 1
        }
        return candidate
    }

    private func download(file: ICCameraFile, to url: URL, completion: @escaping (Error?) -> Void) {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            completion(ImportError.cannotCreateFile(url.path))
            return
        }
        guard let handle = FileHandle(forWritingAtPath: url.path) else {
            completion(ImportError.cannotCreateFile(url.path))
            return
        }

        let total = Int64(file.fileSize)

        func read(offset: Int64) {
            if total > 0, offset >= total {
                try? handle.close()
                completion(nil)
                return
            }
            let length = total > 0 ? min(chunkSize, total - offset) : chunkSize
            file.requestReadData(atOffset: offset, length: length) { data, error in
                DispatchQueue.main.async {
                    if let error {
                        try? handle.close()
                        try? FileManager.default.removeItem(at: url)
                        completion(ImportError.deviceError(error.localizedDescription))
                        return
                    }
                    guard let data, !data.isEmpty else {
                        try? handle.close()
                        completion(nil)
                        return
                    }
                    handle.write(data)
                    read(offset: Int64(data.count) + offset)
                }
            }
        }

        read(offset: 0)
    }

    func reset() {
        isImporting = false
        completedCount = 0
        totalCount = 0
        currentName = ""
        failures = []
    }
}
