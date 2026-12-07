import AppKit

/// The context the host passes to a plugin's UI entry point.
///
/// Field order is the ABI — the host builds this struct and hands over a pointer.
struct PluginUIContext {
    var window: UnsafeMutableRawPointer?
    var scrollView: UnsafeMutableRawPointer?
    var textView: UnsafeMutableRawPointer?
    var backdrop: UnsafeMutableRawPointer?
<<<<<<< HEAD
    /// Empty view beside the editor, sized by the host. This is the only place a plugin
    /// should put a panel.
    var panelHost: UnsafeMutableRawPointer?
=======
>>>>>>> origin/main
    var version: Int
}

private func copyOut(_ text: String) -> UnsafePointer<CChar>? {
    let buffer = UnsafeMutablePointer<CChar>.allocate(capacity: text.utf8.count + 1)
    _ = text.withCString { strcpy(buffer, $0) }
    return UnsafePointer(buffer)
}

/// State that has to outlive the entry call.
///
/// The host keeps the plugin loaded, but nothing else holds these objects: the panel is
/// retained by its superview and the observer by the notification centre, and these
/// references are so the plugin can update and remove them.
private final class State {
    static let shared = State()
    var panels: [ObjectIdentifier: AnalysisPanel] = [:]
    var observers: [ObjectIdentifier: NSObjectProtocol] = [:]

    /// Debounce: analysing on every keystroke would re-scan the whole file per character.
    var pending: [ObjectIdentifier: DispatchWorkItem] = [:]
}

@_cdecl("ridecpp_plugin_entry")
public func ridecppPluginEntry() -> UnsafePointer<CChar>? {
    copyOut(#"{"abi":{"entry":1,"ui":1}}"#)
}

/// Places the analysis panel beside the editor and keeps it current.
@_cdecl("ridecpp_plugin_ui")
public func ridecppPluginUI(_ raw: UnsafeRawPointer?) -> Int32 {
    guard let raw else { return 0 }
    let context = raw.assumingMemoryBound(to: PluginUIContext.self).pointee
<<<<<<< HEAD
    guard let panelPointer = context.panelHost,
          let textPointer = context.textView else { return 0 }

    let host = Unmanaged<NSView>.fromOpaque(panelPointer).takeUnretainedValue()
=======
    guard let windowPointer = context.window,
          let textPointer = context.textView else { return 0 }

    let window = Unmanaged<NSWindow>.fromOpaque(windowPointer).takeUnretainedValue()
>>>>>>> origin/main
    let textView = Unmanaged<NSTextView>.fromOpaque(textPointer).takeUnretainedValue()
    let key = ObjectIdentifier(textView)

    // Replace a previous panel rather than stacking a second one: the host calls this
    // again whenever the plugin is reloaded.
    State.shared.panels[key]?.removeFromSuperview()

<<<<<<< HEAD
    // The host owns this strip and has already reserved width for it. Adding to the
    // window or the scroll view instead broke the text layout — the editor went blank —
    // so this view, and nothing else, is where a panel goes.
    let panel = AnalysisPanel(frame: .zero)
    host.addSubview(panel)
    panel.frame = host.bounds
    panel.autoresizingMask = [.width, .height]
=======
    // The window's content view *is* the editor's scroll view here, so the panel goes
    // into the scroll view's clip view — the part that does not scroll — and is placed
    // by frame in that space. Pinning to the document view would make it scroll away.
    guard let clip = window.contentView else { return 0 }
    let panel = AnalysisPanel(frame: .zero)
    clip.addSubview(panel)
    panel.frame = NSRect(x: clip.bounds.maxX - 252, y: 12, width: 240, height: 280)
    panel.autoresizingMask = [.minXMargin]
>>>>>>> origin/main
    State.shared.panels[key] = panel

    /// Re-analyses after a short pause, so typing does not trigger a scan per key.
    func refresh() {
        State.shared.pending[key]?.cancel()
        let work = DispatchWorkItem { [weak textView, weak panel] in
            guard let textView, let panel else { return }
            panel.update(ComplexityAnalyzer.analyze(textView.string))
        }
        State.shared.pending[key] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    // Analyse now, and again whenever the text changes. The notification is what the
    // host's text view posts for every edit, which is more reliable than polling.
    refresh()
    if let existing = State.shared.observers[key] {
        NotificationCenter.default.removeObserver(existing)
    }
    let observer = NotificationCenter.default.addObserver(
        forName: NSText.didChangeNotification, object: textView, queue: .main) { _ in
        refresh()
    }
    State.shared.observers[key] = observer

<<<<<<< HEAD
=======
    window.title = window.title
>>>>>>> origin/main
    return 1
}

/// Removes the panel and its observer.
@_cdecl("ridecpp_plugin_ui_teardown")
public func ridecppPluginUITeardown() {
    for (key, panel) in State.shared.panels {
        State.shared.pending[key]?.cancel()
        if let observer = State.shared.observers[key] {
            NotificationCenter.default.removeObserver(observer)
        }
        panel.removeFromSuperview()
    }
    State.shared.panels.removeAll()
    State.shared.observers.removeAll()
}
