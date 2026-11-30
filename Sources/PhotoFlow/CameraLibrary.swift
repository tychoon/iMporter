import AppKit
import CoreLocation
import Foundation
import ImageCaptureCore

enum LibraryStatus: Equatable {
    case browsing
    case noDevice
    case opening(String)
    case enumerating
    case ready
    case failed(String)

    var message: String {
        switch self {
        case .browsing: return "正在检测设备…"
        case .noDevice: return "未检测到设备"
        case .opening(let name): return "正在连接 \(name)…"
        case .enumerating: return "正在读取素材列表…"
        case .ready: return "设备已就绪"
        case .failed(let reason): return reason
        }
    }
}

final class CameraLibrary: NSObject, ObservableObject {

    @Published private(set) var devices: [ICDevice] = []
    @Published private(set) var activeDevice: ICCameraDevice?
    @Published private(set) var items: [MediaItem] = []
    @Published private(set) var status: LibraryStatus = .browsing
    @Published private(set) var metadataProgress: Double = 0
    /// 是否同时展示 iPhone 上保留的未编辑原件（默认隐藏，避免每条素材出现两次）
    @Published var showOriginals = false {
        didSet { rebuildItems() }
    }
    private var supersededIDs: Set<String> = []
    @Published private(set) var isAccessRestricted = false

    // MARK: 删除状态
    @Published private(set) var isDeleting = false
    @Published private(set) var deleteError: String?
    @Published private(set) var lastDeletedCount = 0
    var pendingDeleteIDs: Set<String> = []
    private var pendingDeleteFiles: [ICCameraItem] = []
    private var verifyRemaining: Set<String> = []
    private var verifyPendingCount = 0
    private var verifyFinished = false
    private var readProbes: [ReadProbeHolder] = []
    var pendingDeleteCompletion: ((Result<Int, Error>) -> Void)?
    private var deleteHandledByBlock = false
    var deleteWatchdog: DispatchWorkItem?

    private let browser = ICDeviceBrowser()
    /// 设备接入后自动连接，用户不必先点一次"连接"确认
    private var autoConnectWork: DispatchWorkItem?
    private var openAttempts = 0
    private let maxOpenAttempts = 2
    private var itemsByID: [String: MediaItem] = [:]
    private var mergedMovieIDs: Set<String> = []
    private let metaCache = MetadataStore()
    private var refreshWork: DispatchWorkItem?

    private var metaQueue: [MediaItem] = []
    private var metaActive = 0
    private let metaMaxConcurrent = 12
    private var metaResolved = 0

    private var thumbQueue: [MediaItem] = []
    private var thumbActive = 0
    private let thumbMaxConcurrent = 6

    private var geocodeQueue: [(key: String, lat: Double, lon: Double)] = []
    private var geocodeRunning = false
    private var locationCache: [String: String] = [:]
    private let geocoder = CLGeocoder()

    override init() {
        super.init()
        browser.delegate = self
        browser.browsedDeviceTypeMask = ICDeviceTypeMask(
            rawValue: ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue
        ) ?? .camera
        browser.start()
        status = .noDevice
    }

    deinit {
        browser.stop()
    }

    // MARK: - 设备连接

    func connect(_ device: ICDevice) {
        guard let camera = device as? ICCameraDevice else { return }
        autoConnectWork?.cancel()
        autoConnectWork = nil
        openAttempts = 0

        if let current = activeDevice, current !== camera {
            // 旧会话必须先关闭，新设备才拿得到会话锁；否则表现为"点选新设备后相册一片空白"
            activeDevice = nil
            clearLibrary()
            status = .opening(device.name ?? "设备")
            current.requestCloseSession(options: nil) { [weak self] _ in
                DispatchQueue.main.async { self?.openSession(camera) }
            }
            return
        }
        openSession(camera)
    }

    /// 真正打开设备会话。首次失败多为 iPhone 还没点"信任"，短暂等待后自动重试一次
    private func openSession(_ camera: ICCameraDevice) {
        clearLibrary()

        camera.delegate = self
        activeDevice = camera
        let name = camera.name ?? "设备"
        status = .opening(name)

        camera.requestOpenSession(options: nil) { [weak self] error in
            DispatchQueue.main.async {
                guard let self, let current = self.activeDevice, current === camera else { return }
                if let error {
                    self.openAttempts += 1
                    if self.openAttempts < self.maxOpenAttempts {
                        self.status = .opening("\(name)（请在 iPhone 上点「信任」）")
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                            guard let self, let current = self.activeDevice, current === camera else { return }
                            self.openSession(camera)
                        }
                    } else {
                        self.activeDevice = nil
                        camera.delegate = nil
                        self.clearLibrary()
                        self.status = .failed("打开设备失败：\(error.localizedDescription)")
                        self.scheduleAutoConnect(delay: 5.0)
                    }
                    return
                }
                self.openAttempts = 0
                self.isAccessRestricted = camera.isAccessRestrictedAppleDevice
                self.status = .enumerating
                // 部分设备不会主动回调内容目录完成，这里做一次兜底读取
                self.ingest(camera.mediaFiles ?? [], device: camera)
            }
        }
    }

    /// 接上设备即自动连接第一台可用相机，免去手动确认
    private func scheduleAutoConnect(delay: TimeInterval = 0.8) {
        autoConnectWork?.cancel()
        guard activeDevice == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.activeDevice == nil else { return }
            guard let device = self.devices.compactMap({ $0 as? ICCameraDevice }).first else {
                self.status = .noDevice
                return
            }
            self.connect(device)
        }
        autoConnectWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func disconnect() {
        autoConnectWork?.cancel()
        autoConnectWork = nil
        activeDevice?.requestCloseSession(options: nil) { _ in }
        activeDevice?.delegate = nil
        activeDevice = nil
        clearLibrary()
        status = devices.isEmpty ? .noDevice : .noDevice
    }

    func reload() {
        guard let device = activeDevice else { return }
        clearLibrary()
        status = .enumerating
        ingest(device.mediaFiles ?? [], device: device)
    }

    /// 未连接设备时重新扫描；已连接则只是重读素材
    func rescan() {
        guard activeDevice == nil else {
            reload()
            return
        }
        devices = []
        status = .browsing
        browser.stop()
        browser.start()
        // 浏览器重启后不一定再回调「枚举完成」，兜底回落到未检测到设备
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self, self.activeDevice == nil, self.status == .browsing else { return }
            if self.devices.isEmpty {
                self.status = .noDevice
            } else {
                self.scheduleAutoConnect(delay: 0.2)
            }
        }
    }

    private func clearLibrary() {
        itemsByID.removeAll()
        mergedMovieIDs.removeAll()
        supersededIDs.removeAll()
        metaQueue.removeAll()
        thumbQueue.removeAll()
        geocodeQueue.removeAll()
        items = []
        metaResolved = 0
        metadataProgress = 0
    }

    // MARK: - 收录素材

    private func ingest(_ raws: [ICCameraItem], device: ICCameraDevice) {
        let deviceKey = device.uuidString ?? "device"
        var added = 0

        for raw in raws {
            guard let file = raw as? ICCameraFile else { continue }
            let folderName = file.parentFolder?.name ?? "DCIM"
            let item = MediaItem(file: file, folderName: folderName, deviceKey: deviceKey)
            if itemsByID[item.id] != nil { continue }
            if mergedMovieIDs.contains(item.id) { continue }
            itemsByID[item.id] = item
            item.recomputeKinds()
            metaQueue.append(item)
            added += 1
        }

        guard added > 0 else { return }
        dedupeAdjusted()
        scheduleRefresh()
        pumpMetadata()
    }

    private func scheduleRefresh() {
        refreshWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pairLivePhotos()
            self.dedupeAdjusted()
            self.rebuildItems()
        }
        refreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    // MARK: - 编辑副本去重

    /// iPhone 每次编辑照片都会另存 IMG_Exxxx（编辑版）并保留 IMG_xxxx（原件），
    /// 两者在 DCIM 中是独立文件，USB 读取时会各出现一次。
    /// 这里按「目录 + 类型 + 编号」识别成对关系，默认只保留编辑版。
    private func dedupeAdjusted() {
        var editedKeys: Set<String> = []
        for item in itemsByID.values {
            let stem = (item.name as NSString).deletingPathExtension.uppercased()
            guard stem.hasPrefix("IMG_E") else { continue }
            editedKeys.insert("\(item.folderName)|\(item.isMovie ? "v" : "i")|\(stem.dropFirst(5))")
        }
        var result: Set<String> = []
        if !editedKeys.isEmpty {
            for item in itemsByID.values {
                let stem = (item.name as NSString).deletingPathExtension.uppercased()
                guard stem.hasPrefix("IMG_"), !stem.hasPrefix("IMG_E") else { continue }
                let key = "\(item.folderName)|\(item.isMovie ? "v" : "i")|\(stem.dropFirst(4))"
                if editedKeys.contains(key) { result.insert(item.id) }
            }
        }
        supersededIDs = result
    }

    private func rebuildItems() {
        let keepOriginals = showOriginals
        items = itemsByID.values
            .filter { !mergedMovieIDs.contains($0.id) }
            .filter { keepOriginals || !supersededIDs.contains($0.id) }
            .sorted { $0.captureDate > $1.captureDate }
    }

    // MARK: - 实况照片配对

    private func pairLivePhotos() {
        let snapshot = itemsByID.values.filter { !mergedMovieIDs.contains($0.id) }
        var images: [MediaItem] = []
        var moviesByGroup: [String: MediaItem] = [:]
        var moviesByStem: [String: MediaItem] = [:]

        for item in snapshot {
            guard item.isMovie else {
                images.append(item)
                continue
            }
            if let group = item.file.groupUUID, moviesByGroup[group] == nil {
                moviesByGroup[group] = item
            }
            let key = "\(item.folderName)|\(Self.normalizedStem(item.name))"
            if moviesByStem[key] == nil { moviesByStem[key] = item }
        }
        guard !images.isEmpty, !moviesByStem.isEmpty else { return }

        var consumed: Set<String> = []
        for image in images {
            var match: MediaItem?
            if let group = image.file.groupUUID,
               let candidate = moviesByGroup[group],
               !consumed.contains(candidate.id) {
                match = candidate
            } else {
                let key = "\(image.folderName)|\(Self.normalizedStem(image.name))"
                if let candidate = moviesByStem[key], !consumed.contains(candidate.id) {
                    match = candidate
                }
            }
            guard let match else { continue }
            image.pairedMovieFile = match.file
            image.pairedMovieName = match.name
            consumed.insert(match.id)
            image.recomputeKinds()
        }

        if !consumed.isEmpty {
            mergedMovieIDs.formUnion(consumed)
        }
    }

    /// 实况照片被编辑后静态帧会变成 IMG_E1234.HEIC，而视频仍是 IMG_1234.MOV，
    /// 因此比对前需要把 IMG_E 归一化为 IMG_。
    private static func normalizedStem(_ name: String) -> String {
        var stem = (name as NSString).deletingPathExtension.uppercased()
        if stem.hasPrefix("IMG_E") {
            stem = "IMG_" + String(stem.dropFirst(5))
        }
        return stem
    }

    // MARK: - 元数据

    private func pumpMetadata() {
        while metaActive < metaMaxConcurrent, !metaQueue.isEmpty {
            let item = metaQueue.removeFirst()
            if metaCache.apply(to: item) {
                metaResolved += 1
                item.recomputeKinds()
                continue
            }
            metaActive += 1
            item.file.requestMetadataDictionary(options: nil) { [weak self] dict, _ in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.metaActive -= 1
                    self.metaResolved += 1
                    self.applyMetadata(dict, to: item)
                    self.pumpMetadata()
                    self.updateMetadataProgress()
                }
            }
        }
    }

    private func updateMetadataProgress() {
        let total = max(itemsByID.count, 1)
        metadataProgress = min(1.0, Double(metaResolved) / Double(total))
    }

    private func applyMetadata(_ dict: [AnyHashable: Any]?, to item: MediaItem) {
        var lat = item.gpsLatitude
        var lon = item.gpsLongitude
        var lens = item.lensModel

        if let dict {
            if let gps = dict["{GPS}"] as? [String: Any] {
                if let value = number(gps["Latitude"]) { lat = value }
                if let value = number(gps["Longitude"]) { lon = value }
                if let ref = gps["LatitudeRef"] as? String, ref.uppercased() == "S", let value = lat {
                    lat = -abs(value)
                }
                if let ref = gps["LongitudeRef"] as? String, ref.uppercased() == "W", let value = lon {
                    lon = -abs(value)
                }
            }
            if let apple = dict["{MakerApple}"] as? [String: Any], apple["17"] != nil {
                item.hasLivePhotoMarker = true
            }
            if let exif = dict["{Exif}"] as? [String: Any], let model = exif["LensModel"] as? String {
                lens = model
            }
            if lens == nil, let tiff = dict["{TIFF}"] as? [String: Any] {
                lens = tiff["Model"] as? String
            }
        }

        if let lat, let lon, abs(lat) < 0.0001, abs(lon) < 0.0001 {
            item.gpsLatitude = nil
            item.gpsLongitude = nil
        } else {
            item.gpsLatitude = lat
            item.gpsLongitude = lon
        }
        item.lensModel = lens
        metaCache.store(item)
        item.recomputeKinds()

        if item.hasLocation {
            requestLocationName(for: item)
        }
    }

    private func number(_ raw: Any?) -> Double? {
        if let value = raw as? Double { return value }
        if let value = raw as? NSNumber { return value.doubleValue }
        if let value = raw as? String { return Double(value) }
        return nil
    }

    // MARK: - 地点反查（按坐标聚类，避免逐张请求）

    private func clusterKey(lat: Double, lon: Double) -> String {
        String(format: "%.1f_%.1f", (lat * 10).rounded() / 10, (lon * 10).rounded() / 10)
    }

    private func requestLocationName(for item: MediaItem) {
        guard let lat = item.gpsLatitude, let lon = item.gpsLongitude else { return }
        let key = clusterKey(lat: lat, lon: lon)
        if let cached = locationCache[key] {
            item.cityName = cached
            return
        }
        if !geocodeQueue.contains(where: { $0.key == key }) {
            geocodeQueue.append((key, lat, lon))
        }
        runGeocode()
    }

    private func runGeocode() {
        guard !geocodeRunning, !geocodeQueue.isEmpty else { return }
        geocodeRunning = true
        let next = geocodeQueue.removeFirst()

        let location = CLLocation(latitude: next.lat, longitude: next.lon)
        geocoder.reverseGeocodeLocation(location) { [weak self] placemarks, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                var name: String?
                if let placemark = placemarks?.first {
                    let city = placemark.locality ?? placemark.subAdministrativeArea ?? placemark.administrativeArea
                    let country = placemark.country
                    if let city, let country, country != "中国" {
                        name = "\(city) · \(country)"
                    } else {
                        name = city ?? country
                    }
                }
                if let name {
                    self.locationCache[next.key] = name
                    for item in self.itemsByID.values {
                        guard let lat = item.gpsLatitude, let lon = item.gpsLongitude else { continue }
                        if self.clusterKey(lat: lat, lon: lon) == next.key {
                            item.cityName = name
                        }
                    }
                }
                self.geocodeRunning = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                    self.runGeocode()
                }
            }
        }
    }

    // MARK: - 缩略图

    func loadThumbnail(for item: MediaItem) {
        guard item.thumbnailState == .idle else { return }
        item.thumbnailState = .loading
        thumbQueue.append(item)
        pumpThumbnails()
    }

    private func pumpThumbnails() {
        while thumbActive < thumbMaxConcurrent, !thumbQueue.isEmpty {
            let item = thumbQueue.removeFirst()
            thumbActive += 1
            item.file.requestThumbnailData(options: nil) { [weak self] data, _ in
                let image: NSImage?
                if let data, let loaded = NSImage(data: data) {
                    image = loaded
                } else {
                    image = nil
                }
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.thumbActive -= 1
                    if let image {
                        item.thumbnail = image
                        item.thumbnailState = .loaded
                    } else {
                        item.thumbnailState = .failed
                    }
                    self.pumpThumbnails()
                }
            }
        }
    }
}

// MARK: - ICDeviceBrowserDelegate

extension CameraLibrary: ICDeviceBrowserDelegate {

    func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        NSLog("iMporter-DIAG didAdd %@ caps=%@", device.name ?? "?", device.capabilities.description)
        DispatchQueue.main.async {
            if !self.devices.contains(where: { $0 === device }) {
                self.devices.append(device)
            }
            if self.activeDevice == nil {
                self.status = .noDevice
                // 新设备接入即自动连接，无需手动确认
                self.scheduleAutoConnect()
            }
        }
    }

    func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        DispatchQueue.main.async {
            self.devices.removeAll { $0 === device }
            if let active = self.activeDevice, active === device {
                self.activeDevice = nil
                self.clearLibrary()
                self.status = .noDevice
                // 断开的是当前设备时，若还有其它设备则自动切过去
                self.scheduleAutoConnect(delay: 0.5)
            }
        }
    }

    func deviceBrowserDidEnumerateLocalDevices(_ browser: ICDeviceBrowser) {
        DispatchQueue.main.async {
            if self.activeDevice != nil { return }
            if self.devices.isEmpty {
                self.status = .noDevice
            } else {
                self.scheduleAutoConnect(delay: 0.2)
            }
        }
    }
}

// MARK: - 删除素材

enum DeleteError: LocalizedError {
    case noDevice
    case nothingSelected
    case deviceDidNotConfirm
    case deviceLocked
    case deviceRefused

    var errorDescription: String? {
        switch self {
        case .noDevice: return "没有已连接的设备"
        case .nothingSelected: return "没有选中任何素材"
        case .deviceDidNotConfirm: return "设备未返回删除确认，请重新连接 iPhone 后再试"
        case .deviceLocked: return "iPhone 处于锁定状态，请先在手机上解锁并保持亮屏，再执行删除"
        case .deviceRefused: return "iPhone 没有真正删除这些文件，请解锁手机后重试，或改用「图像捕捉」删除"
        }
    }
}

/// 一次删除的清单。除了用户选中的文件，还要带上同编号的连带文件
/// （实况照片的视频段、IMG_E 编辑副本），否则删了一个另一个仍留在设备上。
struct DeletePlan: Identifiable {
    let id = UUID()
    let itemIDs: Set<String>
    let files: [ICCameraItem]
    let labels: [String]
    var count: Int { files.count }
    var isEmpty: Bool { files.isEmpty }
}

extension CameraLibrary {

    /// 组键：目录 + 去掉 IMG_E 前缀的编号；同一张照片的原件/编辑版/实况视频共享同一键
    private func deleteGroupKey(_ item: MediaItem) -> String {
        var stem = (item.name as NSString).deletingPathExtension.uppercased()
        if stem.hasPrefix("IMG_E") {
            stem = String(stem.dropFirst(5))
        } else if stem.hasPrefix("IMG_") {
            stem = String(stem.dropFirst(4))
        }
        return "\(item.folderName)|\(stem)"
    }

    func makeDeletePlan(for selection: [MediaItem]) -> DeletePlan {
        let keys = Set(selection.map { deleteGroupKey($0) })
        var ids: Set<String> = []
        var files: [ICCameraItem] = []
        var labels: [String] = []

        let candidates = Array(itemsByID.values)
            .filter { keys.contains(deleteGroupKey($0)) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        for item in candidates {
            guard ids.insert(item.id).inserted else { continue }
            files.append(item.file)
            labels.append(item.name)
        }

        // 兜底：设备枚举不全时，至少把用户直接选中的文件带上
        for item in selection where !ids.contains(item.id) {
            ids.insert(item.id)
            files.append(item.file)
            labels.append(item.name)
        }

        return DeletePlan(itemIDs: ids, files: files, labels: labels)
    }

    func delete(_ plan: DeletePlan, completion: @escaping (Result<Int, Error>) -> Void) {
    guard let device = activeDevice else { completion(.failure(DeleteError.noDevice)); return }
    guard !plan.files.isEmpty else { completion(.failure(DeleteError.nothingSelected)); return }
    guard !isDeleting else { return }

    // iPhone 锁屏时 ImageCaptureCore 会静默丢弃删除请求，必须提前拦下
    if device.isLocked {
        deleteError = DeleteError.deviceLocked.errorDescription
        completion(.failure(DeleteError.deviceLocked))
        return
    }

    isDeleting = true; deleteError = nil
    pendingDeleteIDs = plan.itemIDs
    pendingDeleteCompletion = completion
    deleteWatchdog?.cancel()

    let watchdog = DispatchWorkItem {
        guard self.isDeleting else { return }
        self.deleteWatchdog = nil
        self.failDelete(DeleteError.deviceDidNotConfirm)
    }
    deleteWatchdog = watchdog
    DispatchQueue.main.asyncAfter(deadline: .now() + 25, execute: watchdog)

    // 逐项结果 API。iOS 上可能回调成功但文件仍在，统一交给 verifyDeletion 回读校验
    var failedReasons: [String] = []
    _ = device.requestDeleteFiles(plan.files, deleteFailed: { errs in
        for (k, v) in errs {
            failedReasons.append("\(k.rawValue) -> \(v.name ?? "?")")
        }
        NSLog("iMporter-DIAG deleteFailed %@", errs.description)
    }, completion: { results, error in
        DispatchQueue.main.async(execute: DispatchWorkItem {
            guard self.isDeleting else { return }
            if let error { self.failDelete(error); return }
            if !failedReasons.isEmpty {
                let head = failedReasons.prefix(2).joined(separator: "；")
                self.deleteError = "iPhone 拒绝删除（\(head)）。该文件在设备端为只读或受保护。"
                self.failDelete(DeleteError.deviceRefused)
                return
            }
            let succeeded = Set((results[ICDeleteResult.successful] ?? []).compactMap { $0.name })
            guard !succeeded.isEmpty else {
                self.failDelete(DeleteError.deviceRefused)
                return
            }
            self.verifyDeletion(claimedNames: succeeded)
        })
    })
}

/// 统一失败出口：幂等，保证回调只触发一次
private func failDelete(_ error: any Error) {
    guard isDeleting else { return }
    deleteWatchdog?.cancel(); deleteWatchdog = nil
    isDeleting = false
    let callback = pendingDeleteCompletion
    pendingDeleteCompletion = nil; pendingDeleteIDs = []
    deleteError = "删除失败：\(error.localizedDescription)"
    callback?(.failure(error))
}

/// 删除后回读设备目录：只有文件真的消失才从列表移除，杜绝「回调成功但 iOS 没删」的假成功
private func verifyDeletion(claimedNames: Set<String>) {
    deleteWatchdog?.cancel(); deleteWatchdog = nil
    guard let device = activeDevice else { failDelete(DeleteError.noDevice); return }

    // 关键：ICCameraDevice 在删除回调后会把对象从 mediaFiles 缓存里摘掉，
    // "列表里看不到" 无法证明设备端真的删了。这里改为直接向设备请求读取文件字节：
    // 对象已不存在 → PTP 返回错误；对象仍在 → 能读到数据。
    let targets = pendingDeleteFiles.compactMap { $0 as? ICCameraFile }
    if targets.isEmpty { failDelete(DeleteError.deviceDidNotConfirm); return }

    self.verifyRemaining = []
    self.verifyPendingCount = targets.count
    self.verifyFinished = false

    func settle(name: String?, stillThere: Bool) {
        if stillThere, let name { self.verifyRemaining.insert(name) }
        self.verifyPendingCount -= 1
        guard self.verifyPendingCount <= 0, !self.verifyFinished else { return }
        self.verifyFinished = true
        self.finishVerify(claimedNames: claimedNames, remaining: self.verifyRemaining)
    }

    let probe = ReadProbeHolder()
    probe.handler = { name, stillThere in
        DispatchQueue.main.async { settle(name: name, stillThere: stillThere) }
    }
    self.readProbes.append(probe)
    for f in targets {
        _ = device.requestReadData(from: f, atOffset: 0, length: 16,
                                   readDelegate: probe,
                                   didReadDataSelector: #selector(ReadProbeHolder.didReadData(_:fromFile:error:contextInfo:)),
                                   contextInfo: nil)
    }

    // 设备无响应兜底：2.5s 内结果不全 → 判为未确认，绝不乐观放行
    DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
        guard !self.verifyFinished else { return }
        self.verifyFinished = true
        self.finishVerify(claimedNames: claimedNames, remaining: self.verifyRemaining, timedOut: self.verifyPendingCount > 0)
    }
}

private func finishVerify(claimedNames: Set<String>, remaining: Set<String>, timedOut: Bool = false) {
    guard isDeleting else { return }
    deleteWatchdog?.cancel(); deleteWatchdog = nil
    isDeleting = false
    pendingDeleteFiles = []
    readProbes = []
    let callback = pendingDeleteCompletion
    pendingDeleteCompletion = nil; pendingDeleteIDs = []

    if timedOut {
        self.deleteError = "删除结果无法确认：iPhone 未回应读取校验，请解锁手机保持亮屏后重试（或在「图像捕捉」中删除）。"
        callback?(.failure(DeleteError.deviceDidNotConfirm))
        return
    }
    if !remaining.isEmpty {
        let sample = remaining.sorted().prefix(3).joined(separator: "、")
        self.deleteError = "iPhone 实际未删除 \(remaining.count) 项（\(sample) 仍能读到）。iOS 已拒绝本次删除，请解锁手机保持亮屏后重试，或改用「图像捕捉」删除。"
        callback?(.failure(DeleteError.deviceRefused))
        return
    }
    let idsToPurge = Set(self.itemsByID.values.filter { claimedNames.contains($0.name) }.map { $0.id })
    self.purgeDeleted(ids: idsToPurge)
    callback?(.success(idsToPurge.count))
}

func clearDeleteError() {
        deleteError = nil
    }

    /// 设备确认删除后，把对应素材从内存里摘掉，并同步清理各类队列
    func purgeDeleted(ids: Set<String>) {
        for id in ids {
            itemsByID.removeValue(forKey: id)
        }
        mergedMovieIDs.subtract(ids)
        supersededIDs.subtract(ids)
        metaQueue.removeAll { ids.contains($0.id) }
        thumbQueue.removeAll { ids.contains($0.id) }
        lastDeletedCount = ids.count
        rebuildItems()
    }

}

// MARK: - ICCameraDeviceDelegate

extension CameraLibrary: ICCameraDeviceDelegate {

    func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {
        DispatchQueue.main.async {
            self.ingest(items, device: camera)
        }
    }

    func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {
        DispatchQueue.main.async {
            let removedNames = Set(items.compactMap { $0.name })
            self.itemsByID = self.itemsByID.filter { !removedNames.contains($0.value.name) }
            self.rebuildItems()
        }
    }

    func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: (any Error)?) {}

    func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: (any Error)?) {}

    func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}

    func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}

    func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}

    func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {
        DispatchQueue.main.async { self.isAccessRestricted = false }
    }

    func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {
        DispatchQueue.main.async { self.isAccessRestricted = true }
    }

    func cameraDevice(_ camera: ICCameraDevice, didCompleteDeleteFilesWithError error: (any Error)?) {
        DispatchQueue.main.async(execute: DispatchWorkItem {
            guard self.isDeleting else { return }
            if let error { self.failDelete(error); return }
            // 老式回调不返回逐项结果，只能用待删文件名回读校验，绝不直接信任
            let names = Set(self.pendingDeleteIDs.compactMap { self.itemsByID[$0]?.name })
            self.verifyDeletion(claimedNames: names)
        })
    }
    func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {
        DispatchQueue.main.async {
            self.ingest(device.mediaFiles ?? [], device: device)
            self.isAccessRestricted = device.isAccessRestrictedAppleDevice
            self.status = .ready
            self.scheduleRefresh()
        }
    }
}

// MARK: - ICDeviceDelegate

extension CameraLibrary {

    func device(_ device: ICDevice, didOpenSessionWithError error: (any Error)?) {
        if let cam = device as? ICCameraDevice {
            NSLog("iMporter-DIAG sessionOpen err=%@ locked=%d caps=%@ files=%d",
                  error?.localizedDescription ?? "nil", cam.isLocked ? 1 : 0,
                  cam.capabilities.description, cam.mediaFiles?.count ?? -1)
        }
        DispatchQueue.main.async {
            if let error {
                self.status = .failed("会话打开失败：\(error.localizedDescription)")
            } else {
                self.status = .enumerating
            }
        }
    }

    func device(_ device: ICDevice, didCloseSessionWithError error: (any Error)?) {}

    func deviceDidBecomeReady(_ device: ICDevice) {
        DispatchQueue.main.async {
            guard let camera = device as? ICCameraDevice else { return }
            self.ingest(camera.mediaFiles ?? [], device: camera)
            if self.status != .ready {
                self.status = self.itemsByID.isEmpty ? .enumerating : .ready
            }
        }
    }

    func didRemove(_ device: ICDevice) {
        DispatchQueue.main.async {
            self.devices.removeAll { $0 === device }
        }
    }

    func device(_ device: ICDevice, didEjectWithError error: (any Error)?) {}
}




// MARK: - 元数据缓存（避免每次连接重复拉取）

final class MetadataStore {

    private var map: [String: [String: Any]] = [:]
    private var dirty = false
    private var saveScheduled = false
    private let url: URL

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        let dir = base.appendingPathComponent("PhotoFlow", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.url = dir.appendingPathComponent("meta-cache.json")
        if let data = try? Data(contentsOf: url),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] {
            map = obj
        }
    }

    private func key(for item: MediaItem) -> String {
        "\(item.name)|\(item.fileSize)"
    }

    /// 命中缓存则直接回填并返回 true，跳过 PTP 往返。
    func apply(to item: MediaItem) -> Bool {
        guard let entry = map[key(for: item)] else { return false }
        // 旧版缓存没有实况标记字段，视为未命中，重新分析一次以补齐
        guard let live = entry["live"] as? Int else { return false }
        item.hasLivePhotoMarker = live != 0
        if let lens = entry["lens"] as? String, !lens.isEmpty {
            item.lensModel = lens
        }
        if let lat = entry["lat"] as? Double, let lon = entry["lon"] as? Double {
            item.gpsLatitude = lat
            item.gpsLongitude = lon
        }
        return true
    }

    func store(_ item: MediaItem) {
        var entry: [String: Any] = [:]
        entry["live"] = item.hasLivePhotoMarker ? 1 : 0
        if let lens = item.lensModel, !lens.isEmpty { entry["lens"] = lens }
        if let lat = item.gpsLatitude, let lon = item.gpsLongitude {
            entry["lat"] = lat
            entry["lon"] = lon
        }
        map[key(for: item)] = entry
        dirty = true
        scheduleSave()
    }

    private func scheduleSave() {
        guard !saveScheduled else { return }
        saveScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self else { return }
            self.saveScheduled = false
            guard self.dirty else { return }
            self.dirty = false
            if let data = try? JSONSerialization.data(withJSONObject: self.map) {
                try? data.write(to: self.url)
            }
        }
    }
}

/// 读取探测回调桥接：删除后向设备真实读取文件字节，用于证明对象是否真的消失
final class ReadProbeHolder: NSObject {
    var handler: ((String, Bool) -> Void)?
    @objc func didReadData(_ data: Data?, fromFile file: ICCameraFile, error: Error?, contextInfo: UnsafeMutableRawPointer?) {
        let stillThere = (error == nil) && ((data?.isEmpty == false))
        handler?(file.name ?? "", stillThere)
    }
}
