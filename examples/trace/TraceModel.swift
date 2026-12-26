import AppKit
import SwiftUI

/// Separate from the editor's text storage, temporary attributes and selection.
private final class LineMarker: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.systemOrange.withAlphaComponent(0.17).setFill()
        bounds.fill()
        NSColor.systemOrange.setFill()
        NSRect(x: 0, y: 0, width: 3, height: bounds.height).fill()
    }
}

final class TraceModel: ObservableObject {
    weak var editor: NSTextView?
    weak var panel: NSView?
    private var driver: URL?
    private var observer: NSObjectProtocol?
    private var session: Session?
    private var playback: Timer?
    private var pendingPage = false
    private var lineStarts = [Int]()
    private let marker = LineMarker()
    private var shown = false
    private var detachedAt: TimeInterval?
    var receivesCloseEvents = false
    private var revision = 0
    @Published private(set) var path: String?
    @Published private(set) var history = History()
    @Published private(set) var status = ""
    @Published private(set) var output = ""
    @Published private(set) var running = false
    @Published private(set) var busy = false
    @Published private(set) var playing = false
    @Published private(set) var eof = false
    @Published var selected = 0
    @Published var initialInput = ""
    @Published var input = ""
    @Published var speed = 1.0
    @Published var folded = Set<String>()
    @Published var pinned = Set<String>()

    var frames: [Frame] { history.current?.frames ?? [] }
    var frame: Frame? { frames.indices.contains(selected) ? frames[selected] : frames.first }
    var canStep: Bool { running && history.live && !busy }
    var filename: String { path.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "未保存" }

    init(editor: NSTextView) {
        self.editor = editor
        observer = NotificationCenter.default.addObserver(forName: NSText.didChangeNotification,
                                                          object: editor, queue: .main) { [weak self] _ in
            guard let self, self.running || !self.history.steps.isEmpty else { return }
            self.stop("源码已修改，请保存后重新推演。")
        }
    }

    func bind(path: String?, driver: URL?) {
        self.driver = driver
        if self.path != path {
            stop("")
            self.path = path
            initialInput = ""
        }
    }

    func dispose() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        stop("")
    }

    func start() {
        guard let editor, let path, ["cpp", "cxx", "cc", "c++", "cp", "C"].contains((path as NSString).pathExtension),
              FileManager.default.fileExists(atPath: path) else {
            status = "请先保存并打开 C++ 源文件。"
            return
        }
        guard let driver, FileManager.default.isReadableFile(atPath: driver.path) else {
            status = "未找到 driver.py，请重新安装推演插件。"
            return
        }
        stop("正在编译…")
        let test = Bundle.main.bundleIdentifier == "com.ridecpp.RideCPPTest"
            || Bundle.main.bundleURL.lastPathComponent.lowercased() == "ridecpp-test.app"
            || Bundle.main.bundleURL.path.contains("/Build/Products/Debug/")
        let settings = (test ? UserDefaults(suiteName: "com.ridecpp.RideCPPTest") : nil) ?? .standard
        let needsNewline = !initialInput.isEmpty && !initialInput.hasSuffix("\n")
        let config = ["path": path, "compiler": settings.string(forKey: "build.compilerPath") ?? "/usr/bin/clang++",
                      "standard": settings.string(forKey: "build.standard") ?? "c++17",
                      "flags": settings.string(forKey: "build.extraFlags") ?? "",
                      "arguments": settings.string(forKey: "build.runArguments") ?? "",
                      "input": needsNewline ? initialInput + "\n" : initialInput]
        // Only the saved file is compiled. Ignore real inlay attachments for the equality check.
        let storage = editor.textStorage
        let text = NSMutableString(string: storage?.string ?? "")
        storage?.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length),
                                    options: .reverse) { attachment, range, _ in
            if attachment != nil { text.deleteCharacters(in: range) }
        }
        let worker = Session(driver: driver)
        session = worker
        detachedAt = nil
        running = true
        busy = true
        worker.run(configuration: config, source: text as String) { [weak self, weak worker] event, size in
            guard let self, let worker, self.session === worker else { return }
            self.receive(event, size: size)
        }
    }

    private func receive(_ event: TraceEvent, size: Int) {
        switch event.kind {
        case "output": output += event.text ?? ""
        case "launch": status = "正在启动 LLDB…"
        case "snapshot":
            revision += 1
            history.record(event, size: size, replacing: pendingPage)
            if !pendingPage { selected = 0 }
            pendingPage = false
            busy = false
            status = ""
            locate()
            schedule()
        default:
            finish(event.text ?? "推演已停止")
        }
    }

    private func finish(_ message: String) {
        pause()
        revision += 1
        session?.stop()
        session = nil
        running = false
        busy = false
        pendingPage = false
        status = message
        marker.removeFromSuperview()
    }

    func stop(_ message: String = "") {
        finish(message)
        history = History()
        selected = 0
        output = ""
        input = ""
        eof = false
        lineStarts.removeAll()
        pinned.removeAll()
        folded.removeAll()
    }

    func step(_ action: String = "next") {
        guard canStep else { return }
        busy = true
        revision += 1
        let token = revision
        session?.send(["action": action])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
            guard let self, self.revision == token, self.busy else { return }
            self.status = "执行中 · 如需输入，请在下方发送"
        }
    }

    func page(_ variable: Variable, row: Int, col: Int) {
        guard canStep, !playing else { return }
        pendingPage = true
        busy = true
        session?.send(["action": "page", "key": variable.key, "row": row, "col": col])
    }

    func submit(end: Bool) {
        guard running, history.live, !eof else { return }
        if end {
            session?.send(["action": "eof"])
            eof = true
        } else {
            session?.send(["action": "input", "text": input + "\n"])
            input = ""
        }
    }

    func pause() {
        playback?.invalidate()
        playback = nil
        playing = false
    }

    func play() {
        guard canStep else { return }
        playing = true
        step()
    }

    private func schedule() {
        guard playing else { return }
        playback?.invalidate()
        playback = Timer.scheduledTimer(withTimeInterval: 0.65 / speed, repeats: false) { [weak self] _ in
            self?.checkVisibility()
            if self?.playing == true { self?.step() }
        }
    }

    func seek(_ index: Int) {
        guard !busy, history.steps.indices.contains(index) else { return }
        pause()
        history.index = index
        selected = 0
        locate()
    }

    func previous(_ variable: Variable) -> Variable? {
        guard history.index > 0, let frame else { return nil }
        return history.steps[history.index - 1].event.frames?
            .first { $0.key == frame.key }?.variables.first { $0.key == variable.key }
    }

    // Older hosts keep closed text views alive and don't announce tab closure.
    // Limit debugger lifetime only while the *editor* is detached, never while the
    // user is looking at another plugin in the same editor.
    func checkVisibility(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        if !receivesCloseEvents && editor?.window == nil {
            let start = detachedAt ?? now
            detachedAt = start
            if running && now - start >= 30 {
                finish("文档已离开窗口 30 秒，调试已结束。可回看或重新推演。")
            }
        } else {
            detachedAt = nil
        }
        let visible = panel?.window != nil && panel?.isHiddenOrHasHiddenAncestor == false
            && editor?.window != nil && (panel?.bounds.width ?? 0) > 0
        if !visible && playing { pause() }
        if visible != shown {
            shown = visible
            if visible { locate() } else { marker.removeFromSuperview() }
        }
    }

    private func locate() {
        guard shown, running || !history.live, let line = frames.first?.line, line > 0,
              let editor, let manager = editor.layoutManager, let container = editor.textContainer else {
            marker.removeFromSuperview()
            return
        }
        let text = editor.string as NSString
        if lineStarts.isEmpty { lineStarts = [0] }
        while lineStarts.count < line, let start = lineStarts.last, start < text.length {
            lineStarts.append(NSMaxRange(text.lineRange(for: NSRange(location: start, length: 0))))
        }
        guard line <= lineStarts.count, lineStarts[line - 1] < text.length else { return }
        let range = NSRange(location: lineStarts[line - 1], length: 1)
        editor.scrollRangeToVisible(range)
        manager.ensureLayout(forCharacterRange: range)
        let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let rect = manager.boundingRect(forGlyphRange: glyphs, in: container)
        marker.frame = NSRect(x: 0, y: rect.minY + editor.textContainerOrigin.y,
                              width: editor.bounds.width, height: max(1, rect.height))
        marker.autoresizingMask = [.width]
        if marker.superview == nil { editor.addSubview(marker) }
    }
}
