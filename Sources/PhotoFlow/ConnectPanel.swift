import AppKit
import ImageCaptureCore
import SwiftUI

/// 未连接设备时的小尺寸连接面板。
/// 设计取向：单列居中、强对比留白、只留一个主动作，避免任何多余装饰。
struct ConnectPanel: View {

    let status: LibraryStatus
    let devices: [ICDevice]
    let isAccessRestricted: Bool
    var onRescan: () -> Void
    var onConnect: (ICDevice) -> Void

    @State private var revealed = false
    @State private var hoveringPrimary = false

    private var isSearching: Bool {
        if case .browsing = status { return true }
        if case .opening = status { return true }
        return false
    }

    private var statusText: String {
        if case .opening = status { return status.message }
        if devices.isEmpty { return isSearching ? "正在检测设备…" : "未检测到 iPhone" }
        return "已检测到 \(devices.count) 台设备"
    }

    var body: some View {
        ZStack {
            backdrop

            VStack(spacing: 0) {
                Spacer(minLength: 0)
                deviceGlyph
                    .padding(.bottom, 28)
                titleBlock
                actionBlock
                    .padding(.top, 26)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 30)
            .padding(.top, 34)
            .padding(.bottom, 26)
            .opacity(revealed ? 1 : 0)
            .offset(y: revealed ? 0 : 6)

            VStack {
                Spacer()
                HStack {
                    Spacer()
                    Text("v1.18")
                        .font(.system(size: 9, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.22))
                }
                .padding(.trailing, 14)
                .padding(.bottom, 10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .onAppear {
            withAnimation(.easeOut(duration: 0.45)) { revealed = true }
        }
    }

    // MARK: - 背景

    private var backdrop: some View {
        ZStack {
            LinearGradient(
                stops: [
                    .init(color: Color(white: 0.155), location: 0),
                    .init(color: Color(white: 0.075), location: 1)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            RadialGradient(
                colors: [Color.accentColor.opacity(0.26), .clear],
                center: UnitPoint(x: 0.5, y: 0.42),
                startRadius: 0,
                endRadius: 210
            )

            RadialGradient(
                colors: [Color.white.opacity(0.05), .clear],
                center: UnitPoint(x: 0.18, y: 1.0),
                startRadius: 0,
                endRadius: 220
            )
        }
    }

    // MARK: - 图标

    private var deviceGlyph: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 30, style: .continuous)
                .fill(Color.accentColor.opacity(0.30))
                .frame(width: 104, height: 104)
                .blur(radius: 26)

            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color.white.opacity(0.20), Color.white.opacity(0.07)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.34), Color.white.opacity(0.06)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.8
                        )
                }
                .frame(width: 84, height: 84)
                .shadow(color: .black.opacity(0.30), radius: 14, y: 8)

            Image(systemName: "iphone.gen3")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(.white.opacity(0.92))
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: isSearching ? "dot.radiowaves.left.and.right" : "bolt.horizontal")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.75))
                        .padding(4)
                        .background(Color.black.opacity(0.35), in: Circle())
                        .offset(x: 12, y: 8)
                }
        }
    }

    // MARK: - 文案

    private var titleBlock: some View {
        VStack(spacing: 9) {
            Text("连接 iPhone")
                .font(.system(size: 19, weight: .semibold))
                .tracking(0.3)
                .foregroundStyle(.white.opacity(0.95))

            Text("用数据线连上设备，解锁屏幕并在手机上点「信任」")
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.48))
                .multilineTextAlignment(.center)
                .lineSpacing(4)
                .frame(width: 280)

            HStack(spacing: 6) {
                Circle()
                    .fill(isSearching ? Color.accentColor.opacity(0.9) : Color.white.opacity(0.30))
                    .frame(width: 5, height: 5)

                Text(statusText)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.42))

                if isSearching {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.6)
                        .frame(width: 10, height: 10)
                }
            }
            .padding(.top, 8)
        }
    }

    // MARK: - 动作

    @ViewBuilder
    private var actionBlock: some View {
        VStack(spacing: 10) {
            if isAccessRestricted {
                Text("设备处于访问受限状态，请在 iPhone 上确认信任此电脑")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange.opacity(0.9))
                    .multilineTextAlignment(.center)
                    .frame(width: 280)
            }

            if let device = devices.first {
                primaryButton(
                    title: "连接 \(device.name ?? "设备")",
                    icon: "link"
                ) {
                    onConnect(device)
                }
            } else {
                secondaryButton(title: "重新检测", icon: "arrow.clockwise", action: onRescan)
            }

        }
    }

    private func primaryButton(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 10.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(.white.opacity(0.95))
            .padding(.horizontal, 18)
            .frame(height: 32)
            .background {
                Capsule().fill(Color.accentColor.opacity(hoveringPrimary ? 0.95 : 0.80))
            }
            .overlay {
                Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.7)
            }
            .shadow(color: Color.accentColor.opacity(0.22), radius: 12, y: 5)
        }
        .buttonStyle(.plain)
        .onHover { inside in
            withAnimation(.easeOut(duration: 0.16)) { hoveringPrimary = inside }
        }
    }

    private func secondaryButton(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 10.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(.white.opacity(0.88))
            .padding(.horizontal, 18)
            .frame(height: 32)
            .background {
                Capsule().fill(Color.white.opacity(hoveringPrimary ? 0.16 : 0.10))
            }
            .overlay {
                Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.7)
            }
        }
        .buttonStyle(.plain)
        .onHover { inside in
            withAnimation(.easeOut(duration: 0.16)) { hoveringPrimary = inside }
        }
    }
}

// MARK: - 窗口尺寸协调

/// 把「面板紧凑 / 主界面」两种状态映射到真实 NSWindow：尺寸、标题栏样式、可缩放性。
/// 切换只做一次，避免 SwiftUI 每次刷新都触发窗口动画。
final class WindowChrome {

    private static var savedFrame: NSRect?
    private static var savedMovableByBackground = false
    private static var currentCompact: Bool?
    private static var resizeObserver: NSObjectProtocol?
    private static weak var guardedWindow: NSWindow?
    private static var isCorrecting = false

    static let compactSize = NSSize(width: 460, height: 560)
    static let regularSize = NSSize(width: 1120, height: 720)

    static func apply(compact: Bool, to window: NSWindow) {
        guard currentCompact != compact else { return }
        let isFirst = currentCompact == nil
        currentCompact = compact

        guard !window.styleMask.contains(.fullScreen) else { return }

        if compact {
            if !isFirst { savedFrame = window.frame }
            savedMovableByBackground = window.isMovableByWindowBackground
            window.styleMask.insert(.fullSizeContentView)
            window.styleMask.remove(.resizable)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isMovableByWindowBackground = true
            window.backgroundColor = NSColor(calibratedWhite: 0.10, alpha: 1)
            window.isRestorable = false
            resize(window, to: compactSize, animated: !isFirst)
            installGuard(for: window)
            // 系统可能在其后恢复旧 frame 或按内容重排，缓一拍再校正两次
            for delay in [0.12, 0.45] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    guard currentCompact == true, let window = guardedWindow else { return }
                    guard abs(window.frame.width - compactSize.width) > 1
                        || abs(window.frame.height - compactSize.height) > 1 else { return }
                    var fixed = window.frame
                    fixed.size = compactSize
                    fixed.origin.y = window.frame.maxY - compactSize.height
                    window.setFrame(fixed, display: true)
                }
            }
        } else {
            removeGuard()
            window.styleMask.remove(.fullSizeContentView)
            window.styleMask.insert(.resizable)
            window.titlebarAppearsTransparent = false
            window.titleVisibility = .visible
            window.isMovableByWindowBackground = savedMovableByBackground
            window.backgroundColor = nil
            window.isRestorable = true
            if let frame = savedFrame {
                window.setFrame(frame, display: true, animate: true)
                savedFrame = nil
            } else if window.frame.width < 960 || window.frame.height < 660 {
                resize(window, to: regularSize, animated: false)
            }
        }
    }

    /// 窗口状态恢复、SwiftUI 自动布局都可能在小窗挂上后把窗口撑大，
    /// 这里守住尺寸：只在被改动时纠正，避免无谓抖动。
    private static func installGuard(for window: NSWindow) {
        removeGuard()
        guardedWindow = window
        resizeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification,
            object: window,
            queue: .main
        ) { _ in
            guard currentCompact == true, !isCorrecting, let window = guardedWindow else { return }
            let frame = window.frame
            guard abs(frame.width - compactSize.width) > 1 || abs(frame.height - compactSize.height) > 1 else { return }
            isCorrecting = true
            var fixed = frame
            fixed.size = compactSize
            fixed.origin.y = frame.maxY - compactSize.height
            window.setFrame(fixed, display: true)
            isCorrecting = false
        }
    }

    private static func removeGuard() {
        if let resizeObserver {
            NotificationCenter.default.removeObserver(resizeObserver)
        }
        resizeObserver = nil
        guardedWindow = nil
    }

    /// 保持水平居中、顶边不动，并夹在屏幕可视区域内
    private static func resize(_ window: NSWindow, to size: NSSize, animated: Bool) {
        let old = window.frame
        var target = NSRect(
            x: old.midX - size.width / 2,
            y: old.maxY - size.height,
            width: size.width,
            height: size.height
        )
        if let screen = window.screen ?? NSScreen.main {
            let visible = screen.visibleFrame
            target.origin.x = min(max(target.origin.x, visible.minX + 12), visible.maxX - size.width - 12)
            target.origin.y = min(max(target.origin.y, visible.minY + 12), visible.maxY - size.height - 12)
        }
        window.setFrame(target, display: true, animate: animated)
    }
}

/// 挂在分支根视图上，视图上屏后把窗口切到对应形态
struct WindowGeometryAdapter: NSViewRepresentable {

    let compact: Bool

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        apply(from: nsView, attempt: 0)
    }

    private func apply(from view: NSView, attempt: Int) {
        if let window = view.window {
            WindowChrome.apply(compact: compact, to: window)
        } else if attempt < 4 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                apply(from: view, attempt: attempt + 1)
            }
        }
    }
}
