import AppKit
import SwiftUI

@MainActor final class DocumentSearch: ObservableObject {
    weak var textView: NSTextView?
    @Published var query = "" { didSet { refresh() } }
    @Published var replacement = ""
    @Published private(set) var visible = false
    @Published var showsReplacement = false
    @Published private(set) var focusRequest = 0
    @Published private(set) var count = 0
    @Published private(set) var error: String?
    private var matches: [NSRange] = []

    func open(replace: Bool) {
        visible = true
        showsReplacement = replace
        refresh()
        focusRequest += 1
    }

    func close() {
        visible = false
        refresh()
        if let textView { textView.window?.makeFirstResponder(textView) }
    }

    func refresh() {
        matches.removeAll(keepingCapacity: visible)
        error = nil
        if visible, !query.isEmpty, let textView {
            let source = textView.string as NSString
            var start = 0
            while start < source.length {
                let match = source.range(of: query, options: .literal, range: NSRange(location: start, length: source.length - start))
                guard match.location != NSNotFound else { break }
                matches.append(match)
                start = NSMaxRange(match)
            }
        }
        count = matches.count
    }

    private func firstMatch(atOrAfter offset: Int) -> Int {
        var low = 0, high = matches.count
        while low < high {
            let mid = (low + high) / 2
            if matches[mid].location < offset { low = mid + 1 } else { high = mid }
        }
        return low
    }

    func move(backward: Bool = false) {
        guard visible else { open(replace: false); return }
        guard let textView, !matches.isEmpty else { return }
        let selected = textView.selectedRange()
        let next = firstMatch(atOrAfter: backward ? selected.location : NSMaxRange(selected))
        let index = backward ? (next + matches.count - 1) % matches.count : next % matches.count
        select(matches[index], in: textView)
    }

    private func select(_ range: NSRange, in text: NSTextView) {
        text.setSelectedRange(range)
        text.scrollRangeToVisible(range)
        text.showFindIndicator(for: range)
    }

    func replaceOne() {
        guard let text = textView, text.isEditable, !matches.isEmpty else { return }
        let index = firstMatch(atOrAfter: text.selectedRange().location) % matches.count
        let range = matches[index]
        text.setSelectedRange(range)
        text.breakUndoCoalescing()
        text.insertText(replacement, replacementRange: range)
        text.breakUndoCoalescing()
        if !matches.isEmpty { move() }
    }

    func replaceAll() {
        guard let text = textView, text.isEditable, !matches.isEmpty else { return }
        let source = text.string as NSString
        let outputLength = source.length + matches.count * (replacement.utf16.count - query.utf16.count)
        guard outputLength <= WarArchive.textLimit else {
            error = "全部替换后会超过 2 MiB 的编辑上限。"
            return
        }
        let fullRange = NSRange(location: 0, length: source.length)
        let output = source.replacingOccurrences(of: query, with: replacement, options: .literal, range: fullRange)
        text.breakUndoCoalescing()
        text.insertText(output, replacementRange: fullRange)
        text.breakUndoCoalescing()
    }
}

struct DocumentSearchBar: View {
    @ObservedObject var search: DocumentSearch
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                TextField("查找内容", text: $search.query).focused($searchFocused).onSubmit { search.move() }
                Text("共 \(search.count) 处").monospacedDigit().foregroundStyle(.secondary)
                Button("上一处") { search.move(backward: true) }.disabled(search.count == 0)
                Button("下一处") { search.move() }.disabled(search.count == 0)
                Toggle("替换", isOn: $search.showsReplacement).toggleStyle(.checkbox)
                Button("完成", action: search.close).keyboardShortcut(.cancelAction)
            }
            if search.showsReplacement {
                HStack {
                    TextField("替换为", text: $search.replacement)
                    Button("替换一处", action: search.replaceOne).disabled(search.count == 0)
                    Button("全部替换", action: search.replaceAll).disabled(search.count == 0)
                }
            }
            if let error = search.error { Text(error).foregroundStyle(.red) }
        }
        .textFieldStyle(.roundedBorder)
        .onAppear { searchFocused = true }
        .onChange(of: search.focusRequest) { _ in searchFocused = true }
    }
}
