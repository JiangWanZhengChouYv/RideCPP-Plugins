import AppKit
import SwiftUI

// The descriptor's UI capability is v1. The host passes a separately versioned context.
struct UIContext {
    var window, scroll, text, backdrop, panel: UnsafeMutableRawPointer?
    var version: Int
    var path: UnsafePointer<CChar>?
}

private let descriptor = strdup(#"{"abi":{"entry":1,"ui":1}}"#)!
private var driver: URL?
private var panels: [ObjectIdentifier: TracePanel] = [:]
private var cleanup: Timer?
private var observers: [NSObjectProtocol] = []

@_cdecl("ridecpp_plugin_entry")
public func entry() -> UnsafePointer<CChar>? { UnsafePointer(descriptor) }

@_cdecl("ridecpp_plugin_environment")
public func environment(_ raw: UnsafePointer<CChar>?) {
    guard let raw, let info = try? JSONDecoder().decode([String: String].self,
          from: Data(String(cString: raw).utf8)), let directory = info["directory"] else { return }
    driver = URL(fileURLWithPath: directory).appendingPathComponent("driver.py")
}

@_cdecl("ridecpp_plugin_ui")
public func attach(_ raw: UnsafeRawPointer?) -> Int32 {
    guard let raw, Thread.isMainThread else { return 0 }
    let pointer = raw.assumingMemoryBound(to: UIContext.self)
    guard pointer.pointee.version >= 3, let slot = pointer.pointee.panel,
          let text = pointer.pointee.text else { return 0 }
    let editor = Unmanaged<NSTextView>.fromOpaque(text).takeUnretainedValue()
    let host = Unmanaged<NSView>.fromOpaque(slot).takeUnretainedValue()
    let key = ObjectIdentifier(editor)
    if let old = panels[key], old.model.editor !== editor {
        old.detach()
        panels[key] = nil
    }
    let panel = panels[key] ?? TracePanel(editor: editor)
    panels[key] = panel
    panel.model.bind(path: pointer.pointee.path.map { String(cString: $0) }, driver: driver)
    if panel.superview !== host {
        panel.removeFromSuperview()
        host.addSubview(panel)
    }
    panel.frame = host.bounds
    panel.autoresizingMask = [.width, .height]
    if cleanup == nil {
        // Changing tabs dismantles the container, but the document keeps its editor alive.
        cleanup = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in
            for (id, panel) in panels {
                if panel.model.editor == nil {
                    panel.detach()
                    panels[id] = nil
                } else {
                    panel.model.checkVisibility()
                }
            }
        }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSApplication.willTerminateNotification,
                               object: nil, queue: .main) { _ in teardown() },
            center.addObserver(forName: Notification.Name("RideCPP.pluginEditorDidAttach"),
                               object: nil, queue: .main) { note in
                guard let view = note.object as? NSTextView,
                      note.userInfo?["pluginID"] as? String == "com.ridecpp.trace" else { return }
                panels[ObjectIdentifier(view)]?.model.receivesCloseEvents = true
            },
            center.addObserver(forName: Notification.Name("RideCPP.pluginEditorWillClose"),
                               object: nil, queue: .main) { note in
                guard let view = note.object as? NSTextView else { return }
                panels.removeValue(forKey: ObjectIdentifier(view))?.detach()
            }
        ]
    }
    return 1
}

@_cdecl("ridecpp_plugin_ui_teardown")
public func teardown() {
    cleanup?.invalidate()
    cleanup = nil
    observers.forEach { NotificationCenter.default.removeObserver($0) }
    observers.removeAll()
    for panel in panels.values { panel.detach() }
    panels.removeAll()
}

final class TracePanel: NSView {
    let model: TraceModel

    init(editor: NSTextView) {
        model = TraceModel(editor: editor)
        super.init(frame: .zero)
        model.panel = self
        let content = NSHostingView(rootView: TraceView(model: model))
        content.sizingOptions = []
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        addSubview(content)
    }

    required init?(coder: NSCoder) { nil }

    func detach() {
        model.dispose()
        removeFromSuperview()
    }
}
