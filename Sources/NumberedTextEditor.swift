import AppKit
import SwiftUI

struct NumberedTextEditor: NSViewRepresentable {
    @ObservedObject var request: TextRequest

    func makeCoordinator() -> Coordinator { Coordinator(request) }

    func makeNSView(context: Context) -> NumberedEditorView {
        let editor = NumberedEditorView(frame: NSRect(x: 0, y: 0, width: 640, height: 320))
        let scroll = editor.scroll
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        let text = NSTextView(usingTextLayoutManager: false)
        text.minSize = .zero
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        text.textContainer?.widthTracksTextView = true
        text.textContainerInset = NSSize(width: 5, height: 6)
        text.isRichText = false
        text.importsGraphics = false
        text.allowsUndo = true
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.isAutomaticSpellingCorrectionEnabled = false
        text.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        text.usesFindPanel = false
        text.setAccessibilityLabel("文件内容")
        text.string = request.text
        text.delegate = context.coordinator
        scroll.documentView = text
        editor.gutter.textView = text
        context.coordinator.gutter = editor.gutter
        editor.gutter.indexLines(in: text.string)
        request.search.textView = text
        return editor
    }

    func updateNSView(_ editor: NumberedEditorView, context: Context) {
        guard let text = editor.scroll.documentView as? NSTextView else { return }
        if !text.string.utf8.elementsEqual(request.text.utf8) {
            text.string = request.text
            Task { @MainActor in request.search.refresh() }
            text.undoManager?.removeAllActions(withTarget: text)
            editor.gutter.indexLines(in: text.string)
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        let request: TextRequest
        weak var gutter: LineNumberGutter?
        init(_ request: TextRequest) { self.request = request }

        func textDidChange(_ notification: Notification) {
            guard let text = notification.object as? NSTextView else { return }
            gutter?.indexLines(in: text.string)
            request.text = text.string
            if request.search.visible { request.search.refresh() }
        }
    }
}

final class NumberedEditorView: NSView {
    let scroll = NSScrollView()
    let gutter = LineNumberGutter()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        addSubview(gutter)
        addSubview(scroll)
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(gutter, selector: #selector(LineNumberGutter.viewportChanged),
            name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let width = min(gutter.columnWidth, bounds.width)
        gutter.frame = NSRect(x: 0, y: 0, width: width, height: bounds.height)
        scroll.frame = NSRect(x: width, y: 0, width: bounds.width - width, height: bounds.height)
        gutter.needsDisplay = true
    }
}

final class LineNumberGutter: NSView {
    weak var textView: NSTextView?
    private(set) var columnWidth: CGFloat = 32
    private var starts = [0]
    private var length = 0
    private let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    override var isFlipped: Bool { true }

    @objc func viewportChanged() { needsDisplay = true }

    func indexLines(in text: String) {
        starts = [0]
        var offset = 0
        var afterCR = false
        for unit in text.utf16 {
            offset += 1
            switch unit {
            case 10 where afterCR: starts[starts.count - 1] = offset
            case 10, 13, 0x2028, 0x2029: starts.append(offset)
            default: break
            }
            afterCR = unit == 13
        }
        length = offset
        let width = max(32, ceil((String(starts.count) as NSString).size(withAttributes: [.font: font]).width) + 14)
        if columnWidth != width {
            columnWidth = width
            superview?.needsLayout = true
        }
        needsDisplay = true
    }

    override func draw(_ rect: NSRect) {
        guard let text = textView, let layout = text.layoutManager,
              let container = text.textContainer else { return }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(rect: bounds).addClip()
        NSColor.textBackgroundColor.setFill()
        bounds.intersection(rect).fill()
        let origin = text.textContainerOrigin
        let visible = text.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = layout.glyphRange(forBoundingRect: visible, in: container)
        let chars = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        // Only line starts inside the viewport need labels. Wrapped continuations have none.
        var low = 0, high = starts.count
        while low < high {
            let mid = (low + high) / 2
            if starts[mid] < chars.location { low = mid + 1 } else { high = mid }
        }
        for line in low..<starts.count {
            let offset = starts[line]
            if offset > NSMaxRange(chars) { break }
            let fragment: NSRect
            if offset == length {
                fragment = layout.extraLineFragmentRect
            } else {
                let glyph = layout.glyphIndexForCharacter(at: offset)
                fragment = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            }
            let top = convert(NSPoint(x: 0, y: fragment.minY + origin.y), from: text).y
            let label = String(line + 1) as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.secondaryLabelColor]
            let size = label.size(withAttributes: attrs)
            let height = fragment.height > 0 ? fragment.height : layout.defaultLineHeight(for: text.font ?? font)
            label.draw(at: NSPoint(x: bounds.maxX - size.width - 6, y: top + (height - size.height) / 2), withAttributes: attrs)
        }
    }
}
