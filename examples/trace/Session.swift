import Foundation

struct TraceEvent: Decodable {
    let kind: String
    let text: String?
    let frames: [Frame]?
    let truncated: Bool?
}

struct Frame: Decodable {
    let key, name: String
    let line: Int
    let variables: [Variable]
    let limited: Bool?
}

struct Variable: Decodable {
    let key, name, type: String
    let value: String?
    let grid: ArrayPage?
}

struct ArrayPage: Decodable {
    let matrix: Bool
    let rows, cols, row, col: Int
    let cells: [[String?]]

    func value(_ index: Int, _ column: Int) -> String? {
        guard cells.indices.contains(index - row), cells[index - row].indices.contains(column - col) else { return nil }
        return cells[index - row][column - col]
    }
}

struct History {
    private(set) var steps: [(event: TraceEvent, size: Int)] = []
    private(set) var bytes = 0
    private(set) var discarded = 0
    var index = 0
    var live: Bool { index == steps.count - 1 }
    var current: TraceEvent? { steps.indices.contains(index) ? steps[index].event : nil }

    mutating func record(_ event: TraceEvent, size: Int, replacing: Bool) {
        if replacing, let previous = steps.popLast() { bytes -= previous.size }
        steps.append((event, size))
        bytes += size
        while steps.count > 300 || (bytes > 8 * 1024 * 1024 && steps.count > 1) {
            bytes -= steps.removeFirst().size
            discarded += 1
        }
        index = steps.count - 1
    }
}

/// Serial writes, independent blocking reads. Closing stdin also cancels a blocked inferior.
final class Session {
    private let process = Process()
    private let commands = Pipe()
    private let output = Pipe()
    private let writer = DispatchQueue(label: "com.ridecpp.trace.input")
    private let reader = DispatchQueue(label: "com.ridecpp.trace.events")
    private var cancelled = false

    init(driver: URL) {
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-I", "-u", driver.path]
        process.standardInput = commands
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        _ = fcntl(commands.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
    }

    func run(configuration: [String: String], source: String,
             receive: @escaping (TraceEvent, Int) -> Void) {
        reader.async { [self] in
            func fail(_ message: String) {
                DispatchQueue.main.async {
                    receive(TraceEvent(kind: "error", text: message, frames: nil, truncated: nil), 0)
                }
            }
            guard let path = configuration["path"],
                  let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                  let saved = String(data: data, encoding: .utf8) else {
                return fail("请先将文件保存为 UTF-8，再重新打开。")
            }
            let normalized = saved.hasPrefix("\u{feff}") ? String(saved.dropFirst()) : saved
            guard normalized.replacingOccurrences(of: "\r\n", with: "\n").utf8.elementsEqual(
                source.replacingOccurrences(of: "\r\n", with: "\n").utf8) else {
                return fail("源码与磁盘不同，请先保存再推演。")
            }
            do {
                try writer.sync {
                    guard !cancelled else { return }
                    try process.run()
                    write(configuration)
                }
                guard process.processIdentifier > 0 else { return }
                var buffer = Data()
                let decoder = JSONDecoder()
                while true {
                    let block = output.fileHandleForReading.availableData
                    if block.isEmpty { break }
                    buffer.append(block)
                    while let end = buffer.firstIndex(of: 10) {
                        let line = buffer[..<end]
                        let event = try decoder.decode(TraceEvent.self, from: line)
                        let size = line.count
                        buffer.removeSubrange(...end)
                        DispatchQueue.main.async { receive(event, size) }
                    }
                }
                fail("调试进程已断开，请检查 Xcode、Python 3 和 LLDB。")
            } catch {
                fail("无法启动或读取调试进程 · " + error.localizedDescription)
            }
        }
    }

    private func write(_ command: [String: Any]) {
        guard !cancelled, var data = try? JSONSerialization.data(withJSONObject: command) else { return }
        data.append(10)
        try? commands.fileHandleForWriting.write(contentsOf: data)
    }

    func send(_ command: [String: Any]) {
        writer.async { [self] in write(command) }
    }

    func stop() {
        writer.async { [self] in
            guard !cancelled else { return }
            cancelled = true
            try? commands.fileHandleForWriting.close()
            writer.asyncAfter(deadline: .now() + 3) { [process] in
                if process.isRunning { process.terminate() }
            }
        }
    }
}
