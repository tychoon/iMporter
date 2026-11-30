import AppKit
import Foundation
import ImageCaptureCore
import UniformTypeIdentifiers

// MARK: - 媒体类型

enum MediaKind: String, CaseIterable, Identifiable, Hashable {
    case photo = "照片"
    case video = "视频"
    case animated = "动图"
    case screenshot = "截屏/PNG"
    case selfie = "自拍"
    case livePhoto = "实况照片"
    case sloMo = "慢动作"
    case timeLapse = "延时摄影"
    case panorama = "全景照片"

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .photo: return "photo"
        case .video: return "video"
        case .animated: return "photo.on.rectangle.angled"
        case .screenshot: return "rectangle.dashed.badge.record"
        case .selfie: return "person.crop.square"
        case .livePhoto: return "livephoto"
        case .sloMo: return "slowmo"
        case .timeLapse: return "timelapse"
        case .panorama: return "pano"
        }
    }

    /// 侧栏展示顺序
    static let displayOrder: [MediaKind] = [
        .photo, .video, .animated, .screenshot, .selfie, .livePhoto, .sloMo, .timeLapse, .panorama
    ]
}

// MARK: - 素材条目

enum ThumbnailState {
    case idle
    case loading
    case loaded
    case failed
}

final class MediaItem: ObservableObject, Identifiable {

    let id: String
    let file: ICCameraFile

    let name: String
    let uti: String
    let folderName: String
    let fileSize: Int64
    let captureDate: Date
    let isMovie: Bool
    let isHighFramerate: Bool
    let isTimeLapse: Bool

    let pixelWidth: Int
    let pixelHeight: Int
    let duration: Double

    var gpsLatitude: Double?
    var gpsLongitude: Double?
    var hasLivePhotoMarker = false
    var lensModel: String?
    var cityName: String?
    var roadName: String?

    /// 实况照片对应的视频文件
    var pairedMovieFile: ICCameraFile?
    var pairedMovieName: String?

    var kinds: Set<MediaKind> = []

    @Published var thumbnail: NSImage?
    @Published var thumbnailState: ThumbnailState = .idle

    init(file: ICCameraFile, folderName: String, deviceKey: String) {
        self.file = file
        self.name = file.name ?? "未命名"
        self.uti = file.uti ?? ""
        self.folderName = folderName
        self.fileSize = Int64(file.fileSize)
        self.isHighFramerate = file.highFramerate
        self.isTimeLapse = file.timeLapse
        self.pixelWidth = Int(file.width)
        self.pixelHeight = Int(file.height)
        self.duration = file.duration
        self.isMovie = MediaItem.resolveIsMovie(uti: file.uti, duration: file.duration)

        let date = file.creationDate
            ?? file.exifCreationDate
            ?? file.fileCreationDate
            ?? file.modificationDate
            ?? Date(timeIntervalSince1970: 0)
        self.captureDate = date

        let key = "\(folderName)/\(file.name ?? "")-\(Int64(file.fileSize))"
        self.id = "\(deviceKey)|\(key)"

        if let gps = file.gpsString, !gps.isEmpty {
            let parsed = MediaItem.parseGPSString(gps)
            self.gpsLatitude = parsed?.0
            self.gpsLongitude = parsed?.1
        }
    }

    private static func resolveIsMovie(uti: String?, duration: Double) -> Bool {
        guard let uti, !uti.isEmpty else { return duration > 0 }
        if let type = UTType(uti), type.conforms(to: .movie) || type.conforms(to: .video) {
            return true
        }
        if uti.contains("quicktime") || uti.contains("mp4") || uti.contains("m4v") {
            return true
        }
        return duration > 0
    }

    private static func parseGPSString(_ raw: String) -> (Double, Double)? {
        let parts = raw.split(whereSeparator: { $0 == "," || $0 == " " || $0 == ";" })
            .map { String($0).trimmingCharacters(in: .whitespaces) }
        guard parts.count >= 2,
              let lat = Double(parts[0]),
              let lon = Double(parts[1]),
              abs(lat) <= 90, abs(lon) <= 180,
              !(lat == 0 && lon == 0) else { return nil }
        return (lat, lon)
    }

    /// 缩略图宽高比（宽 / 高）
    var aspectRatio: CGFloat {
        guard pixelWidth > 0, pixelHeight > 0 else { return 1.0 }
        return CGFloat(pixelWidth) / CGFloat(pixelHeight)
    }

    /// 瀑布流卡片高度所需比例（竖构图被限幅，避免单张图拉满整屏）
    var layoutRatio: CGFloat {
        min(max(aspectRatio, 0.55), 2.6)
    }

    /// iPhone 通过 ImageCaptureCore 报告的 UTI 往往只有 public.image，
    /// 无法区分具体格式，因此以扩展名为主、UTI 为辅。
    var fileExtension: String {
        (name as NSString).pathExtension.uppercased()
    }

    /// GIF 动图：iPhone 原生不会产生 GIF 截屏，因此 GIF 一律归为动图，不再算截屏。
    var isAnimated: Bool {
        guard !isMovie else { return false }
        if fileExtension == "GIF" { return true }
        return uti == UTType.gif.identifier || uti == "com.compuserve.gif"
    }

    var isScreenshot: Bool {
        guard !isMovie, !isAnimated else { return false }
        if fileExtension == "PNG" { return true }
        return uti == UTType.png.identifier
    }

    var isSelfie: Bool {
        guard let lensModel else { return false }
        return lensModel.lowercased().contains("front")
    }

    /// 实况照片判定：优先信配对到的动态视频，其次依赖 EXIF 的 MakerApple 直播标记。
    /// 注意不能用 groupUUID —— 它在 iOS 上表示「原件与编辑版的关联」，与实况无关。
    var isLivePhoto: Bool {
        guard !isMovie, !isScreenshot, !isAnimated else { return false }
        if pairedMovieFile != nil { return true }
        return hasLivePhotoMarker
    }

    /// iPhone 编辑过的照片会以 IMG_E 前缀另存一份，同时保留未编辑的 IMG_ 原件。
    var isEditedCopy: Bool {
        (name as NSString).deletingPathExtension.uppercased().hasPrefix("IMG_E")
    }

    var isPanorama: Bool {
        guard !isMovie, !isScreenshot, !isAnimated else { return false }
        return pixelWidth > pixelHeight && aspectRatio >= 2.0
    }

    var hasLocation: Bool { gpsLatitude != nil && gpsLongitude != nil }

    var locationLabel: String {
        if let cityName, !cityName.isEmpty { return cityName }
        if let roadName, !roadName.isEmpty { return roadName }
        if let lat = gpsLatitude, let lon = gpsLongitude {
            return String(format: "%.3f, %.3f", lat, lon)
        }
        return "无位置信息"
    }

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }

    var formattedDuration: String? {
        guard isMovie, duration > 0 else { return nil }
        let total = Int(duration.rounded())
        let m = total / 60
        let s = total % 60
        return String(format: "%d:%02d", m, s)
    }

    var primaryKind: MediaKind {
        if isMovie {
            if isHighFramerate { return .sloMo }
            if isTimeLapse { return .timeLapse }
            return .video
        }
        if isAnimated { return .animated }
        if isLivePhoto { return .livePhoto }
        if isScreenshot { return .screenshot }
        if isSelfie { return .selfie }
        if isPanorama { return .panorama }
        return .photo
    }

    func recomputeKinds() {
        var result: Set<MediaKind> = []
        if isMovie {
            result.insert(.video)
            if isHighFramerate { result.insert(.sloMo) }
            if isTimeLapse { result.insert(.timeLapse) }
        } else if isAnimated {
            result.insert(.animated)
        } else {
            result.insert(.photo)
            if isScreenshot { result.insert(.screenshot) }
            if isSelfie { result.insert(.selfie) }
            if isPanorama { result.insert(.panorama) }
            if isLivePhoto { result.insert(.livePhoto) }
        }
        kinds = result
    }
}

// MARK: - 筛选状态

struct FilterState: Equatable {
    var kind: MediaKind?
    var monthKey: String?
    var locationKey: String?
    var searchText: String = ""
    var startDate: Date?
    var endDate: Date?
    var onlyWithLocation: Bool = false

    var isActive: Bool {
        kind != nil || monthKey != nil || locationKey != nil
            || !searchText.isEmpty || startDate != nil || endDate != nil || onlyWithLocation
    }

    mutating func reset() {
        kind = nil
        monthKey = nil
        locationKey = nil
        searchText = ""
        startDate = nil
        endDate = nil
        onlyWithLocation = false
    }
}

// MARK: - 分组辅助

struct MonthSection: Identifiable, Hashable {
    let key: String        // 2026-11
    let title: String      // 2026年11月
    let count: Int
    var id: String { key }
}

struct LocationSection: Identifiable, Hashable {
    let key: String
    let title: String
    let count: Int
    var id: String { key }
}

enum FilterEngine {

    static func monthKey(for date: Date) -> String {
        let cal = Calendar(identifier: .gregorian)
        let comps = cal.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", comps.year ?? 1970, comps.month ?? 1)
    }

    static func monthTitle(for key: String) -> String {
        let parts = key.split(separator: "-")
        guard parts.count == 2 else { return key }
        return "\(parts[0])年\(Int(parts[1]) ?? 1)月"
    }

    static func apply(_ items: [MediaItem], filter: FilterState) -> [MediaItem] {
        var result = items

        if let kind = filter.kind {
            result = result.filter { $0.kinds.contains(kind) }
        }
        if let month = filter.monthKey {
            result = result.filter { monthKey(for: $0.captureDate) == month }
        }
        if let loc = filter.locationKey {
            result = result.filter { ($0.cityName ?? $0.locationLabel) == loc }
        }
        if filter.onlyWithLocation {
            result = result.filter { $0.hasLocation }
        }
        if let start = filter.startDate {
            result = result.filter { $0.captureDate >= start }
        }
        if let end = filter.endDate {
            let endOfDay = Calendar.current.date(byAdding: .day, value: 1, to: end) ?? end
            result = result.filter { $0.captureDate < endOfDay }
        }
        let keyword = filter.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !keyword.isEmpty {
            result = result.filter { $0.name.localizedCaseInsensitiveContains(keyword) }
        }
        return result
    }

    static func months(from items: [MediaItem]) -> [MonthSection] {
        var counts: [String: Int] = [:]
        for item in items {
            counts[monthKey(for: item.captureDate), default: 0] += 1
        }
        return counts.keys.sorted(by: >).map {
            MonthSection(key: $0, title: monthTitle(for: $0), count: counts[$0] ?? 0)
        }
    }

    static func locations(from items: [MediaItem]) -> [LocationSection] {
        var counts: [String: Int] = [:]
        for item in items where item.hasLocation {
            counts[item.cityName ?? item.locationLabel, default: 0] += 1
        }
        return counts.map { LocationSection(key: $0.key, title: $0.key, count: $0.value) }
            .sorted { $0.count > $1.count }
    }
}
