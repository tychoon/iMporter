import AppKit
import SwiftUI

enum ViewMetrics {
    static let spacing: CGFloat = 10
    static let captionHeight: CGFloat = 34
    /// 卡片缩略图最小高度：保证四角角标互不重叠
    static let minCardImageHeight: CGFloat = 96
    static let cornerRadius: CGFloat = 9

    static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy/M/d HH:mm"
        formatter.locale = Locale(identifier: "zh_CN")
        return formatter
    }()

    static let shortDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "M月d日"
        formatter.locale = Locale(identifier: "zh_CN")
        return formatter
    }()
}

// MARK: - 瀑布流

struct WaterfallView: View {

    let items: [MediaItem]
    @Binding var selection: Set<String>
    @Binding var focusedID: String?
    var columnWidth: CGFloat
    @ObservedObject var library: CameraLibrary
    @ObservedObject private var ledger = ImportLedger.shared
    var onOpen: (MediaItem) -> Void = { _ in }
    var onInteract: () -> Void = {}
    var onDeleteRequest: ([MediaItem]) -> Void = { _ in }

    private var spacing: CGFloat { ViewMetrics.spacing }

    // MARK: 框选

    private let gridSpaceName = "waterfallGrid"
    @State private var cardFrames: [String: CGRect] = [:]
    @State private var marqueeRect: CGRect?
    @State private var marqueeBase: Set<String> = []
    @State private var marqueeActive = false

    var body: some View {
        GeometryReader { geo in
            let available = max(geo.size.width - spacing * 2, columnWidth)
            let count = max(1, Int((available + spacing) / (columnWidth + spacing)))
            let columns = distribute(columnCount: count)

            ZStack(alignment: .topLeading) {
            ScrollView {
                HStack(alignment: .top, spacing: spacing) {
                    ForEach(Array(columns.enumerated()), id: \.offset) { _, column in
                        LazyVStack(spacing: spacing) {
                            ForEach(column) { item in
                                MediaCard(
                                    item: item,
                                    isSelected: selection.contains(item.id),
                                    isFocused: focusedID == item.id,
                                    width: columnWidth,
                                    library: library,
                                    importedIDs: ledger.importedIDs,
                                    onTap: { handleTap(item) },
                                    onDoubleTap: {
                                        focusedID = item.id
                                        selection = [item.id]
                                        onOpen(item)
                                    }
                                )
                                .contextMenu {
                                    Button(role: .destructive) {
                                        requestDelete(item)
                                    } label: {
                                        Label(deleteMenuTitle(for: item), systemImage: "trash")
                                    }
                                    Divider()
                                    Button("在预览中打开") {
                                        focusedID = item.id
                                        onOpen(item)
                                    }
                                }
                                .background(
                                    GeometryReader { proxy in
                                        Color.clear.preference(
                                            key: CardFrameKey.self,
                                            value: [item.id: proxy.frame(in: .named(gridSpaceName))]
                                        )
                                    }
                                )
                            }
                        }
                        .frame(width: columnWidth, alignment: .top)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(spacing)
                .frame(maxWidth: .infinity, minHeight: geo.size.height, alignment: .top)
                // 空白处（含列间隙、卡片之间、列表底部）点击取消全部选中；
                // 卡片自身的点击手势优先命中，父层这里只兜底空白区域
                .contentShape(Rectangle())
                .onTapGesture { clearSelection() }
                .simultaneousGesture(marqueeGesture)
                .onPreferenceChange(CardFrameKey.self) { frames in
                    cardFrames = frames
                }
            }

            if let rect = marqueeRect {
                Rectangle()
                    .fill(Color.accentColor.opacity(0.14))
                    .overlay(
                        Rectangle().strokeBorder(Color.accentColor.opacity(0.9), lineWidth: 1)
                    )
                    .frame(width: rect.width, height: rect.height)
                    .offset(x: rect.minX, y: rect.minY)
                    .allowsHitTesting(false)
            }
            }
            .coordinateSpace(name: gridSpaceName)
        }
    }

    // MARK: 鼠标框选

    /// 从空白处按下拖动：拉出选框，凡被框到的卡片全部选中（按住 ⌘ 则在原选区上追加）
    private var marqueeGesture: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(gridSpaceName))
            .onChanged { value in
                if !marqueeActive {
                    // 起点必须落在空白处，落在卡片上的拖动不触发框选
                    guard !cardFrames.isEmpty else { return }
                    guard !cardFrames.values.contains(where: { $0.contains(value.startLocation) }) else { return }
                    marqueeActive = true
                    marqueeBase = NSEvent.modifierFlags.contains(.command) ? selection : []
                    marqueeRect = CGRect(origin: value.startLocation, size: .zero)
                    onInteract()
                }
                guard marqueeActive else { return }

                let rect = CGRect(
                    x: min(value.startLocation.x, value.location.x),
                    y: min(value.startLocation.y, value.location.y),
                    width: abs(value.location.x - value.startLocation.x),
                    height: abs(value.location.y - value.startLocation.y)
                )
                marqueeRect = rect

                var next = marqueeBase
                for (id, frame) in cardFrames where frame.intersects(rect) {
                    next.insert(id)
                }
                if next != selection { selection = next }
            }
            .onEnded { _ in
                guard marqueeActive else { return }
                marqueeActive = false
                marqueeRect = nil
                marqueeBase = []
                // 焦点放在选区里最靠前的一张，右侧详情栏随之显示
                if let first = items.first(where: { selection.contains($0.id) }) {
                    focusedID = first.id
                } else if focusedID != nil {
                    focusedID = nil
                }
            }
    }

    /// 点列表空白处 = 不选中任何文件（同时清掉焦点，右侧详情栏随之收起）
    private func clearSelection() {
        guard !selection.isEmpty || focusedID != nil else { return }
        onInteract()
        selection.removeAll()
        focusedID = nil
    }

    private func distribute(columnCount: Int) -> [[MediaItem]] {
        guard columnCount > 0 else { return [] }
        var buckets = Array(repeating: [MediaItem](), count: columnCount)
        var heights = Array(repeating: CGFloat(0), count: columnCount)

        for item in items {
            let target = heights.enumerated().min { lhs, rhs in
                if lhs.element == rhs.element { return lhs.offset < rhs.offset }
                return lhs.element < rhs.element
            }?.offset ?? 0
            buckets[target].append(item)
            let itemHeight = max(columnWidth / max(item.layoutRatio, 0.2), ViewMetrics.minCardImageHeight)
            heights[target] += itemHeight + ViewMetrics.captionHeight + spacing
        }
        return buckets
    }

    /// 右键命中已多选的项时删除整批，否则只删这一项
    private func requestDelete(_ item: MediaItem) {
        onInteract()
        let targets: [MediaItem]
        if selection.contains(item.id), selection.count > 0 {
            targets = items.filter { selection.contains($0.id) }
        } else {
            targets = [item]
        }
        guard !targets.isEmpty else { return }
        focusedID = item.id
        selection = Set(targets.map { $0.id })
        onDeleteRequest(targets)
    }

    private func deleteMenuTitle(for item: MediaItem) -> String {
        if selection.contains(item.id), selection.count > 1 {
            return "删除选中的 \(selection.count) 项…"
        }
        return "删除 \(item.name)…"
    }

    private func handleTap(_ item: MediaItem) {
        // 先让搜索框交出焦点，否则空格会被输入框吃掉，预览无法触发
        onInteract()
        focusedID = item.id

        // 单击即切换：点未选中的加入选区，再点一次已选中的就取消，不需要按 ⌘
        if selection.contains(item.id) {
            selection.remove(item.id)
        } else {
            selection.insert(item.id)
        }
    }
}

// MARK: - 卡片

struct MediaCard: View {

    @ObservedObject var item: MediaItem
    let isSelected: Bool
    let isFocused: Bool
    let width: CGFloat
    @ObservedObject var library: CameraLibrary
    let importedIDs: Set<String>
    let onTap: () -> Void
    let onDoubleTap: () -> Void

    @State private var isHovering = false

    private var cardHeight: CGFloat {
        max(width / max(item.layoutRatio, 0.2), ViewMetrics.minCardImageHeight)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            thumbnailArea
            caption
        }
        .frame(width: width)
        .background(
            RoundedRectangle(cornerRadius: ViewMetrics.cornerRadius)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: ViewMetrics.cornerRadius)
                .strokeBorder(isSelected ? Color.accentColor : Color(nsColor: .separatorColor).opacity(isHovering ? 1 : 0.4),
                              lineWidth: isSelected ? 2.5 : 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: ViewMetrics.cornerRadius))
        .contentShape(Rectangle())
        .onTapGesture(count: 2, perform: onDoubleTap)
        .onTapGesture(perform: onTap)
        .onHover { isHovering = $0 }
        .onAppear { library.loadThumbnail(for: item) }
        .contextMenu {
            Button("在 Finder 中显示同类文件") { onTap() }
            Divider()
            Text(item.name)
            Text(item.formattedSize)
            if item.hasLocation { Text(item.locationLabel) }
        }
    }

    private var thumbnailArea: some View {
        ZStack {
            Rectangle()
                .fill(Color(nsColor: .quaternaryLabelColor).opacity(0.18))

            if let thumbnail = item.thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else if item.thumbnailState == .failed {
                Image(systemName: "exclamationmark.triangle")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .frame(width: width, height: cardHeight)
        .clipped()
        .overlay(alignment: .topLeading) {
            if isSelected {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.white, Color.accentColor)
                    .shadow(radius: 2)
                    .padding(6)
            }
        }
        .overlay(alignment: .topTrailing) {
            kindBadge
                .padding(6)
        }
        .overlay(alignment: .bottomLeading) {
            if showsImportedBadge {
                importedBadge
                    .padding(6)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            durationBadge
                .padding(6)
        }
    }

    /// 卡片高度很小时，角标会挤在一起，此时只保留最必要的角标
    private var showsImportedBadge: Bool {
        importedIDs.contains(item.id)
    }

    @ViewBuilder
    private var durationBadge: some View {
        if let duration = item.formattedDuration {
            Text(duration)
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Color.black.opacity(0.55), in: Capsule())
        }
    }

    private var importedBadge: some View {
        HStack(spacing: 2) {
            Image(systemName: "arrow.down.circle.fill")
            Text("已导入")
        }
        .font(.system(size: 9, weight: .semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(Color.accentColor.opacity(0.92), in: Capsule())
        .shadow(radius: 1, y: 0.5)
        .help("已导入到本机")
    }

    private var kindBadge: some View {
        Image(systemName: item.primaryKind.symbolName)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.white)
            .padding(4)
            .background(Color.black.opacity(0.5), in: Circle())
            .help(item.primaryKind.rawValue)
    }

    private var caption: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(item.name)
                .font(.system(size: 11))
                .lineLimit(1)
                .truncationMode(.middle)
            HStack(spacing: 4) {
                Text(ViewMetrics.shortDateFormatter.string(from: item.captureDate))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                if item.hasLocation {
                    Image(systemName: "location.fill")
                        .font(.system(size: 8))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .frame(height: ViewMetrics.captionHeight, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor))
    }
}

// MARK: - 卡片位置收集（供框选命中测试）

struct CardFrameKey: PreferenceKey {

    static let defaultValue: [String: CGRect] = [:]

    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}
