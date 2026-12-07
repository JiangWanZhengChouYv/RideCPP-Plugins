import AppKit

/// The context the host passes to a plugin's UI entry point.
///
/// Field order is the ABI — the host builds this struct and hands over a pointer.
struct PluginUIContext {
    var window: UnsafeMutableRawPointer?
    var scrollView: UnsafeMutableRawPointer?
    var textView: UnsafeMutableRawPointer?
    var backdrop: UnsafeMutableRawPointer?
    /// Empty view beside the editor, sized by the host. This is the only place a plugin
    /// should put a panel.
    var panelHost: UnsafeMutableRawPointer?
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
    guard let panelPointer = context.panelHost,
          let textPointer = context.textView else { return 0 }

    let host = Unmanaged<NSView>.fromOpaque(panelPointer).takeUnretainedValue()
    let textView = Unmanaged<NSTextView>.fromOpaque(textPointer).takeUnretainedValue()
    let key = ObjectIdentifier(textView)

    // Replace a previous panel rather than stacking a second one: the host calls this
    // again whenever the plugin is reloaded.
    State.shared.panels[key]?.removeFromSuperview()

    // The host owns this strip and has already reserved width for it. Adding to the
    // window or the scroll view instead broke the text layout — the editor went blank —
    // so this view, and nothing else, is where a panel goes.
    let panel = AnalysisPanel(frame: .zero)
    host.addSubview(panel)
    panel.frame = host.bounds
    panel.autoresizingMask = [.width, .height]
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
