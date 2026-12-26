import AppKit

/// Test the model directly without driving a window or changing any installed app.
@main
struct SessionTests {
    static func wait(_ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(15)
        while !condition() && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        precondition(condition(), "Timed out waiting for the debugger")
    }

    static func checkDetachedEditor(_ model: TraceModel) {
        model.receivesCloseEvents = true
        model.checkVisibility(now: 0)
        model.checkVisibility(now: 60)
        precondition(model.running)
        model.receivesCloseEvents = false
        model.checkVisibility(now: 1)
        model.checkVisibility(now: 32)
        precondition(!model.running && model.history.steps.count == 2)
    }

    static func main() throws {
        _ = NSApplication.shared
        let editor = NSTextView()
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let source = root.appendingPathComponent("tests/sum.cpp")
        let driver = root.appendingPathComponent("driver.py")
        let model = TraceModel(editor: editor)
        model.bind(path: source.path, driver: driver)
        editor.string = "// unsaved"
        model.start()
        wait { !model.running }
        precondition(model.status.contains("保存"))
        editor.string = try String(contentsOf: source, encoding: .utf8)
        model.initialInput = "3"
        model.start()
        wait { !model.busy }
        precondition(model.frame?.line == 7, model.status)
        model.step()
        wait { !model.busy }
        precondition(model.frame?.line == 8)
        model.bind(path: source.path, driver: driver)
        precondition(model.history.steps.count == 2)
        model.seek(0)
        precondition(!model.canStep)
        model.step()
        precondition(model.history.steps.count == 2 && model.frame?.line == 7)
        model.seek(1)
        precondition(model.canStep)
        checkDetachedEditor(model)
        model.start()
        wait { !model.busy }
        for _ in 0..<32 where model.running {
            model.step()
            wait { !model.busy }
        }
        precondition(!model.running && model.output == "15\n", model.status)
        model.seek(0)
        model.seek(model.history.steps.count - 1)
        precondition(model.output == "15\n")
        model.start()
        wait { !model.busy }
        NotificationCenter.default.post(name: NSText.didChangeNotification, object: editor)
        precondition(!model.running && model.history.steps.isEmpty)
        model.dispose()
        print("Session lifecycle, edits, history and output passed")
    }
}
