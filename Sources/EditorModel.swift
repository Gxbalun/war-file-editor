import AppKit
import SwiftUI
import UniformTypeIdentifiers

final class AddRequest: ObservableObject, Identifiable {
    let id = UUID()
    let source: URL
    @Published var path: String
    @Published var error: String?

    init(source: URL, suggestedPath: String) {
        self.source = source
        path = suggestedPath
    }
}

@MainActor final class TextRequest: ObservableObject, Identifiable {
    let id = UUID()
    let path: String
    let document: WarText
    @Published var text: String
    @Published var encoding: WarTextEncoding
    @Published var ending: WarLineEnding

    let search = DocumentSearch()

    @MainActor func find(_ action: NSTextFinder.Action) {
        switch action {
        case .showFindInterface: search.open(replace: false)
        case .showReplaceInterface: search.open(replace: true)
        case .nextMatch: search.move()
        case .previousMatch: search.move(backward: true)
        default: break
        }
    }

    var hasChanges: Bool {
        return encoding != document.encoding || !text.utf8.elementsEqual(document.text.utf8)
            || (ending != document.lineEnding && text.contains("\n"))
    }
    @Published var error: String?

    init(path: String, document: WarText) {
        self.path = path
        self.document = document
        encoding = document.encoding
        ending = document.lineEnding
        text = document.text
    }
}

struct EditorAlert: Identifiable {
    let id = UUID()
    let message: String
}

@MainActor
final class EditorModel: ObservableObject {
    @Published private(set) var session: WarSession?
    @Published private(set) var changes: [String: WarChange] = [:]
    @Published private(set) var visibleEntries = EntryTree().visible(matching: "")
    @Published private(set) var browserID = UUID()
    @Published var selected: String?
    @Published private(set) var query = ""
    @Published var addRequest: AddRequest?
    @Published var textRequest: TextRequest? { didSet { updateTextWindow?(textRequest) } }
    var updateTextWindow: ((TextRequest?) -> Void)?
    @Published var batchRequest: BatchRequest?
    @Published var review: ReviewRequest?
    @Published var exportNotice: String?
    @Published var alert: EditorAlert?
    @Published private(set) var activity: String?
    @Published private(set) var savedNotice: String?
    var updateWindow: (() -> Void)?

    var isBusy: Bool { activity != nil }
    var canSave: Bool { !isBusy && !changes.isEmpty && !hasSheet }
    var hasSheet: Bool { addRequest != nil || textRequest != nil || review != nil || batchRequest != nil }
    var isInteractive: Bool { !isBusy && !hasSheet }
    var selection: EntryRow? { selected.flatMap { visibleEntries.tree.byPath[$0] } }

    func setQuery(_ value: String) {
        query = value
        setVisibleEntries(visibleEntries.tree.visible(matching: value))
    }

    private func setVisibleEntries(_ newValue: VisibleEntries) {
        visibleEntries = newValue
        if let selected, !newValue.paths.contains(selected) { self.selected = nil }
    }

    func chooseArchive() {
        guard isInteractive else { return }
        let panel = NSOpenPanel()
        panel.title = "打开 WAR"
        panel.prompt = "打开"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "war") ?? .archive]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        open(url)
    }

    func open(_ url: URL) {
        guard isInteractive, confirmDiscard() else { return }
        perform("正在读取 WAR…", work: { try WarSession(opening: url) }) { opened in
            self.session = opened
            self.changes = [:]
            self.query = ""
            self.selected = nil
            self.exportNotice = nil
            self.savedNotice = nil
            self.browserID = UUID()
            self.refreshEntries()
        }
    }

    func chooseNewFile() {
        guard isInteractive, session != nil else { return }
        let panel = NSOpenPanel()
        panel.title = "选择文件或文件夹"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        guard panel.runModal() == .OK, let source = panel.urls.first else { return }
        let folder = selection.map { $0.isDirectory ? $0.path : EntryTree.parent(of: $0.path) ?? "" } ?? ""
        if panel.urls.count == 1, (try? source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            addRequest = AddRequest(source: source, suggestedPath: folder + source.lastPathComponent)
        } else { beginImport(panel.urls, folder: folder) }
    }

    func beginImport(_ urls: [URL], folder: String) {
        guard isInteractive, let session else { return }
        let pending = changes
        perform("正在检查导入路径…", work: { try session.planImport(urls, folder: folder, changes: pending) }) {
            self.batchRequest = BatchRequest($0)
        }
    }

    func commitImport(_ request: BatchRequest) {
        guard !isBusy, let session else { return }
        let choices = request.files
        batchRequest = nil
        perform("正在准备导入…", work: { try session.stageImport(choices) }) { staged in
            for change in staged { self.changes.updateValue(change, forKey: change.path)?.removeTemporaryFile() }
            self.savedNotice = nil
            self.exportNotice = nil
            self.refreshEntries()
            if let first = staged.first {
                if !self.visibleEntries.paths.contains(first.path) { self.setQuery("") }
                self.selected = first.path
            }
        }
    }

    func exportSelected() {
        guard isInteractive, let session, let row = selection, row.isRegular else { return }
        let panel = NSSavePanel()
        panel.title = "导出所选文件"
        panel.nameFieldStringValue = row.name
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        let change = changes[row.path]
        let replace = FileManager.default.fileExists(atPath: destination.path)
        perform("正在导出文件…", work: { try session.export(path: row.path, change: change, to: destination, replace: replace) }) {
            self.exportNotice = "已导出 " + destination.lastPathComponent
        }
    }

    func addFile(_ request: AddRequest, path: String) -> String? {
        guard !isBusy, let session else { return "请先打开一个 WAR。" }
        do {
            let checkedPath = try session.validate(path, changes: changes, adding: true)
            addRequest = nil
            stageFile(source: request.source, at: checkedPath, message: "正在准备新文件…")
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func chooseReplacement() {
        guard isInteractive, let session, let row = selection, row.isRegular else { return }
        do {
            let path = try session.validate(row.path, changes: changes, adding: false)
            guard let source = chooseFile(prompt: "选择替换文件") else { return }
            stageFile(source: source, at: path, message: "正在准备替换文件…")
        } catch {
            show(error)
        }
    }

    private func stageFile(source: URL, at path: String, message: String) {
        guard let session else { return }
        perform(message, work: { try WarChange(path: path, source: source, scratch: session.scratch) }) { change in
            self.stage(change)
        }
    }

    func editSelected() {
        guard isInteractive, let session, let row = selection, row.isRegular else { return }
        do {
            let path = try session.validate(row.path, changes: changes, adding: false)
            let change = changes[path]
            let existing = session.archive.byPath[path]
            perform("正在读取文本…", work: {
                let bytes: Data
                if let change { bytes = try change.readText() }
                else if let existing { bytes = try session.archive.textBytes(for: existing) }
                else { throw WarError("找不到要编辑的文件。") }
                return try WarText(bytes: bytes, encoding: change?.textEncoding)
            }) { document in
                self.textRequest = TextRequest(path: path, document: document)
            }
        } catch {
            show(error)
        }
    }

    func cancelText() {
        if textRequest?.hasChanges == true {
            let alert = NSAlert()
            alert.messageText = "放弃这次文本修改？"
            alert.addButton(withTitle: "继续编辑")
            alert.addButton(withTitle: "放弃修改")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        textRequest = nil
    }

    func applyCurrentText() {
        guard let request = textRequest else { return }
        if let text = request.search.textView, text.hasMarkedText() { text.unmarkText() }
        guard request.hasChanges else { return }
        request.error = applyText(request, text: request.text)
    }

    func applyText(_ request: TextRequest, text: String) -> String? {
        do {
            let document = request.document
            let data = try document.encoded(text, encoding: request.encoding, ending: request.ending)
            guard data.count <= WarArchive.textLimit else { throw WarError("编辑后的文本超过 2 MiB。") }
            textRequest = nil
            let previous = changes[request.path]
            let originalEncoding = previous == nil ? document.encoding : previous?.originalEncoding
            stage(WarChange(path: request.path, text: data, encoding: request.encoding, originalEncoding: originalEncoding))
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func stage(_ change: WarChange) {
        changes.updateValue(change, forKey: change.path)?.removeTemporaryFile()
        savedNotice = nil
        exportNotice = nil
        refreshEntries()
        if !visibleEntries.paths.contains(change.path) { setQuery("") }
        selected = change.path
    }

    func undoSelected() {
        guard isInteractive, let selected else { return }
        undoChange(selected)
    }

    func undoChange(_ path: String) {
        guard !isBusy, let change = changes.removeValue(forKey: path) else { return }
        if review?.path == path { review?.path = changes.keys.sorted().first }
        if changes.isEmpty { review = nil }
        change.removeTemporaryFile()
        refreshEntries()
    }

    func chooseSaveLocation() {
        guard canSave else { return }
        review = ReviewRequest(path: changes.keys.sorted().first)
    }

    func saveReviewed(keepName: Bool) {
        guard review != nil, !isBusy, !changes.isEmpty, let session else { return }
        let panel = NSSavePanel()
        panel.title = "保存 WAR"
        panel.prompt = "保存"
        panel.nameFieldStringValue = keepName ? session.userURL.lastPathComponent : session.userURL.deletingPathExtension().lastPathComponent + "-modified.war"
        panel.directoryURL = session.userURL.deletingLastPathComponent()
        panel.allowedContentTypes = [UTType(filenameExtension: "war") ?? .archive]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        guard destination.pathExtension.lowercased() == "war" else {
            show(WarError("保存时请使用 .war 后缀。"))
            return
        }
        if keepName && destination.resolvingSymlinksInPath().standardizedFileURL == session.userURL.resolvingSymlinksInPath().standardizedFileURL {
            let dialog = NSAlert()
            dialog.messageText = "请选择其他目录来保存同名副本。"
            dialog.runModal()
            return
        }
        review = nil
        exportNotice = nil
        let pending = changes
        let replace = FileManager.default.fileExists(atPath: destination.path)
        perform("正在写入并校验 WAR…", work: { try session.save(changes: pending, to: destination, replace: replace) }) { saved in
            self.session = saved
            self.changes = [:]
            self.refreshEntries()
            self.savedNotice = "已保存 \(pending.count) 项修改：\(destination.lastPathComponent)"
        }
    }

    func revealSavedArchive() {
        guard savedNotice != nil, let url = session?.userURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func confirmDiscard() -> Bool {
        guard !isBusy else { return false }
        guard !changes.isEmpty else { return true }
        let dialog = NSAlert()
        dialog.messageText = "有 \(changes.count) 项修改尚未保存"
        dialog.informativeText = "放弃修改后，这些内容将从编辑器中移除。"
        dialog.addButton(withTitle: "继续编辑")
        dialog.addButton(withTitle: "放弃修改")
        return dialog.runModal() == .alertSecondButtonReturn
    }

    private func chooseFile(prompt: String) -> URL? {
        let panel = NSOpenPanel()
        panel.title = prompt
        panel.prompt = "选择"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func refreshEntries() {
        guard let session else { return }
        var allRows = session.archive.entries.map { entry in
            if entry.isDirectory { return EntryRow.directory(entry.path) }
            let change = changes[entry.path]
            return EntryRow(path: entry.path, size: change?.size ?? entry.size,
                            method: change == nil ? entry.methodLabel : "Stored", isRegular: entry.isRegular,
                            change: change == nil ? nil : .updated)
        }
        for change in changes.values where session.archive.byPath[change.path] == nil {
            allRows.append(EntryRow(path: change.path, size: change.size, method: "Stored", isRegular: true, change: .added))
        }
        setVisibleEntries(EntryTree(rows: allRows).visible(matching: query))
        updateWindow?()
    }

    private func show(_ error: Error) { alert = EditorAlert(message: error.localizedDescription) }

    private func perform<T: Sendable>(_ label: String, work: @escaping @Sendable () throws -> T,
                                      done: @escaping @MainActor (T) -> Void) {
        guard !isBusy else { return }
        activity = label
        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated, operation: work).value
                activity = nil
                done(result)
            } catch {
                activity = nil
                show(error)
            }
        }
    }
}
