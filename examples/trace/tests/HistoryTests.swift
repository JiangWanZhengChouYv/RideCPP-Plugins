import Foundation

@main
struct HistoryTests {
    static func main() {
        let event = TraceEvent(kind: "snapshot", text: nil, frames: [], truncated: false)
        var history = History()
        for _ in 0..<420 { history.record(event, size: 500, replacing: false) }
        precondition(history.live && history.index == 299)
        precondition(history.discarded == 120 && history.bytes == 150_000)
        history.index -= 1
        precondition(!history.live && history.current != nil)
        history.index += 1
        history.record(event, size: 1000, replacing: true)
        precondition(history.index == 299 && history.discarded == 120 && history.bytes == 150_500)
        history.record(event, size: 8 * 1024 * 1024, replacing: false)
        precondition(history.index == 0 && history.discarded == 420)
        let page = ArrayPage(matrix: true, rows: 10, cols: 20, row: 4, col: 12, cells: [["7", nil]])
        precondition(page.value(4, 12) == "7")
        precondition(page.value(4, 13) == nil && page.value(3, 12) == nil && page.value(4, 11) == nil)
        print("History and page bounds passed")
    }
}
