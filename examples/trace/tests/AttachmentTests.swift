import AppKit

/// Exercise the entry points and real debugger workers without presenting windows.
@main
struct AttachmentTests {
    static func mount(_ editor: NSTextView, in host: NSView, path: String) -> TracePanel {
        let result = path.withCString { string in
            var context = UIContext(window: nil, scroll: nil, text: Unmanaged.passUnretained(editor).toOpaque(),
                                    backdrop: nil, panel: Unmanaged.passUnretained(host).toOpaque(),
                                    version: 3, path: string)
            return withUnsafePointer(to: &context) { attach($0) }
        }
        precondition(result == 1 && host.subviews.count == 1)
        NotificationCenter.default.post(name: Notification.Name("RideCPP.pluginEditorDidAttach"),
                                        object: editor, userInfo: ["pluginID": "com.ridecpp.trace"])
        guard let panel = host.subviews.first as? TracePanel else { fatalError("Missing panel") }
        precondition(panel.model.receivesCloseEvents)
        return panel
    }

    static func main() throws {
        _ = NSApplication.shared
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let source = root.appendingPathComponent("tests/sum.cpp")
        let settings = try JSONEncoder().encode(["directory": root.path])
        guard let payload = String(data: settings, encoding: .utf8) else { fatalError("Invalid environment") }
        payload.withCString { environment($0) }
        let first = NSTextView()
        let second = NSTextView()
        first.string = try String(contentsOf: source, encoding: .utf8)
        second.string = first.string
        let hosts = [NSView(), NSView(), NSView()]
        let left = mount(first, in: hosts[0], path: source.path)
        let right = mount(second, in: hosts[1], path: source.path)
        left.model.start()
        right.model.start()
        let deadline = Date().addingTimeInterval(15)
        while (left.model.busy || right.model.busy) && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        precondition(left.model.canStep && right.model.canStep)
        precondition(mount(first, in: hosts[2], path: source.path) === left)
        precondition(hosts[0].subviews.isEmpty && left.model.canStep)
        NotificationCenter.default.post(name: Notification.Name("RideCPP.pluginEditorWillClose"), object: first)
        precondition(left.superview == nil && !left.model.running && right.model.canStep)
        teardown()
        precondition(right.superview == nil && !right.model.running)
        teardown()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        print("Two live sessions, reattachment, single close and global teardown passed")
    }
}
