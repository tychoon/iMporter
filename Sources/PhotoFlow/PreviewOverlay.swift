import AVKit
import AppKit
import Combine
import Foundation
import ImageCaptureCore
import ImageIO
import SwiftUI

// MARK: - 预览取图

/// 从 iPhone（PTP 会话）分块读取全尺寸文件到临时缓存，再交给 AppKit / AVKit 渲染。
/// 缩略图只有几百像素，放大后会糊，因此预览必须重新拉原图。
final class PreviewLoader: ObservableObject {

    enum Phase {
        case empty
        case image(NSImage)
        case animated(URL)
        case video(URL)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .empty
    @Published private(set) var progress: Double = 0
    @Published private(set) var isLoading = false

    private static let chunkSize = 4 * 1024 * 1024

    private static let cacheDirectory: URL = {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PhotoFlowPreview", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private var token = 0
    private var target: URL?
    private var writer: FileHandle?

    deinit {
        writer?.closeFile()
    }

    // MARK: 对外

    func load(_ item: MediaItem) {
        start(file: item.file, displayName: item.name, treatAsVideo: item.isMovie, treatAsAnimated: item.isAnimated)
    }

    func loadLiveVideo(_ item: MediaItem) {
        guard let movie = item.pairedMovieFile else { return }
        start(file: movie, displayName: item.pairedMovieName ?? item.name, treatAsVideo: true, treatAsAnimated: false)
    }

    /// 实况照片回到静态主图（不取配对视频）
    func loadStill(_ item: MediaItem) {
        guard !item.isMovie else { return }
        start(file: item.file, displayName: item.name, treatAsVideo: false, treatAsAnimated: false)
    }

    func reset() {
        token &+= 1
        writer?.closeFile()
        writer = nil
        if let target {
            try? FileManager.default.removeItem(at: target)
        }
        target = nil
        phase = .empty
        progress = 0
        isLoading = false
    }

    // MARK: 读取

    private func start(file: ICCameraFile, displayName: String, treatAsVideo: Bool, treatAsAnimated: Bool) {
        token &+= 1
        let myToken = token

        writer?.closeFile()
        writer = nil
        if let target {
            try? FileManager.default.removeItem(at: target)
        }
        target = nil

        phase = .empty
        progress = 0
        isLoading = true

        let url = Self.cacheDirectory
            .appendingPathComponent("\(myToken)-\(Self.sanitize(displayName))")
        guard FileManager.default.createFile(atPath: url.path, contents: nil),
              let handle = FileHandle(forWritingAtPath: url.path) else {
            isLoading = false
            phase = .failed("无法创建预览缓存文件")
            return
        }

        target = url
        writer = handle

        read(file: file,
             handle: handle,
             offset: 0,
             total: Int64(file.fileSize),
             token: myToken,
             url: url,
             treatAsVideo: treatAsVideo, treatAsAnimated: treatAsAnimated)
    }

    private func read(file: ICCameraFile,
                      handle: FileHandle,
                      offset: Int64,
                      total: Int64,
                      token myToken: Int,
                      url: URL,
                      treatAsVideo: Bool,
                      treatAsAnimated: Bool) {

        if total > 0, offset >= total {
            finish(handle: handle, url: url, token: myToken, treatAsVideo: treatAsVideo, treatAsAnimated: treatAsAnimated)
            return
        }

        let length: Int64 = total > 0
            ? min(Int64(Self.chunkSize), total - offset)
            : Int64(Self.chunkSize)

        file.requestReadData(atOffset: offset, length: length) { [weak self] data, error in
            DispatchQueue.main.async {
                guard let self else { return }
                guard self.token == myToken else {
                    handle.closeFile()
                    try? FileManager.default.removeItem(at: url)
                    return
                }
                if let error {
                    handle.closeFile()
                    self.fail(error.localizedDescription, token: myToken, url: url)
                    return
                }
                guard let data, !data.isEmpty else {
                    // 设备不再返回数据，按读完处理
                    self.finish(handle: handle, url: url, token: myToken, treatAsVideo: treatAsVideo, treatAsAnimated: treatAsAnimated)
                    return
                }

                handle.write(data)
                let written = offset + Int64(data.count)
                if total > 0 {
                    self.progress = min(1, Double(written) / Double(total))
                }
                self.read(file: file,
                          handle: handle,
                          offset: written,
                          total: total,
                          token: myToken,
                          url: url,
                          treatAsVideo: treatAsVideo, treatAsAnimated: treatAsAnimated)
            }
        }
    }

    private func finish(handle: FileHandle, url: URL, token myToken: Int, treatAsVideo: Bool, treatAsAnimated: Bool) {
        handle.closeFile()
        guard myToken == token else { return }
        writer = nil
        isLoading = false
        progress = 1

        if treatAsVideo {
            phase = .video(url)
            return
        }

        // 动图：静态解码只会保留第一帧，交给自绘 GIFPlayerView 按帧时长播放
        if treatAsAnimated, Self.frameCount(url) > 1 {
            phase = .animated(url)
            return
        }

        // 优先用 ImageIO：能按 EXIF 方向摆正，且对大图做降采样，避免全景图吃满内存
        if let cgImage = Self.decode(url) {
            phase = .image(NSImage(cgImage: cgImage,
                                   size: NSSize(width: cgImage.width, height: cgImage.height)))
        } else if let image = NSImage(contentsOf: url), image.size.width > 1 {
            phase = .image(image)
        } else {
            phase = .failed("该文件无法解码为图像")
        }
    }

    private func fail(_ message: String, token myToken: Int, url: URL) {
        guard myToken == token else { return }
        writer = nil
        isLoading = false
        phase = .failed("读取失败：\(message)")
        try? FileManager.default.removeItem(at: url)
        if target == url { target = nil }
    }

    private static func frameCount(_ url: URL) -> Int {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return 0 }
        return CGImageSourceGetCount(source)
    }

    private static func decode(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(source) > 0 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 4096,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func sanitize(_ name: String) -> String {
        let allowed = CharacterSet(charactersIn:
            "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        let scalars = name.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let cleaned = String(scalars)
        return cleaned.isEmpty ? "preview" : cleaned
    }
}

// MARK: - 键盘路由

/// 本地键盘监视：空格开关预览，预览态下 Esc / ← → 生效。
/// 正在文本输入或带修饰键时放行，避免抢走搜索框的空格。
final class PreviewKeyMonitor: ObservableObject {

    enum Action {
        case toggle
        case dismiss
        case previous
        case next
        case deleteSelection
    }

    @Published var action: Action?

    var isPreviewActive = false

    private var monitor: Any?

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }

            // ⌘⌫ / ⌘Delete：删除选中素材（要先于下方的修饰键放行判断处理）
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if event.keyCode == 51, flags.contains(.command), !flags.contains(.control), !flags.contains(.option) {
                self.action = .deleteSelection
                return nil
            }

            if !event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
                return event
            }
            if let window = NSApp.keyWindow,
               let responder = window.firstResponder,
               responder is NSTextView {
                // 焦点在搜索框：只有确实在输入内容时才把空格让给它。
                // 搜索框为空说明用户没有打字意图，空格应还原成预览，同时主动交出焦点。
                let isTyping = !((responder as? NSTextView)?.string.isEmpty ?? true)
                if event.keyCode == 49, !isTyping {
                    window.makeFirstResponder(nil)
                } else {
                    return event
                }
            }

            switch event.keyCode {
            case 49: // space
                if event.isARepeat { return nil }
                self.action = .toggle
                return nil
            case 53: // esc
                guard self.isPreviewActive else { return event }
                self.action = .dismiss
                return nil
            case 123: // ←
                guard self.isPreviewActive else { return event }
                self.action = .previous
                return nil
            case 124: // →
                guard self.isPreviewActive else { return event }
                self.action = .next
                return nil
            default:
                return event
            }
        }
    }

    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
    }
}

// MARK: - 动图播放

/// SwiftUI 的 Image(nsImage:) 只画第一帧，这里自己按 GIF 的帧时长逐帧切换 layer.contents，
/// 不依赖 NSImageView 的动画机制。
struct AnimatedPreviewImage: NSViewRepresentable {

    let url: URL

    func makeNSView(context: Context) -> GIFPlayerView {
        GIFPlayerView(frames: Self.load(url))
    }

    func updateNSView(_ view: GIFPlayerView, context: Context) {
        guard context.coordinator.loadedURL != url else { return }
        context.coordinator.loadedURL = url
        view.replace(with: Self.load(url))
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(loadedURL: url)
    }

    final class Coordinator {
        var loadedURL: URL?
        init(loadedURL: URL?) { self.loadedURL = loadedURL }
    }

    /// 逐帧解码：先用 ImageIO 限制最长边，避免大尺寸 GIF 把内存吃满。
    static func load(_ url: URL) -> [GIFPlayerView.Frame] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return [] }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { return [] }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 4096,
            kCGImageSourceShouldCacheImmediately: true
        ]

        var frames: [GIFPlayerView.Frame] = []
        frames.reserveCapacity(count)
        for index in 0..<count {
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else {
                continue
            }
            frames.append(GIFPlayerView.Frame(image: image, duration: Self.duration(source, index)))
        }
        return frames
    }

    private static func duration(_ source: CGImageSource, _ index: Int) -> TimeInterval {
        let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let gif = props?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let delay = (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
            ?? (gif?[kCGImagePropertyGIFDelayTime] as? Double)
            ?? 0.1
        // 浏览器与预览工具普遍把过短的帧时长抬到 0.1 秒，否则等效于瞬间跳过
        return delay < 0.011 ? 0.1 : delay
    }
}

/// 最小可用的动图播放视图：CALayer + 定时器按帧延时换图。
final class GIFPlayerView: NSView {

    struct Frame {
        let image: CGImage
        let duration: TimeInterval
    }

    private(set) var frames: [Frame] = []
    private var index = 0
    private var timer: Timer?

    init(frames: [Frame]) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.contentsGravity = .resizeAspect
        layer?.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        replace(with: frames)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { timer?.invalidate() }

    /// 鼠标事件穿透给上层 SwiftUI 手势（双击缩放），视图本身不参与交互
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func replace(with frames: [Frame]) {
        self.frames = frames
        index = 0
        layer?.contents = frames.first?.image
        restart()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            stop()
        } else {
            restart()
        }
    }

    private func restart() {
        stop()
        guard window != nil, frames.count > 1 else { return }
        schedule(after: frames[0].duration)
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func schedule(after delay: TimeInterval) {
        let timer = Timer(timeInterval: max(0.011, delay), repeats: false) { [weak self] _ in
            self?.advance()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func advance() {
        guard !frames.isEmpty else { return }
        index = (index + 1) % frames.count
        layer?.contents = frames[index].image
        schedule(after: frames[index].duration)
    }
}

// MARK: - 预览浮层

struct QuickLookOverlay: View {

    let item: MediaItem
    @ObservedObject var loader: PreviewLoader
    @ObservedObject private var ledger = ImportLedger.shared
    let canGoPrevious: Bool
    let canGoNext: Bool
    let canPlayLive: Bool
    let isFullScreen: Bool
    let onClose: () -> Void
    let onPrevious: () -> Void
    let onNext: () -> Void
    let onPlayLive: () -> Void
    let onShowStill: () -> Void
    let onToggleFullScreen: () -> Void

    @State private var scale: CGFloat = 1
    @State private var showsLive = false

    // MARK: 导航/关闭按钮的鼠标显隐
    /// 默认隐藏，鼠标一移动就淡入，停止移动满 1 秒后重新淡出
    @State private var controlsVisible = false
    /// 鼠标停在按钮上时暂停自动隐藏（避免正要点击时按钮消失）
    @State private var controlsHoverCount = 0
    @State private var lastPointerMove = Date.distantPast
    @State private var lastPointerPoint: CGPoint?

    private let controlsIdleInterval: TimeInterval = 1.0
    private static let controlsHeartbeat = Timer
        .publish(every: 0.2, on: .main, in: .common)
        .autoconnect()

    var body: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea()
            Color.black.opacity(0.62)
                .ignoresSafeArea()
                .onTapGesture { }

            VStack(spacing: 0) {
                headerBar
                Divider().opacity(0.12)
                HStack(spacing: 0) {
                    navButton(previous: true)
                    content
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    navButton(previous: false)
                }
                Divider().opacity(0.12)
                footerBar
            }
        }
        .onContinuousHover { phase in
            switch phase {
            case .active(let point):
                let previous = lastPointerPoint ?? point
                lastPointerPoint = point
                if abs(point.x - previous.x) > 0.5 || abs(point.y - previous.y) > 0.5 {
                    revealControls()
                }
            case .ended:
                lastPointerPoint = nil
            }
        }
        .onReceive(Self.controlsHeartbeat) { now in
            guard controlsVisible, controlsHoverCount == 0 else { return }
            guard now.timeIntervalSince(lastPointerMove) >= controlsIdleInterval else { return }
            withAnimation(.easeInOut(duration: 0.28)) {
                controlsVisible = false
            }
        }
        .onChange(of: item.id) { _, _ in
            scale = 1
            showsLive = false
            revealControls()
        }
        .task(id: item.id) {
            // 实况照片进预览即自动播放动态段（与 GIF 一致），不用先点底栏按钮
            guard canPlayLive else { return }
            try? await Task.sleep(nanoseconds: 160_000_000)
            guard !Task.isCancelled else { return }
            showsLive = true
            onPlayLive()
        }
    }

    // MARK: 按钮显隐

    private func revealControls() {
        lastPointerMove = Date()
        guard !controlsVisible else { return }
        withAnimation(.easeOut(duration: 0.18)) {
            controlsVisible = true
        }
    }

    private func updateControlsHover(_ inside: Bool) {
        if inside {
            controlsHoverCount += 1
        } else {
            controlsHoverCount = max(0, controlsHoverCount - 1)
            lastPointerMove = Date()
        }
    }

    // MARK: 顶栏

    private var headerBar: some View {
        HStack(spacing: 10) {
            Image(systemName: item.primaryKind.symbolName)
                .font(.system(size: 12, weight: .medium))
            Text(item.name)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.middle)
            Text(item.primaryKind.rawValue)
                .font(.system(size: 10, weight: .medium))
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.white.opacity(0.16)))
            Spacer()
            Button(action: onToggleFullScreen) {
                Image(systemName: isFullScreen
                      ? "arrow.down.right.and.arrow.up.left"
                      : "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 26))
                    .foregroundStyle(.white.opacity(0.9))
                    .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isFullScreen ? "退出全屏" : "全屏预览")
            .onHover { updateControlsHover($0) }
            .opacity(controlsVisible ? 1 : 0)
            .allowsHitTesting(controlsVisible)
            .animation(.easeInOut(duration: 0.2), value: controlsVisible)
            Button(action: onClose) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(.white.opacity(0.9))
                    .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("关闭预览（空格）")
            .onHover { updateControlsHover($0) }
            .opacity(controlsVisible ? 1 : 0)
            .allowsHitTesting(controlsVisible)
            .animation(.easeInOut(duration: 0.2), value: controlsVisible)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    // MARK: 内容

    @ViewBuilder
    private var content: some View {
        switch loader.phase {
        case .image(let image):
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .scaleEffect(scale)
                .padding(20)
                .gesture(
                    MagnificationGesture()
                        .onChanged { value in
                            scale = min(max(value, 1), 6)
                        }
                )
                .onTapGesture(count: 2) {
                    withAnimation(.easeOut(duration: 0.15)) {
                        scale = scale > 1 ? 1 : 2.2
                    }
                }

        case .animated(let url):
            AnimatedPreviewImage(url: url)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .scaleEffect(scale)
                .padding(20)
                .gesture(
                    MagnificationGesture()
                        .onChanged { value in
                            scale = min(max(value, 1), 6)
                        }
                )
                .onTapGesture(count: 2) {
                    withAnimation(.easeOut(duration: 0.15)) {
                        scale = scale > 1 ? 1 : 2.2
                    }
                }

        case .video(let url):
            QuickLookVideoPlayer(url: url)
                .id(url)
                .padding(20)

        case .failed(let message):
            VStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 30))
                Text(message)
                    .font(.system(size: 12))
            }
            .foregroundStyle(.white.opacity(0.85))

        case .empty:
            VStack(spacing: 12) {
                ProgressView(value: loader.progress)
                    .progressViewStyle(.linear)
                    .frame(width: 220)
                    .tint(.white)
                Text(loader.progress > 0
                     ? "正在从 iPhone 读取 \(Int(loader.progress * 100))%"
                     : "正在从 iPhone 读取…")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.72))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func navButton(previous: Bool) -> some View {
        let enabled = previous ? canGoPrevious : canGoNext
        return Button {
            previous ? onPrevious() : onNext()
        } label: {
            Image(systemName: previous ? "chevron.left.circle.fill" : "chevron.right.circle.fill")
                .font(.system(size: 44))
                .foregroundStyle(.white.opacity(enabled ? 0.82 : 0.18))
                .shadow(color: .black.opacity(0.4), radius: 6, y: 1)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .onHover { updateControlsHover($0) }
        .opacity(controlsVisible ? 1 : 0)
        .allowsHitTesting(controlsVisible)
        .animation(.easeInOut(duration: 0.2), value: controlsVisible)
        .frame(width: 78)
        .contentShape(Rectangle())
        .padding(.vertical, 8)
    }

    // MARK: 底栏

    private var footerBar: some View {
        HStack(spacing: 14) {
            if item.pixelWidth > 0, item.pixelHeight > 0 {
                Text("\(item.pixelWidth) × \(item.pixelHeight)")
            }
            if let duration = item.formattedDuration {
                Text(duration)
            }
            Text(item.formattedSize)
            if ledger.contains(item.id) {
                Label("已导入", systemImage: "arrow.down.circle.fill")
                    .labelStyle(.titleAndIcon)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Color.accentColor.opacity(0.85), in: Capsule())
            }
            Text(item.captureDate.formatted(date: .numeric, time: .shortened))
            if item.hasLocation {
                Label(item.locationLabel, systemImage: "mappin.and.ellipse")
                    .labelStyle(.titleAndIcon)
            }

            Spacer()

            if canPlayLive {
                Button {
                    if showsLive {
                        showsLive = false
                        onShowStill()
                    } else {
                        showsLive = true
                        onPlayLive()
                    }
                } label: {
                    Label(showsLive ? "查看静态图" : "播放实况",
                          systemImage: showsLive ? "photo" : "livephoto.play")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.plain)
            } else if item.isLivePhoto {
                Label("实况视频未随 USB 提供", systemImage: "exclamationmark.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.6))
            }

            Text("空格 关闭 · ← → 切换 · 移动鼠标显示按钮")
                .foregroundStyle(.white.opacity(0.5))
        }
        .font(.system(size: 11))
        .foregroundStyle(.white.opacity(0.78))
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

// MARK: - 视频播放

private struct QuickLookVideoPlayer: View {

    let url: URL
    @State private var player: AVPlayer

    init(url: URL) {
        self.url = url
        let created = AVPlayer(url: url)
        created.isMuted = true
        _player = State(initialValue: created)
    }

    var body: some View {
        VideoPlayer(player: player)
            .onAppear { player.play() }
            .onDisappear { player.pause() }
            .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime,
                                                           object: player.currentItem)) { _ in
                player.seek(to: .zero)
                player.play()
            }
    }
}

// MARK: - 静音循环视频（详情栏/预览用，不带系统控件）

/// 右栏尺寸很小，用 AVPlayerLayer 直出无控件画面，播完自动回到开头，效果等同 GIF。
struct LoopVideoView: NSViewRepresentable {

    let url: URL

    func makeNSView(context: Context) -> LoopVideoNSView {
        let view = LoopVideoNSView()
        view.play(url: url)
        return view
    }

    func updateNSView(_ view: LoopVideoNSView, context: Context) {
        view.play(url: url)
    }
}

final class LoopVideoNSView: NSView {

    private let playerLayer = AVPlayerLayer()
    private var player: AVPlayer?
    private var currentURL: URL?
    private var loopObserver: NSObjectProtocol?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = NSColor.clear.cgColor
        layer?.addSublayer(playerLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        if let loopObserver {
            NotificationCenter.default.removeObserver(loopObserver)
        }
        player?.pause()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }

    func play(url: URL) {
        guard currentURL != url else { return }
        currentURL = url
        stop()
        let newPlayer = AVPlayer(url: url)
        newPlayer.isMuted = true
        player = newPlayer
        playerLayer.player = newPlayer
        loopObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: newPlayer.currentItem,
            queue: .main
        ) { [weak newPlayer] _ in
            newPlayer?.seek(to: .zero)
            newPlayer?.play()
        }
        newPlayer.play()
    }

    private func stop() {
        if let loopObserver {
            NotificationCenter.default.removeObserver(loopObserver)
            self.loopObserver = nil
        }
        player?.pause()
        player = nil
        playerLayer.player = nil
    }
}
