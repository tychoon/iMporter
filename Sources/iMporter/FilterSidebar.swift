import ImageCaptureCore
import SwiftUI

struct FilterSidebar: View {

    @EnvironmentObject private var library: CameraLibrary
    @Binding var filter: FilterState
    @Binding var columnWidth: Double
    let items: [MediaItem]
    let onPickDevice: (ICDevice) -> Void

    var body: some View {
        VStack(spacing: 0) {
            SidebarList(rows: rows, onTap: handleTap)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                Toggle(isOn: $library.showOriginals) {
                    Text("显示未编辑原图")
                        .font(.system(size: 11))
                }
                .toggleStyle(.checkbox)
                .help("iPhone 编辑过的照片会同时保留原件 IMG_xxxx 与编辑版 IMG_Exxxx，默认只显示编辑版")

                Divider()

                HStack {
                    Image(systemName: "square.grid.3x3")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    Text("缩略图尺寸")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Int(columnWidth))px")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
                Slider(value: $columnWidth, in: 120...420, step: 10)
                    .controlSize(.small)
            }
            .padding(12)
        }
        .frame(minWidth: 232, idealWidth: 248, maxWidth: 300)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: - 行数据

    private var rows: [SidebarRowModel] {
        var result: [SidebarRowModel] = []

        // 设备
        result.append(.header("设备"))
        if library.devices.isEmpty {
            result.append(.item("info:noDevice", "未检测到 iPhone", "cable.connector", nil, dimmed: true))
        } else {
            for device in library.devices {
                let isActive = library.activeDevice === device
                result.append(.item("dev:\(device.uuidString)",
                                    device.name ?? "设备",
                                    "iphone",
                                    nil,
                                    selected: isActive))
            }
            if library.activeDevice != nil {
                result.append(.item("reload", "重新读取", "arrow.clockwise", nil))
            }
        }

        // 类型
        result.append(.header("类型"))
        result.append(.item("kind:none", "全部素材", "square.grid.2x2", items.count,
                            selected: filter.kind == nil))
        for kind in MediaKind.displayOrder {
            let count = items.filter { $0.kinds.contains(kind) }.count
            result.append(.item("kind:\(kind.rawValue)", kind.rawValue, kind.symbolName, count,
                                selected: filter.kind == kind, dimmed: count == 0))
        }

        // 时间
        result.append(.header("拍摄时间"))
        let months = FilterEngine.months(from: items)
        if months.isEmpty {
            result.append(.item("info:noMonth", "暂无素材", "calendar", nil, dimmed: true))
        }
        for month in months.prefix(24) {
            result.append(.item("month:\(month.key)", month.title, "calendar", month.count,
                                selected: filter.monthKey == month.key))
        }

        // 地点
        result.append(.header("拍摄地点"))
        let locations = FilterEngine.locations(from: items)
        if locations.isEmpty {
            result.append(.item("info:noLocation", "暂无带位置信息的素材", "mappin.and.ellipse", nil, dimmed: true))
        }
        for location in locations.prefix(24) {
            result.append(.item("loc:\(location.key)", location.title, "mappin.and.ellipse", location.count,
                                selected: filter.locationKey == location.key))
        }
        if !locations.isEmpty {
            result.append(.item("locOnly", "只看带位置的素材", "line.3.horizontal.decrease", nil,
                                selected: filter.onlyWithLocation))
        }

        return result
    }

    // MARK: - 点击分发

    private func handleTap(_ id: String) {
        if id.hasPrefix("info:") { return }

        if id == "reload" {
            library.reload()
            return
        }
        if id == "locOnly" {
            filter.onlyWithLocation.toggle()
            return
        }
        if id.hasPrefix("dev:") {
            let uuid = String(id.dropFirst(4))
            if let device = library.devices.first(where: { $0.uuidString == uuid }) {
                onPickDevice(device)
            }
            return
        }
        if id == "kind:none" {
            filter.kind = nil
            return
        }
        if id.hasPrefix("kind:") {
            let raw = String(id.dropFirst(5))
            if let kind = MediaKind.displayOrder.first(where: { $0.rawValue == raw }) {
                filter.kind = (filter.kind == kind) ? nil : kind
            }
            return
        }
        if id.hasPrefix("month:") {
            let key = String(id.dropFirst(6))
            filter.monthKey = (filter.monthKey == key) ? nil : key
            return
        }
        if id.hasPrefix("loc:") {
            let key = String(id.dropFirst(4))
            filter.locationKey = (filter.locationKey == key) ? nil : key
            return
        }
    }
}
