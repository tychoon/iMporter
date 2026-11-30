import AppKit
import SwiftUI

/// 侧栏行模型
struct SidebarRowModel: Equatable {
    let id: String
    let title: String
    let symbol: String
    let count: String?
    let isHeader: Bool
    let isSelected: Bool
    let isDimmed: Bool
    let enabled: Bool

    static func header(_ title: String) -> SidebarRowModel {
        SidebarRowModel(id: "header:\(title)", title: title, symbol: "", count: nil,
                        isHeader: true, isSelected: false, isDimmed: false, enabled: false)
    }

    static func item(_ id: String, _ title: String, _ symbol: String, _ count: Int?,
                     selected: Bool = false, dimmed: Bool = false) -> SidebarRowModel {
        SidebarRowModel(id: id, title: title, symbol: symbol,
                        count: count.map { "\($0)" }, isHeader: false,
                        isSelected: selected, isDimmed: dimmed, enabled: true)
    }
}

// MARK: - 单元格

final class SidebarCellView: NSTableCellView {
    private let iconView = NSImageView()
    private let titleField = NSTextField(labelWithString: "")
    private let countField = NSTextField(labelWithString: "")
    private var isHeaderRow = false
    private var isSelectedRow = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        titleField.isEditable = false
        titleField.isBordered = false
        titleField.drawsBackground = false
        titleField.lineBreakMode = .byTruncatingTail
        titleField.cell?.truncatesLastVisibleLine = true
        countField.isEditable = false
        countField.isBordered = false
        countField.drawsBackground = false
        countField.alignment = .right
        iconView.imageScaling = .scaleProportionallyDown
        addSubview(iconView)
        addSubview(titleField)
        addSubview(countField)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(row: SidebarRowModel) {
        isHeaderRow = row.isHeader
        isSelectedRow = row.isSelected
        titleField.stringValue = row.title

        if row.isHeader {
            titleField.font = .systemFont(ofSize: 10, weight: .semibold)
            titleField.textColor = .secondaryLabelColor
            iconView.isHidden = true
            countField.isHidden = true
        } else {
            let weight: NSFont.Weight = row.isSelected ? .semibold : .regular
            titleField.font = .systemFont(ofSize: 12, weight: weight)
            if row.isDimmed {
                titleField.textColor = .tertiaryLabelColor
            } else if row.isSelected {
                titleField.textColor = .controlAccentColor
            } else {
                titleField.textColor = .labelColor
            }
            iconView.isHidden = false
            iconView.contentTintColor = row.isSelected ? .controlAccentColor : .secondaryLabelColor
            iconView.image = NSImage(systemSymbolName: row.symbol, accessibilityDescription: nil)
            countField.isHidden = (row.count == nil)
            countField.stringValue = row.count ?? ""
            countField.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
            countField.textColor = .tertiaryLabelColor
        }
        toolTip = row.isHeader ? nil : row.title
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        if isHeaderRow {
            titleField.frame = NSRect(x: 8, y: (h - 13) / 2, width: max(10, bounds.width - 16), height: 13)
            return
        }
        iconView.frame = NSRect(x: 8, y: (h - 13) / 2, width: 14, height: 13)
        countField.sizeToFit()
        let badgeWidth = countField.isHidden ? 0 : min(48, ceil(countField.frame.width))
        let titleX: CGFloat = 28
        let titleWidth = max(10, bounds.width - titleX - badgeWidth - (badgeWidth > 0 ? 14 : 8))
        titleField.frame = NSRect(x: titleX, y: (h - 16) / 2, width: titleWidth, height: 16)
        if badgeWidth > 0 {
            countField.frame = NSRect(x: bounds.width - badgeWidth - 8, y: (h - 13) / 2,
                                      width: badgeWidth + 2, height: 13)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        if isSelectedRow {
            NSColor.controlAccentColor.withAlphaComponent(0.14).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 1), xRadius: 6, yRadius: 6).fill()
        }
        super.draw(dirtyRect)
    }
}

// MARK: - 列表封装

struct SidebarList: NSViewRepresentable {
    var rows: [SidebarRowModel]
    var onTap: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(rows: rows, onTap: onTap)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let table = NSTableView()
        table.headerView = nil
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("main")))
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.selectionHighlightStyle = .none
        table.allowsEmptySelection = true
        table.allowsMultipleSelection = false
        table.intercellSpacing = .zero
        table.gridStyleMask = []
        table.backgroundColor = .clear
        table.style = .plain
        table.refusesFirstResponder = true
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.target = context.coordinator
        table.action = #selector(Coordinator.rowClicked(_:))

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.scrollerStyle = .overlay
        context.coordinator.tableView = table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.rows = rows
        context.coordinator.onTap = onTap
        guard let table = context.coordinator.tableView else { return }
        let origin = scroll.contentView.bounds.origin
        table.reloadData()
        table.sizeLastColumnToFit()
        scroll.contentView.scroll(to: origin)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var rows: [SidebarRowModel]
        var onTap: (String) -> Void
        weak var tableView: NSTableView?

        init(rows: [SidebarRowModel], onTap: @escaping (String) -> Void) {
            self.rows = rows
            self.onTap = onTap
        }

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            row < rows.count && rows[row].isHeader ? 22 : 26
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard row < rows.count else { return nil }
            let identifier = NSUserInterfaceItemIdentifier("cell")
            let cell = (tableView.makeView(withIdentifier: identifier, owner: nil) as? SidebarCellView)
                ?? {
                    let c = SidebarCellView(frame: .zero)
                    c.identifier = identifier
                    return c
                }()
            cell.configure(row: rows[row])
            return cell
        }

        @objc func rowClicked(_ sender: NSTableView) {
            let row = sender.clickedRow
            guard row >= 0, row < rows.count else { return }
            let model = rows[row]
            guard model.enabled else { return }
            onTap(model.id)
        }
    }
}
