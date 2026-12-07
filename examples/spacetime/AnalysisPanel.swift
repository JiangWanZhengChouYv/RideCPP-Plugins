import AppKit

/// A panel that shows the analysis, pinned to the editor's right edge.
///
/// Built with AppKit rather than handed a SwiftUI host: the plugin interface passes real
/// views, and a plain `NSView` is the smallest thing that can be placed and updated
/// without the host needing to know anything about it.
final class AnalysisPanel: NSView {

    private let title = NSTextField(labelWithString: "")
    private let summary = NSTextField(labelWithString: "")
    private let advice = NSTextField(labelWithString: "")
    private let list = NSTextField(wrappingLabelWithString: "")

    private var analysis: Analysis = .empty

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        layer?.borderColor = NSColor.separatorColor.cgColor
        layer?.borderWidth = 1
        layer?.cornerRadius = 6

        title.font = .systemFont(ofSize: 11, weight: .semibold)
        title.textColor = .secondaryLabelColor
        title.stringValue = "时空分析"

        summary.font = .monospacedSystemFont(ofSize: 20, weight: .semibold)
        summary.textColor = .labelColor

        advice.font = .systemFont(ofSize: 11)
        advice.textColor = .secondaryLabelColor
        advice.maximumNumberOfLines = 0
        advice.lineBreakMode = .byWordWrapping
        advice.preferredMaxLayoutWidth = 200

        // A wrapping label rather than a text view: the reasons are full sentences, and a
        // text view clips them at the panel edge unless its container size is kept in
        // sync by hand.
        list.font = .systemFont(ofSize: 10)
        list.textColor = .secondaryLabelColor
        list.maximumNumberOfLines = 0
        list.lineBreakMode = .byWordWrapping
        // Not selectable: a selectable label takes focus when clicked, and focus leaving
        // the editor is what makes Cmd-Z and Cmd-F stop working. The panel is a read-only
        // display, so there is nothing to select from it anyway.
        list.isSelectable = false

        for view in [title, summary, advice, list] { addSubview(view) }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// The panel is display-only: it must never take part in the responder chain or
    /// handle a click. A text field inside a panel that accepts focus swallows the first
    /// click and can leave the editor without focus — after which every menu shortcut
    /// beeps, because there is no responder for it.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }
    override var acceptsFirstResponder: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let pad: CGFloat = 10
        let width = bounds.width - pad * 2
        title.frame = NSRect(x: pad, y: pad, width: width, height: 14)
        summary.frame = NSRect(x: pad, y: pad + 18, width: width, height: 26)
        advice.frame = NSRect(x: pad, y: pad + 48, width: width, height: 56)
        list.frame = NSRect(x: pad, y: pad + 108, width: width,
                            height: max(0, bounds.height - pad - 108))
        list.preferredMaxLayoutWidth = width
        advice.preferredMaxLayoutWidth = width
    }

    /// Redraws for a new analysis.
    func update(_ analysis: Analysis) {
        self.analysis = analysis
        summary.stringValue = analysis.overall.label

        // The colour is the point: quadratic on a large input is the failure this panel
        // exists to catch, so it should be visible without reading the number.
        switch analysis.overall {
        case .constant, .logarithmic, .linear, .linearithmic:
            summary.textColor = .systemGreen
        case .quadratic:
            summary.textColor = .systemOrange
        case .cubic:
            summary.textColor = .systemRed
        }

        if analysis.safeSizes.isEmpty {
            advice.stringValue = "输入再小也很吃紧。"
        } else {
            let sizes = analysis.safeSizes.map { "\($0)" }.joined(separator: ", ")
            advice.stringValue = "约 1 秒内可承受：n ≤ \(sizes)\n超出这个范围大概会超时。"
        }

        let lines = analysis.findings.map { finding -> String in
            "L\(finding.line) \(finding.cost.label)\n  \(finding.reason)"
        }
        list.stringValue = lines.isEmpty
            ? "没有发现明显的高开销操作。\n\n注意：只看单行看不出的问题（比如算法本身选错了）不在这个分析的范围内。"
            : lines.joined(separator: "\n\n")
        needsLayout = true
    }
}
