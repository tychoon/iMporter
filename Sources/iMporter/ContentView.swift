import AppKit
import ImageCaptureCore
import SwiftUI

struct ContentView: View {

    @EnvironmentObject private var library: CameraLibrary
    @EnvironmentObject private var importer: ImportManager

    @State private var filter = FilterState()
    @State private var selection: Set<String> = []
    @State private var focusedID: String?
    @State private var columnWidth: Double = 210
    @State private var showInspector = true
    @State private var sortOption: SortOption = .dateDescending
    @State private var showDatePopover = false
    @State private var lastImportedCount: Int?
    @State private var lastImportedTarget: URL?

    /// 用户自选过的导入目录，持久化保存；空字符串表示还没选过
    @AppStorage("iMporter.importDirectory") private var importDirectoryPath: String = ""

    /// 空格预览
    @State private var previewItem: MediaItem?
    @State private var previewEnteredFullScreen = false
    /// 承载窗口当前是否真的处于系统全屏（含用户手动 Cmd+Ctrl+F 的情况）
    @State private var previewWindowFullScreen = false
    @StateObject private var previewLoader = PreviewLoader()
    @StateObject private var previewKeys = PreviewKeyMonitor()

    /// 搜索框焦点：点选素材时必须主动交还，否则空格会被输入框吃掉
    @FocusState private var searchFocused: Bool
    @State private var pendingDelete: DeletePlan?
    /// 删除前的锚点位置，删除后据此选中相邻素材，避免详情栏空掉
    @State private var deleteAnchorIndex: Int = 0
    @State private var deleteToast: String?
    @State private var deleteBlockedNotice: String?

    private enum SortOption: String, CaseIterable, Identifiable {
        case dateDescending = "拍摄时间（新→旧）"
        case dateAscending = "拍摄时间（旧→新）"
        case nameAscending = "文件名"
        case sizeDescending = "文件大小"
        var id: String { rawValue }
    }

    private var downloadsDirectory: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
    }

    /// 默认导入目录：用户自选过就一直用它，否则落到「下载」文件夹
    private var defaultImportTarget: URL {
        let custom = importDirectoryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: custom, isDirectory: &isDirectory), isDirectory.boolValue {
                return URL(fileURLWithPath: custom, isDirectory: true)
            }
        }
        return downloadsDirectory
    }

    /// 是否处于「用户自选目录」状态，用于菜单里给出恢复默认的入口
    private var usesCustomImportTarget: Bool {
        defaultImportTarget.standardizedFileURL != downloadsDirectory.standardizedFileURL
    }

    /// 按钮文案用的目录名（走系统本地化显示名，Downloads 会显示为「下载」）
    private var importTargetLabel: String {
        FileManager.default.displayName(atPath: defaultImportTarget.path)
    }

    /// 状态栏展示用：把用户主目录缩写为 ~
    private var importTargetDisplayPath: String {
        let path = defaultImportTarget.path
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard path == home || path.hasPrefix(home + "/") else { return path }
        return "~" + path.dropFirst(home.count)
    }

    private var filteredItems: [MediaItem] {
        let base = FilterEngine.apply(library.items, filter: filter)
        switch sortOption {
        case .dateDescending:
            return base.sorted { $0.captureDate > $1.captureDate }
        case .dateAscending:
            return base.sorted { $0.captureDate < $1.captureDate }
        case .nameAscending:
            return base.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .sizeDescending:
            return base.sorted { $0.fileSize > $1.fileSize }
        }
    }

    private var selectedItems: [MediaItem] {
        filteredItems.filter { selection.contains($0.id) }
    }

    /// 右侧详情栏的数据源：多选时展示整批（层叠预览），单选 / 未选时展示当前焦点项
    private var inspectorItems: [MediaItem] {
        if selection.count > 1 { return selectedItems }
        if let focusedItem { return [focusedItem] }
        return selectedItems
    }

    /// 焦点项必须在当前筛选结果内，否则切换分类后详情栏会残留上一个分类的素材
    private var focusedItem: MediaItem? {
        guard let focusedID else { return nil }
        return filteredItems.first { $0.id == focusedID }
    }

    /// 分类/月份/位置/日期范围切换的指纹；不含搜索词，避免打字时把已选清掉
    private var selectionScopeKey: String {
        [
            filter.kind?.rawValue ?? "-",
            filter.monthKey ?? "-",
            filter.locationKey ?? "-",
            filter.onlyWithLocation ? "1" : "0",
            filter.startDate.map { String($0.timeIntervalSince1970) } ?? "-",
            filter.endDate.map { String($0.timeIntervalSince1970) } ?? "-"
        ].joined(separator: "|")
    }

    var body: some View {
        Group {
            if library.activeDevice == nil {
                ConnectPanel(
                    status: library.status,
                    devices: library.devices,
                    isAccessRestricted: library.isAccessRestricted,
                    onRescan: { library.rescan() },
                    onConnect: { library.connect($0) }
                )
                .frame(width: 460, height: 560)
                .background(WindowGeometryAdapter(compact: true))
            } else {
                libraryBrowser
                    .frame(minWidth: 960, minHeight: 660)
                    .background(WindowGeometryAdapter(compact: false))
            }
        }
    }

    /// 侧栏 + 主区域的分栏容器。
    /// macOS 13 起用 NavigationSplitView（侧栏可折叠、毛玻璃背景），
    /// macOS 12 没有这个类型，退回 HSplitView（同样可拖动分隔条）。
    @ViewBuilder
    private var splitContainer: some View {
        if #available(macOS 13.0, *), !Self.forcesLegacyLayout {
            NavigationSplitView {
                sidebarColumn
            } detail: {
                mainArea
            }
            .navigationSplitViewStyle(.balanced)
        } else {
            HSplitView {
                sidebarColumn
                    .frame(minWidth: 200, idealWidth: 240, maxWidth: 340)
                mainArea
                    .frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    /// 在新系统上也能跑一遍 macOS 12 的分栏实现，便于回归：
    /// `IMPORTER_LEGACY_LAYOUT=1 open -a iMporter`
    static var forcesLegacyLayout: Bool {
        ProcessInfo.processInfo.environment["IMPORTER_LEGACY_LAYOUT"] == "1"
    }

    private var sidebarColumn: some View {
        FilterSidebar(
            filter: $filter,
            columnWidth: $columnWidth,
            items: library.items,
            onPickDevice: { library.connect($0) }
        )
    }

    /// 已连上设备后的完整工作区
    private var libraryBrowser: some View {
        splitContainer
        .overlay(alignment: .bottom) { importBanner }
        .overlay {
            if let item = previewItem {
                QuickLookOverlay(
                    item: item,
                    loader: previewLoader,
                    canGoPrevious: previewNeighbour(of: -1) != nil,
                    canGoNext: previewNeighbour(of: 1) != nil,
                    canPlayLive: item.pairedMovieFile != nil,
                    isFullScreen: previewWindowFullScreen,
                    onClose: closePreview,
                    onPrevious: { stepPreview(-1) },
                    onNext: { stepPreview(1) },
                    onPlayLive: { previewLoader.loadLiveVideo(item) },
                    onShowStill: { previewLoader.loadStill(item) },
                    onToggleFullScreen: togglePreviewFullScreen
                )
                .transition(.opacity)
                .zIndex(20)
            }
        }
        .sheet(item: $pendingDelete) { plan in
            DeleteConfirmSheet(plan: plan, isDeleting: library.isDeleting) {
                pendingDelete = nil
            } onConfirm: {
                performDelete(plan)
            }
        }
        .overlay(alignment: .bottom) {
            if let deleteToast {
                Text(deleteToast)
                    .font(.system(size: 12))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, 24)
                    .transition(.opacity)
            }
        }
        .alert("iPhone 不允许通过 USB 删除", isPresented: Binding(
            get: { deleteBlockedNotice != nil },
            set: { if !$0 { deleteBlockedNotice = nil } }
        )) {
            Button("打开「图像捕捉」") { openImageCapture() }
            Button("知道了", role: .cancel) {}
        } message: {
            Text(deleteBlockedNotice ?? "")
        }
        .onChangeCompat(of: library.deleteError) { message in
            guard let message else { return }
            showToast(message)
            library.clearDeleteError()
        }
        .onAppear { previewKeys.start() }
        .onDisappear { previewKeys.stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { note in
            guard let window = note.object as? NSWindow else { return }
            previewWindowFullScreen = true
            // 兜底：关闭预览时窗口还在进入全屏的过渡里，等它真正进屏后再退出
            guard previewItem == nil, previewEnteredFullScreen else { return }
            previewEnteredFullScreen = false
            window.toggleFullScreen(nil)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { _ in
            previewWindowFullScreen = false
            previewEnteredFullScreen = false
        }
        .onReceive(previewKeys.$action) { action in
            guard let action else { return }
            switch action {
            case .toggle:
                togglePreview()
            case .dismiss:
                closePreview()
            case .previous:
                stepPreview(-1)
            case .next:
                stepPreview(1)
            case .deleteSelection:
                requestDelete(selectedItems)
            }
        }
        .onChangeCompat(of: selectionScopeKey) { _ in
            // 切换分类后旧选择已不在当前结果里，这里显式清空，避免详情栏残留上一个分类的素材
            selection.removeAll()
            focusedID = nil
            if let item = previewItem,
               !filteredItems.contains(where: { $0.id == item.id }) {
                closePreview()
            }
        }
        .onChangeCompat(of: library.items.count) { _ in
            selection = selection.filter { id in library.items.contains { $0.id == id } }
            if let item = previewItem,
               !library.items.contains(where: { $0.id == item.id }) {
                closePreview()
            }
        }
    }

    // MARK: - 删除

    /// 三个入口（顶栏按钮 / 右键菜单 / ⌘⌫）都汇到这里，先出确认清单
    private func requestDelete(_ targets: [MediaItem]) {
        guard !targets.isEmpty, !library.isDeleting else { return }
        if previewItem != nil { closePreview() }
        if let anchor = targets.first?.id,
           let index = filteredItems.firstIndex(where: { $0.id == anchor }) {
            deleteAnchorIndex = index
        }
        let plan = library.makeDeletePlan(for: targets)
        guard !plan.isEmpty else { return }
        pendingDelete = plan
    }

    private func performDelete(_ plan: DeletePlan) {
        pendingDelete = nil
        library.delete(plan) { result in
            switch result {
            case .success(let count):
                selection.subtract(plan.itemIDs)
                focusNeighbourAfterDelete(deletedIDs: plan.itemIDs)
                showToast("已从 iPhone 删除 \(count) 个文件")
            case .failure(let error):
                let blocked = (error as? DeleteError) == .deviceRefused || (error as? DeleteError) == .deviceDidNotConfirm
                if blocked {
                    deleteBlockedNotice = library.deleteError ?? error.localizedDescription
                    library.clearDeleteError()
                } else {
                    showToast("删除失败：\(error.localizedDescription)")
                }
            }
        }
    }

    /// 系统 App 持有私有权限，能真正执行 PTP 删除；第三方 App 只能引导过去
    private func openImageCapture() {
        let url = URL(fileURLWithPath: "/System/Applications/Image Capture.app")
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    /// 删除完成后若没有选中项，自动聚焦原位置附近的素材，保持右侧详情栏可见
    private func focusNeighbourAfterDelete(deletedIDs: Set<String>) {
        guard selection.isEmpty else { return }
        let remaining = filteredItems.filter { !deletedIDs.contains($0.id) }
        guard !remaining.isEmpty else {
            focusedID = nil
            return
        }
        let index = min(max(deleteAnchorIndex, 0), remaining.count - 1)
        let item = remaining[index]
        focusedID = item.id
        selection = [item.id]
    }

    private func showToast(_ text: String) {
        withAnimation(.easeInOut(duration: 0.18)) { deleteToast = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) {
            withAnimation(.easeInOut(duration: 0.2)) {
                if deleteToast == text { deleteToast = nil }
            }
        }
    }

    // MARK: - 空格预览

    private func togglePreview() {
        if previewItem != nil {
            closePreview()
            return
        }
        guard let item = focusedItem ?? selectedItems.first else { return }
        openPreview(item)
    }

    /// 把焦点从搜索框还回内容区，否则空格会被输入框当成字符吃掉
    private func releaseSearchFocus() {
        if searchFocused { searchFocused = false }
        if let window = NSApp.keyWindow {
            window.makeFirstResponder(nil)
        }
    }

    private func openPreview(_ item: MediaItem) {
        releaseSearchFocus()
        focusedID = item.id
        previewItem = item
        previewKeys.isPreviewActive = true
        previewLoader.load(item)
    }

    private func closePreview() {
        guard previewItem != nil else { return }
        previewItem = nil
        previewKeys.isPreviewActive = false
        previewLoader.reset()
        leavePreviewFullScreen()
    }

    // MARK: - 预览全屏

    /// 预览全屏按钮：在窗口预览与系统全屏之间切换
    private func togglePreviewFullScreen() {
        guard let window = previewHostWindow() else { return }
        if window.styleMask.contains(.fullScreen) {
            previewEnteredFullScreen = false
            window.toggleFullScreen(nil)
        } else {
            previewEnteredFullScreen = true
            window.toggleFullScreen(nil)
        }
    }

    private func leavePreviewFullScreen() {
        guard previewEnteredFullScreen, let window = previewHostWindow() else {
            previewEnteredFullScreen = false
            return
        }
        if window.styleMask.contains(.fullScreen) {
            previewEnteredFullScreen = false
            window.toggleFullScreen(nil)
        }
        // 若窗口仍在进入全屏的过渡中，保留标记，交给 didEnterFullScreen 通知兜底退出
    }

    private func previewHostWindow() -> NSWindow? {
        if let key = NSApp.keyWindow, !(key is NSPanel), key.isVisible { return key }
        if let main = NSApp.mainWindow, !(main is NSPanel) { return main }
        return NSApp.windows.first { $0.isVisible && !($0 is NSPanel) && $0.canBecomeMain }
    }

    private func stepPreview(_ delta: Int) {
        guard previewItem != nil, let neighbour = previewNeighbour(of: delta) else { return }
        focusedID = neighbour.id
        selection = [neighbour.id]
        previewItem = neighbour
        previewLoader.load(neighbour)
    }

    private func previewNeighbour(of delta: Int) -> MediaItem? {
        guard let current = previewItem,
              let index = filteredItems.firstIndex(where: { $0.id == current.id }) else { return nil }
        let target = index + delta
        guard filteredItems.indices.contains(target) else { return nil }
        return filteredItems[target]
    }

    // MARK: - 主区域

    private var mainArea: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()

            if library.items.isEmpty {
                emptyState
            } else {
                HStack(spacing: 0) {
                    Group {
                        if filteredItems.isEmpty {
                            noMatchState
                        } else {
                            WaterfallView(
                                items: filteredItems,
                                selection: $selection,
                                focusedID: $focusedID,
                                columnWidth: CGFloat(columnWidth),
                                library: library,
                                onOpen: { openPreview($0) },
                                onInteract: { releaseSearchFocus() },
                                onDeleteRequest: { requestDelete($0) }
                            )
                        }
                    }
                    // 详情栏收起时，右上角常驻一个展开入口，避免关掉后再也打不开
                    .overlay(alignment: .topTrailing) {
                        if !showInspector {
                            Button {
                                withAnimation(.easeInOut(duration: 0.18)) { showInspector = true }
                            } label: {
                                Image(systemName: "sidebar.right")
                                    .font(.system(size: 12, weight: .semibold))
                                    .padding(6)
                                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                            }
                            .buttonStyle(.plain)
                            .help("显示详情面板")
                            .padding(8)
                        }
                    }

                    if showInspector {
                        Divider()
                        VStack(spacing: 0) {
                            inspectorHeader
                            Divider()
                            InspectorView(items: inspectorItems,
                                          library: library,
                                          onImport: { importItems(inspectorItems) })
                        }
                        .frame(width: 268)
                        .transition(.move(edge: .trailing))
                    }
                }
            }

            Divider()
            statusBar
        }
        .background(Color(nsColor: .underPageBackgroundColor))
    }

    /// 详情栏顶部条：标题 + 收起开关（开关从工具栏移到这里）
    private var inspectorHeader: some View {
        HStack(spacing: 6) {
            Text("详情")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Button {
                withAnimation(.easeInOut(duration: 0.18)) { showInspector = false }
            } label: {
                Image(systemName: "sidebar.right")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("隐藏详情面板")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                TextField("按文件名搜索", text: $filter.searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .frame(width: 150)
                    .focused($searchFocused)
                    .onSubmit { releaseSearchFocus() }
                if !filter.searchText.isEmpty {
                    Button {
                        filter.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
            )

            Button {
                showDatePopover.toggle()
            } label: {
                Label(dateFilterLabel, systemImage: "calendar")
                    .font(.system(size: 11))
            }
            .buttonStyle(.borderless)
            .popover(isPresented: $showDatePopover, arrowEdge: .bottom) {
                datePopover
            }

            Picker("排序", selection: $sortOption) {
                ForEach(SortOption.allCases) { option in
                    Text(option.rawValue).tag(option)
                }
            }
            .labelsHidden()
            .frame(width: 160)
            .controlSize(.small)

            if filter.isActive {
                Button {
                    filter.reset()
                } label: {
                    Label("清除筛选", systemImage: "line.3.horizontal.decrease.circle")
                        .font(.system(size: 11))
                }
                .buttonStyle(.borderless)
            }

            Spacer()

            Text("\(filteredItems.count) / \(library.items.count)")
                .font(.system(size: 11, design: .rounded))
                .foregroundStyle(.secondary)

            Button {
                if selection.count == filteredItems.count {
                    selection.removeAll()
                } else {
                    selection = Set(filteredItems.map { $0.id })
                }
            } label: {
                Image(systemName: selection.count == filteredItems.count && !filteredItems.isEmpty
                      ? "checkmark.square.fill" : "square")
                    .font(.system(size: 13))
            }
            .buttonStyle(.borderless)
            .help("全选 / 取消全选")

            Button {
                requestDelete(selectedItems)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 13))
                    .foregroundStyle(selectedItems.isEmpty ? Color.secondary : Color.red)
            }
            .buttonStyle(.borderless)
            .help("删除选中项 (⌘⌫)")
            .disabled(selectedItems.isEmpty || library.isDeleting)

            Menu {
                Button("导入到「\(importTargetLabel)」") {
                    importItems(selectedItems, to: defaultImportTarget)
                }
                Button("选择文件夹导入…") {
                    chooseFolderAndImport()
                }
                if usesCustomImportTarget {
                    Divider()
                    Button("恢复默认（下载文件夹）") {
                        importDirectoryPath = ""
                    }
                }
            } label: {
                Label("导入照片", systemImage: "square.and.arrow.down")
                    .font(.system(size: 12, weight: .medium))
            }
            .menuStyle(.borderedButton)
            .fixedSize()
            .disabled(selectedItems.isEmpty || importer.isImporting)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var dateFilterLabel: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy/M/d"
        switch (filter.startDate, filter.endDate) {
        case (nil, nil): return "时间范围"
        case (let start?, nil): return "\(formatter.string(from: start)) 起"
        case (nil, let end?): return "至 \(formatter.string(from: end))"
        case (let start?, let end?):
            return "\(formatter.string(from: start)) – \(formatter.string(from: end))"
        }
    }

    private var datePopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("按拍摄时间筛选")
                .font(.system(size: 12, weight: .semibold))

            HStack(spacing: 6) {
                presetButton("今天") {
                    filter.startDate = Calendar.current.startOfDay(for: Date())
                    filter.endDate = Date()
                }
                presetButton("本周") {
                    let cal = Calendar.current
                    let start = cal.dateInterval(of: .weekOfYear, for: Date())?.start
                    filter.startDate = start
                    filter.endDate = Date()
                }
                presetButton("本月") {
                    let cal = Calendar.current
                    filter.startDate = cal.dateInterval(of: .month, for: Date())?.start
                    filter.endDate = Date()
                }
                presetButton("今年") {
                    let cal = Calendar.current
                    filter.startDate = cal.dateInterval(of: .year, for: Date())?.start
                    filter.endDate = Date()
                }
            }

            Divider()

            HStack {
                Text("起始")
                    .font(.system(size: 11))
                    .frame(width: 32, alignment: .leading)
                DatePicker("", selection: Binding(
                    get: { filter.startDate ?? Date.distantPast },
                    set: { filter.startDate = $0 }
                ), displayedComponents: .date)
                .labelsHidden()
                .datePickerStyle(.field)
            }
            HStack {
                Text("结束")
                    .font(.system(size: 11))
                    .frame(width: 32, alignment: .leading)
                DatePicker("", selection: Binding(
                    get: { filter.endDate ?? Date() },
                    set: { filter.endDate = $0 }
                ), displayedComponents: .date)
                .labelsHidden()
                .datePickerStyle(.field)
            }

            HStack {
                Button("清除") {
                    filter.startDate = nil
                    filter.endDate = nil
                }
                .controlSize(.small)
                Spacer()
                Button("完成") { showDatePopover = false }
                    .controlSize(.small)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
        .frame(width: 300)
    }

    private func presetButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .controlSize(.small)
            .buttonStyle(.bordered)
    }

    // MARK: - 状态区

    private var emptyState: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "iphone.gen3.radiowaves.left.and.right")
                .font(.system(size: 46, weight: .light))
                .foregroundStyle(.tertiary)
            Text(library.status.message)
                .font(.system(size: 15, weight: .medium))
            VStack(alignment: .leading, spacing: 6) {
                bullet("用 USB 数据线（或原装转接头）连接 iPhone")
                bullet("在 iPhone 上解锁屏幕，弹窗点「信任」并输入锁屏密码")
                bullet("若仍无反应，换用支持数据传输的线材，避免「仅充电」线")
                bullet("连接成功后，在左侧「设备」中点选你的 iPhone")
            }
            .padding(16)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))

            if let device = library.devices.first {
                Button("连接 \(device.name ?? "设备")") {
                    library.connect(device)
                }
                .keyboardShortcut(.defaultAction)
            }

            if library.isAccessRestricted {
                Text("设备处于访问受限状态，请在 iPhone 上确认信任此电脑。")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Text("·")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.secondary)
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var noMatchState: some View {
        VStack(spacing: 10) {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.tertiary)
            Text("当前筛选条件下没有素材")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            Button("清除筛选") { filter.reset() }
                .controlSize(.small)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var statusBar: some View {
        HStack(spacing: 12) {
            Text("显示 \(filteredItems.count) 项")
            if !selection.isEmpty {
                Text("已选 \(selection.count) 项")
                    .foregroundStyle(Color.accentColor)
            }
            if library.metadataProgress > 0, library.metadataProgress < 1 {
                HStack(spacing: 5) {
                    ProgressView(value: library.metadataProgress)
                        .frame(width: 70)
                    Text("读取信息 \(Int(library.metadataProgress * 100))%")
                }
            }

            Divider()
                .frame(height: 10)

            Button {
                NSWorkspace.shared.open(defaultImportTarget)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "folder")
                        .font(.system(size: 9))
                    Text("导入位置：\(importTargetDisplayPath)")
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("当前导入位置：\(defaultImportTarget.path)（点击在 Finder 中打开）")
            .layoutPriority(1)

            Spacer(minLength: 8)
            Text(previewItem == nil ? "选中后按空格预览" : "空格关闭预览")
                .foregroundStyle(.tertiary)
            Text(library.status.message)
                .foregroundStyle(.tertiary)
        }
        .font(.system(size: 10))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder
    private var importBanner: some View {
        if importer.isImporting {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("正在导入 \(importer.completedCount)/\(importer.totalCount)")
                        .font(.system(size: 11, weight: .medium))
                    Spacer()
                    Text(importer.currentName)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                ProgressView(value: Double(importer.completedCount),
                             total: Double(max(importer.totalCount, 1)))
                    .controlSize(.small)
            }
            .padding(12)
            .frame(width: 320)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .shadow(radius: 8)
            .padding(16)
        } else if let count = lastImportedCount {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text("已导入 \(count) 项")
                    .font(.system(size: 11))
                Button("打开文件夹") {
                    NSWorkspace.shared.open(lastImportedTarget ?? defaultImportTarget)
                }
                .controlSize(.small)
                Button {
                    lastImportedCount = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())
            .shadow(radius: 6)
            .padding(16)
            .onAppear {
                DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                    lastImportedCount = nil
                }
            }
        }
    }

    // MARK: - 导入

    private func chooseFolderAndImport() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "导入到此处"
        panel.message = "选择素材的保存位置，之后会一直导入到这里"
        panel.directoryURL = defaultImportTarget

        guard panel.runModal() == .OK, let url = panel.url else { return }
        // 记住用户的选择：之后无论点「导入到…」还是直接导入，都落在这个目录
        importDirectoryPath = url.path
        importItems(selectedItems, to: url)
    }

    private func importItems(_ items: [MediaItem], to directory: URL? = nil) {
        guard !items.isEmpty else { return }
        let target = directory?.standardizedFileURL ?? defaultImportTarget.standardizedFileURL
        lastImportedTarget = target
        importer.importItems(items, to: target) { count in
            lastImportedTarget = target
            lastImportedCount = count
        }
    }
}

// MARK: - 详情面板

struct InspectorView: View {

    let items: [MediaItem]
    @ObservedObject var library: CameraLibrary
    let onImport: () -> Void

    /// 右栏自己的预览加载器，与全屏预览互不干扰
    @StateObject private var inspectorPreview = PreviewLoader()

    private var isMulti: Bool { items.count > 1 }
    /// 详情栏已打开但未选中任何素材时的占位
    private var emptyInspector: some View {
        VStack(spacing: 8) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 22))
                .foregroundStyle(.tertiary)
            Text("未选择素材")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            Text("在左侧点选素材即可查看详情")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var primary: MediaItem? { items.first }

    var body: some View {
        ZStack {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if isMulti {
                    stackedPreview
                    Text("已选 \(items.count) 项")
                        .font(.system(size: 12, weight: .semibold))
                    multiSummary
                } else if let item = primary {
                    preview(for: item)
                    Text(item.name)
                        .font(.system(size: 12, weight: .semibold))
                        .textSelection(.enabled)
                        .lineLimit(2)

                    FlowTags(kinds: MediaKind.displayOrder.filter { item.kinds.contains($0) })

                    Divider()

                    infoRow("尺寸", "\(item.pixelWidth) × \(item.pixelHeight)")
                    if let duration = item.formattedDuration {
                        infoRow("时长", duration)
                    }
                    infoRow("文件大小", item.formattedSize)
                    infoRow("格式", item.uti.isEmpty ? "未知" : item.uti)
                    infoRow("拍摄时间", ViewMetrics.dateFormatter.string(from: item.captureDate))
                    infoRow("位置", item.locationLabel)
                    if let lens = item.lensModel {
                        infoRow("设备/镜头", lens)
                    }
                    if item.pairedMovieFile != nil {
                        infoRow("实况视频", item.pairedMovieName ?? "已配对")
                    }
                }

                Divider()

                Button(action: onImport) {
                    Label(isMulti ? "导入这 \(items.count) 项" : "导入这一项",
                          systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.regular)
                .buttonStyle(.borderedProminent)
            }
            .padding(14)
        }
        .opacity(items.isEmpty ? 0 : 1)
        .allowsHitTesting(!items.isEmpty)

        if items.isEmpty { emptyInspector }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear(perform: ensureThumbnails)
        .onChangeCompat(of: items.map(\.id)) { _ in ensureThumbnails() }
    }

    private func ensureThumbnails() {
        for item in items where item.thumbnail == nil {
            library.loadThumbnail(for: item)
        }
    }

    // MARK: 单图预览

    private func preview(for item: MediaItem) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(nsColor: .quaternaryLabelColor).opacity(0.2))
            previewBody(for: item)
            if item.isLivePhoto, item.pairedMovieFile == nil {
                liveUnavailableBadge
            }
        }
        .frame(height: 210)
        .task(id: item.id) {
            await loadInspectorPreview(for: item)
        }
    }

    /// 右栏小图：动图循环播、实况自动播动态段，其余用缩略图
    @ViewBuilder
    private func previewBody(for item: MediaItem) -> some View {
        switch inspectorPreview.phase {
        case .animated(let url):
            AnimatedPreviewImage(url: url)
                .clipShape(RoundedRectangle(cornerRadius: 8))
        case .video(let url):
            LoopVideoView(url: url)
                .clipShape(RoundedRectangle(cornerRadius: 8))
        case .image(let image):
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 8))
        default:
            if let thumbnail = item.thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                ProgressView().controlSize(.small)
            }
        }
    }

    /// 实况动态段不在 USB 可见范围时的说明标签
    private var liveUnavailableBadge: some View {
        VStack {
            Spacer()
            HStack {
                Spacer()
                Text("实况视频未随 USB 提供")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color.black.opacity(0.45), in: Capsule())
            }
        }
        .padding(8)
        .allowsHitTesting(false)
    }

    private func loadInspectorPreview(for item: MediaItem) async {
        // 只有动图/实况需要拉原文件，普通照片继续用缩略图，省一次传输
        guard item.isAnimated || item.isLivePhoto else {
            inspectorPreview.reset()
            return
        }
        // 快速连点时不要为每张都拉一遍大文件
        try? await Task.sleep(nanoseconds: 180_000_000)
        guard !Task.isCancelled else { return }
        if item.isLivePhoto {
            inspectorPreview.loadLiveVideo(item)
        } else {
            inspectorPreview.load(item)
        }
    }

    // MARK: 多选层叠预览（Finder 风格）

    /// 最多铺三层，后面的向右下错开并略微缩小；选中的第一项在最上层
    private var stackedPreview: some View {
        let stack = Array(items.prefix(3))
        let depth = stack.count
        return ZStack {
            ForEach(Array(stack.enumerated().reversed()), id: \.element.id) { index, item in
                stackCard(item, depth: index)
                    .offset(x: CGFloat(index) * 13, y: CGFloat(index) * 13)
                    .zIndex(Double(depth - index))
            }
        }
        .frame(height: 196)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
    }

    private func stackCard(_ item: MediaItem, depth: Int) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(nsColor: .controlBackgroundColor))
            if let thumbnail = item.thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .padding(4)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(width: 196, height: 150)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.7), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.18), radius: depth == 0 ? 7 : 3,
                x: 0, y: depth == 0 ? 3 : 1)
        .scaleEffect(1 - CGFloat(depth) * 0.035, anchor: .center)
    }

    @ViewBuilder
    private var multiSummary: some View {
        let kinds = MediaKind.displayOrder.filter { kind in
            items.contains { $0.kinds.contains(kind) }
        }
        if !kinds.isEmpty {
            FlowTags(kinds: kinds)
        }

        Divider()

        infoRow("文件数量", "\(items.count) 项")
        infoRow("合计大小", totalSizeText)
        if let range = captureRangeText {
            infoRow("拍摄范围", range)
        }
    }

    private var totalSizeText: String {
        let bytes = items.reduce(Int64(0)) { $0 + $1.fileSize }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private var captureRangeText: String? {
        guard let min = items.map(\.captureDate).min(),
              let max = items.map(\.captureDate).max() else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy/M/d"
        let start = formatter.string(from: min)
        let end = formatter.string(from: max)
        return start == end ? start : "\(start) – \(end)"
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(title)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .frame(width: 62, alignment: .leading)
            Text(value)
                .font(.system(size: 10))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}

struct FlowTags: View {
    let kinds: [MediaKind]

    var body: some View {
        HStack(spacing: 5) {
            ForEach(kinds) { kind in
                HStack(spacing: 3) {
                    Image(systemName: kind.symbolName)
                        .font(.system(size: 8))
                    Text(kind.rawValue)
                        .font(.system(size: 9))
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color.accentColor.opacity(0.12), in: Capsule())
                .foregroundStyle(Color.accentColor)
            }
        }
    }
}


// MARK: - 删除确认面板

struct DeleteConfirmSheet: View {
    let plan: DeletePlan
    let isDeleting: Bool
    var onCancel: () -> Void
    var onConfirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text("从 iPhone 删除 \(plan.count) 个文件？")
                    .font(.system(size: 14, weight: .semibold))
            }

            Text("这些文件会从设备上移除，且无法撤销。清单已包含同一素材的实况视频与编辑副本；是否进入 iOS「最近删除」由 iPhone 决定。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(plan.labels, id: \.self) { name in
                        Text(name)
                            .font(.system(size: 11, design: .monospaced))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: min(CGFloat(plan.labels.count) * 16 + 8, 180))
            .padding(8)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))

            HStack {
                Spacer()
                Button("取消", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(isDeleting ? "正在删除…" : "删除", action: onConfirm)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isDeleting)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}
