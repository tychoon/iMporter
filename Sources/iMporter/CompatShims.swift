import AppKit
import SwiftUI

// MARK: - macOS 12 兼容层
//
// 工程原先的部署目标是 macOS 14，用到三处 13/14 才有的 SwiftUI 能力。
// 这里统一收敛成兼容修饰器，主工程代码只依赖下面这层：
//   - onChange(of:initial:_:)  → macOS 14 的双参数版本，退回 onChange(of:perform:)
//   - onContinuousHover        → macOS 13 起，退回 NSTrackingArea 实现
//   - NavigationSplitView      → macOS 13 起，见 ContentView 里的替代分栏

extension View {
    /// 与 macOS 14 的 `onChange(of:_:)` 等价，只回调新值。
    /// 工程内所有调用点都只关心新值，因此 12/13 上退回单参数版本即可。
    @ViewBuilder
    func onChangeCompat<V: Equatable>(
        of value: V,
        _ action: @escaping (V) -> Void
    ) -> some View {
        if #available(macOS 14.0, *) {
            self.onChange(of: value) { _, newValue in
                action(newValue)
            }
        } else {
            self.onChange(of: value, perform: action)
        }
    }
}

/// 连续悬停跟踪：macOS 14 走 SwiftUI 原生 `onContinuousHover`，
/// 12/13 退回 NSTrackingArea（坐标与 SwiftUI 一致，左上原点）。
struct PointerHoverTracker: ViewModifier {
    let onMove: (CGPoint) -> Void
    let onEnd: () -> Void

    func body(content: Content) -> some View {
        if #available(macOS 14.0, *) {
            content.onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    onMove(point)
                case .ended:
                    onEnd()
                }
            }
        } else {
            // 挂在背景层：只是跟踪指针位置，不参与命中测试，也不该挡住上层交互
            content.background(PointerTrackingOverlay(onMove: onMove, onEnd: onEnd))
        }
    }
}

/// 纯跟踪用的透明 NSView：自身永不拦截鼠标，只上报移动 / 移出。
struct PointerTrackingOverlay: NSViewRepresentable {
    let onMove: (CGPoint) -> Void
    let onEnd: () -> Void

    func makeNSView(context: Context) -> TrackingView {
        let view = TrackingView()
        view.onMove = onMove
        view.onEnd = onEnd
        return view
    }

    func updateNSView(_ nsView: TrackingView, context: Context) {
        nsView.onMove = onMove
        nsView.onEnd = onEnd
    }

    final class TrackingView: NSView {
        var onMove: ((CGPoint) -> Void)?
        var onEnd: (() -> Void)?
        private var trackingArea: NSTrackingArea?

        /// 与 SwiftUI 保持一致，用左上原点，省掉手工翻转
        override var isFlipped: Bool { true }

        /// 只做观察，任何点击都交给下层视图
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.acceptsMouseMovedEvents = true
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea {
                removeTrackingArea(trackingArea)
            }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseMoved(with event: NSEvent) {
            onMove?(convert(event.locationInWindow, from: nil))
        }

        override func mouseEntered(with event: NSEvent) {
            onMove?(convert(event.locationInWindow, from: nil))
        }

        override func mouseExited(with event: NSEvent) {
            onEnd?()
        }
    }
}
