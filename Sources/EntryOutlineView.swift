import AppKit
import SwiftUI

struct EntryOutlineView: NSViewRepresentable {
    @ObservedObject var model: EditorModel

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> NSScrollView {
        let outline = FileOutline()
        outline.registerForDraggedTypes([.fileURL])
        outline.contextMenuForRow = { [weak coordinator = context.coordinator] view, row in
            coordinator?.fileMenu(view, row: row)
        }
        outline.style = .inset
        outline.rowHeight = 24
        outline.indentationPerLevel = 17
        outline.usesAlternatingRowBackgroundColors = true
        outline.allowsMultipleSelection = false
        outline.allowsColumnReordering = false
        outline.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        outline.headerView = NSTableHeaderView()
        outline.setAccessibilityLabel("包内目录树")

        for (id, title, width, minimum, maximum) in [
            ("name", "名称", 360.0, 200.0, 10_000.0),
            ("size", "大小", 67.0, 58.0, 95.0),
            ("method", "方式", 68.0, 60.0, 95.0),
            ("status", "状态", 60.0, 49.0, 78.0)
        ] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title
            column.minWidth = minimum
            column.maxWidth = maximum
            column.width = width
            column.resizingMask = id == "name" ? [.autoresizingMask, .userResizingMask] : .userResizingMask
            outline.addTableColumn(column)
            if id == "name" { outline.outlineTableColumn = column }
        }
        outline.dataSource = context.coordinator
        outline.delegate = context.coordinator
        outline.target = context.coordinator
        outline.doubleAction = #selector(Coordinator.doubleClick(_:))

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = outline
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let outline = scroll.documentView as? NSOutlineView else { return }
        outline.isEnabled = model.isInteractive
        context.coordinator.update(outline, entries: model.visibleEntries, selected: model.selected)
    }

    final class Item: NSObject {
        let path: String
        init(_ path: String) { self.path = path }
    }

    @MainActor
    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
        private let model: EditorModel
        private var entries: VisibleEntries?
        private var items: [String: Item] = [:]
        private var expandedFolders: Set<String> = []
        private var replacingSelectionOnCollapse = false
        private var isUpdating = false

        init(model: EditorModel) { self.model = model }

        func update(_ outline: NSOutlineView, entries newEntries: VisibleEntries, selected: String?) {
            isUpdating = true
            defer { isUpdating = false }
            if entries !== newEntries {
                outline.collapseItem(nil, collapseChildren: true)
                items = Dictionary(uniqueKeysWithValues: newEntries.paths.map { path in
                    (path, items[path] ?? Item(path))
                })
                entries = newEntries
                outline.reloadData()
                if newEntries.isSearching {
                    outline.expandItem(nil, expandChildren: true)
                } else {
                    restoreExpansion(in: outline, under: "")
                }
            }
            guard let selected, let item = items[selected] else {
                if outline.selectedRow >= 0 { outline.deselectAll(nil) }
                return
            }
            if outline.row(forItem: item) < 0 {
                // Newly added files should be visible even if their directory was collapsed.
                var ancestors: [String] = []
                var parent = EntryTree.parent(of: selected)
                while let folder = parent {
                    ancestors.append(folder)
                    parent = EntryTree.parent(of: folder)
                }
                for folder in ancestors.reversed() {
                    guard let parentItem = items[folder] else { continue }
                    outline.expandItem(parentItem)
                    if !newEntries.isSearching { expandedFolders.insert(folder) }
                }
            }
            let row = outline.row(forItem: item)
            if row >= 0, outline.selectedRow != row {
                outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                outline.scrollRowToVisible(row)
            }
        }

        private func restoreExpansion(in outline: NSOutlineView, under parent: String) {
            var visibleFolders = entries?.children[parent] ?? []
            while let path = visibleFolders.popLast() {
                guard expandedFolders.contains(path), let item = items[path] else { continue }
                outline.expandItem(item)
                visibleFolders.append(contentsOf: entries?.children[path] ?? [])
            }
        }

        private func children(of item: Any?) -> [String] { entries?.children[(item as? Item)?.path ?? ""] ?? [] }

        func fileMenu(_ view: NSOutlineView, row: Int) -> NSMenu? {
            guard model.isInteractive, row >= 0, let item = view.item(atRow: row) as? Item,
                  entries?.tree.byPath[item.path]?.isRegular == true else { return nil }
            view.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            model.selected = item.path
            let menu = NSMenu()
            let export = menu.addItem(withTitle: "导出所选文件…", action: #selector(exportFile), keyEquivalent: "")
            export.target = self
            return menu
        }

        @objc private func exportFile() { model.exportSelected() }

        private func dropFolder(_ item: Any?) -> String {
            guard let path = (item as? Item)?.path else { return "" }
            return path.hasSuffix("/") ? path : EntryTree.parent(of: path) ?? ""
        }

        func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo,
                         proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
            guard model.isInteractive, info.draggingPasteboard.canReadObject(forClasses: [NSURL.self],
                   options: [.urlReadingFileURLsOnly: true]) else { return [] }
            outlineView.setDropItem(items[dropFolder(item)], dropChildIndex: NSOutlineViewDropOnItemIndex)
            return .copy
        }

        func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo,
                         item: Any?, childIndex index: Int) -> Bool {
            guard model.isInteractive, let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                  options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty else { return false }
            model.beginImport(urls, folder: dropFolder(item))
            return true
        }

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { children(of: item).count }

        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            items[children(of: item)[index]]!
        }

        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { !children(of: item).isEmpty }

        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let item = item as? Item, let entry = entries?.tree.byPath[item.path], let id = tableColumn?.identifier else {
                return nil
            }
            let cell = outlineView.makeView(withIdentifier: id, owner: nil) as? EntryCell
                ?? EntryCell(identifier: id, withIcon: id.rawValue == "name")
            switch id.rawValue {
            case "name":
                cell.textField?.stringValue = entry.name
                let icon = entry.isDirectory ? "folder.fill" : (entry.name.lowercased().hasSuffix(".jar") ? "shippingbox" : "doc")
                cell.imageView?.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
                cell.imageView?.contentTintColor = entry.isDirectory || entry.change != nil ? .systemTeal : .secondaryLabelColor
                cell.toolTip = entry.path
            case "size":
                cell.textField?.stringValue = entry.isDirectory ? "" : entry.sizeLabel
            case "method":
                cell.textField?.stringValue = entry.method
            case "status":
                cell.textField?.stringValue = entry.change?.rawValue ?? ""
            default: break
            }
            return cell
        }

        func outlineViewSelectionDidChange(_ notification: Notification) {
            guard !isUpdating, !replacingSelectionOnCollapse, let view = notification.object as? NSOutlineView else { return }
            let path = view.selectedRow >= 0 ? (view.item(atRow: view.selectedRow) as? Item)?.path : nil
            if model.selected != path { model.selected = path }
        }

        func outlineViewItemDidExpand(_ notification: Notification) {
            guard !isUpdating, entries?.isSearching == false, let view = notification.object as? NSOutlineView,
                  let item = notification.userInfo?["NSObject"] as? Item else { return }
            expandedFolders.insert(item.path)
            isUpdating = true
            restoreExpansion(in: view, under: item.path)
            isUpdating = false
        }

        func outlineViewItemWillCollapse(_ notification: Notification) {
            guard !isUpdating, let item = notification.userInfo?["NSObject"] as? Item, let selected = model.selected else { return }
            replacingSelectionOnCollapse = selected != item.path && selected.hasPrefix(item.path)
        }

        func outlineViewItemDidCollapse(_ notification: Notification) {
            guard !isUpdating, let item = notification.userInfo?["NSObject"] as? Item else { return }
            if entries?.isSearching == false { expandedFolders.remove(item.path) }
            if replacingSelectionOnCollapse {
                replacingSelectionOnCollapse = false
                model.selected = item.path
            }
        }

        @objc func doubleClick(_ outline: NSOutlineView) {
            guard model.isInteractive, outline.clickedRow >= 0,
                  let item = outline.item(atRow: outline.clickedRow) as? Item,
                  let row = entries?.tree.byPath[item.path] else { return }
            if row.opensAsText {
                model.selected = item.path
                model.editSelected()
                return
            }
            guard row.isDirectory, !children(of: item).isEmpty else { return }
            if outline.isItemExpanded(item) { outline.collapseItem(item) }
            else { outline.expandItem(item) }
        }
    }
}

private final class EntryCell: NSTableCellView {
    init(identifier: NSUserInterfaceItemIdentifier, withIcon: Bool) {
        super.init(frame: .zero)
        self.identifier = identifier
        let field = NSTextField(labelWithString: "")
        field.lineBreakMode = .byTruncatingMiddle
        field.translatesAutoresizingMaskIntoConstraints = false
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        if !withIcon {
            field.font = identifier.rawValue == "method"
                ? .monospacedSystemFont(ofSize: 11, weight: .regular)
                : .systemFont(ofSize: 11)
            field.textColor = identifier.rawValue == "status" ? .systemTeal : .secondaryLabelColor
        }
        textField = field
        addSubview(field)
        NSLayoutConstraint.activate([
            field.centerYAnchor.constraint(equalTo: centerYAnchor),
            field.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4)
        ])
        if withIcon {
            let icon = NSImageView()
            icon.translatesAutoresizingMaskIntoConstraints = false
            icon.imageScaling = .scaleProportionallyDown
            icon.setAccessibilityElement(false)
            imageView = icon
            addSubview(icon)
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
                icon.centerYAnchor.constraint(equalTo: centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 15),
                icon.heightAnchor.constraint(equalToConstant: 15),
                field.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6)
            ])
        } else {
            field.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4).isActive = true
        }
    }

    required init?(coder: NSCoder) { return nil }
}

private final class FileOutline: NSOutlineView {
    var contextMenuForRow: ((NSOutlineView, Int) -> NSMenu?)?
    override func menu(for event: NSEvent) -> NSMenu? {
        contextMenuForRow?(self, row(at: convert(event.locationInWindow, from: nil)))
    }
}
