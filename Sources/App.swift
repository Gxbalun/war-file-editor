import AppKit
import SwiftUI

@main enum Launcher {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = EditorDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
        withExtendedLifetime(delegate) {}
    }
}

@MainActor final class EditorDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    let model = EditorModel()
    private var window: NSWindow?
    private var textWindow: NSWindow?
    private var confirmedClosing = false
    private var earlyURL: URL?

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMenu()
        let content = EditorView(model: model).accentColor(Color(nsColor: .systemTeal))
        let newWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 640),
                                 styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                 backing: .buffered, defer: false)
        newWindow.title = "WAR 文件编辑器"
        newWindow.contentViewController = NSHostingController(rootView: content)
        newWindow.contentMinSize = NSSize(width: 810, height: 480)
        newWindow.setContentSize(NSSize(width: 1000, height: 640))
        newWindow.center()
        newWindow.isReleasedWhenClosed = false
        newWindow.delegate = self
        model.updateWindow = { [weak self, weak newWindow] in
            guard let self, let newWindow else { return }
            newWindow.isDocumentEdited = !self.model.changes.isEmpty
            newWindow.representedURL = self.model.session?.userURL
        }
        model.updateTextWindow = { [weak self] request in self?.presentTextWindow(request) }
        window = newWindow
        newWindow.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if let url = earlyURL {
            earlyURL = nil
            model.open(url)
        }
    }

    private func presentTextWindow(_ request: TextRequest?) {
        guard let request, let window else {
            if let editor = textWindow {
                textWindow = nil
                window?.removeChildWindow(editor)
                editor.close()
                window?.makeKeyAndOrderFront(nil)
            }
            return
        }
        let editor = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 850, height: 560),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        let host = NSHostingController(rootView: EditTextView(model: model, request: request))
        host.sizingOptions = []
        editor.contentViewController = host
        editor.title = "编辑 · " + (request.path as NSString).lastPathComponent
        editor.contentMinSize = NSSize(width: 680, height: 330)
        editor.setContentSize(NSSize(width: 850, height: 560))
        editor.center()
        editor.setFrameAutosaveName("WARTextEditor")
        editor.isReleasedWhenClosed = false
        editor.delegate = self
        textWindow = editor
        window.addChildWindow(editor, ordered: .above)
        editor.makeKeyAndOrderFront(nil)
    }

    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        guard let path = filenames.first else {
            sender.reply(toOpenOrPrint: .failure)
            return
        }
        let url = URL(fileURLWithPath: path)
        if let window {
            window.makeKeyAndOrderFront(nil)
            model.open(url)
        } else {
            earlyURL = url
        }
        sender.reply(toOpenOrPrint: .success)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if sender === textWindow { model.cancelText(); return false }
        if model.hasSheet { textWindow?.makeKeyAndOrderFront(nil); return false }
        let allowed = model.confirmDiscard()
        if allowed { confirmedClosing = true }
        return allowed
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if confirmedClosing { return .terminateNow }
        if textWindow != nil { model.cancelText() }
        return !model.hasSheet && model.confirmDiscard() ? .terminateNow : .terminateCancel
    }

    private func installMenu() {
        let main = NSMenu()
        let application = NSMenuItem()
        main.addItem(application)
        let appMenu = NSMenu()
        application.submenu = appMenu
        appMenu.addItem(withTitle: "关于 WAR 文件编辑器", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏 WAR 文件编辑器", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "退出 WAR 文件编辑器", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let file = NSMenuItem()
        main.addItem(file)
        let fileMenu = NSMenu(title: "文件")
        file.submenu = fileMenu
        func addItem(_ title: String, action: Selector, key: String, modifiers: NSEvent.ModifierFlags = .command) {
            let item = fileMenu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.target = self
            item.keyEquivalentModifierMask = modifiers
        }
        addItem("打开 WAR…", action: #selector(openArchive), key: "o")
        addItem("保存 WAR…", action: #selector(saveArchive), key: "s")
        fileMenu.addItem(.separator())
        addItem("添加文件…", action: #selector(addFile), key: "i")
        addItem("替换文件…", action: #selector(replaceFile), key: "r")
        addItem("编辑文本…", action: #selector(editText), key: "e")
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

        let edit = NSMenuItem()
        main.addItem(edit)
        let edits = NSMenu(title: "编辑")
        edit.submenu = edits
        edits.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edits.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edits.addItem(.separator())
        edits.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edits.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edits.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edits.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edits.addItem(.separator())
        for (title, key, modifiers, action) in [
            ("查找…", "f", NSEvent.ModifierFlags.command, NSTextFinder.Action.showFindInterface),
            ("查找与替换…", "f", [.command, .option], .showReplaceInterface),
            ("查找下一处", "g", .command, .nextMatch),
            ("查找上一处", "G", [.command, .shift], .previousMatch)
        ] {
            let item = edits.addItem(withTitle: title, action: #selector(findText(_:)), keyEquivalent: key)
            item.target = self
            item.tag = action.rawValue
            item.keyEquivalentModifierMask = modifiers
        }
        NSApp.mainMenu = main
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(openArchive): return model.isInteractive
        case #selector(saveArchive):
            menuItem.title = editingText ? "应用当前文本修改" : "保存 WAR…"
            return editingText ? model.textRequest?.hasChanges == true : model.canSave
        case #selector(findText(_:)): return editingText && model.textRequest != nil
        case #selector(addFile): return model.isInteractive && model.session != nil
        case #selector(replaceFile): return model.isInteractive && model.selection?.isRegular == true
        case #selector(editText):
            return model.isInteractive && model.selection?.isRegular == true && (model.selection?.size ?? 0) <= WarArchive.textLimit
        default: return true
        }
    }

    @objc private func openArchive() { model.chooseArchive() }
    private var editingText: Bool { textWindow != nil && NSApp.keyWindow === textWindow }

    @objc private func findText(_ item: NSMenuItem) {
        guard editingText, let action = NSTextFinder.Action(rawValue: item.tag) else { return }
        model.textRequest?.find(action)
    }

    @objc private func saveArchive() {
        if editingText { model.applyCurrentText() }
        else { model.chooseSaveLocation() }
    }
    @objc private func addFile() { model.chooseNewFile() }
    @objc private func replaceFile() { model.chooseReplacement() }
    @objc private func editText() { model.editSelected() }
}
