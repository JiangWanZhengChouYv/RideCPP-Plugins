import Foundation

/// How expensive an operation is, as a growth class.
enum Cost: Int, Comparable, CaseIterable {
    case constant = 0
    case logarithmic = 1
    case linear = 2
    case linearithmic = 3
    case quadratic = 4
    case cubic = 5

    static func < (lhs: Cost, rhs: Cost) -> Bool { lhs.rawValue < rhs.rawValue }

    var label: String {
        switch self {
        case .constant: return "O(1)"
        case .logarithmic: return "O(log n)"
        case .linear: return "O(n)"
        case .linearithmic: return "O(n log n)"
        case .quadratic: return "O(n²)"
        case .cubic: return "O(n³)"
        }
    }

    /// What one level of loop nesting does to this cost.
    ///
    /// A linear operation in a loop is quadratic; that multiplication is the whole
    /// point of the analysis, because it is where algorithm problems actually fail —
    /// `substr` on its own is fine, `substr` inside a loop is the classic timeout.
    func insideLoop() -> Cost {
        switch self {
        case .constant: return .constant
        case .logarithmic: return .logarithmic
        case .linear: return .quadratic
        case .linearithmic: return .quadratic
        case .quadratic, .cubic: return .cubic
        }
    }
}

/// One expensive line, with where it is and why it costs what it does.
struct Finding: Equatable {
    let line: Int
    let text: String
    let cost: Cost
    let reason: String
}

/// The result of looking at a file.
struct Analysis {
    let overall: Cost
    let findings: [Finding]
    /// Largest loop nesting depth seen.
    let maxLoopDepth: Int
    /// Data sizes this would survive, in seconds, given a rough operations-per-second.
    let safeSizes: [Int]

    static let empty = Analysis(overall: .constant, findings: [], maxLoopDepth: 0, safeSizes: [])
}

/// Estimates time complexity from source text alone.
///
/// Not a compiler and not a profiler: it looks for the operations that dominate, and
/// for how deeply nested they are. That is enough to answer the question a contest
/// problem asks — "will this finish in time at the input size I have?" — and it works
/// on code that does not compile yet, which is exactly when the answer is useful.
enum ComplexityAnalyzer {

    /// How many operations per second a rough judge allows.
    ///
    /// Deliberately conservative: real judges are faster, but a solution that only
    /// passes by a factor of two is not one to submit with confidence.
    static let operationsPerSecond = 1e8

    /// Operations that cost more than a plain statement.
    static let costy: [(pattern: String, cost: Cost, why: String)] = [
        // Matched without the parenthesis: `sort (a, b)` is the same call with a space,
        // and requiring `sort(` silently missed it — the panel then reported O(n) for
        // code that clearly sorts.
        ("sort", .linearithmic, "排序"),
        ("stable_sort(", .linearithmic, "排序"),
        ("lower_bound(", .logarithmic, "二分查找"),
        ("upper_bound(", .logarithmic, "二分查找"),
        ("binary_search(", .logarithmic, "二分查找"),
        (".erase(", .linear, "erase 要搬移后面的元素"),
        ("substr(", .linear, "substr 复制了整个子串"),
        (".insert(", .linear, "中间插入要搬移元素"),
        (".find(", .linear, "线性查找"),
        ("reverse(", .linear, "整体反转"),
        ("memset(", .linear, "按字节填充"),
        ("fill(", .linear, "整体填充"),
        ("copy(", .linear, "整体复制"),
        ("accumulate(", .linear, "遍历求和"),
    ]

    /// Calls worth mentioning even though they are cheap, because seeing them tells
    /// the reader the analysis noticed the right kind of code.
    static let neutral: [(pattern: String, why: String)] = [
        ("unordered_map", "哈希表，单次 O(1)"),
        ("unordered_set", "哈希表，单次 O(1)"),
        ("priority_queue", "二叉堆，单次 O(log n)"),
        ("map<", "红黑树，单次 O(log n)"),
        ("set<", "红黑树，单次 O(log n)"),
        ("queue<", "队列，单次 O(1)"),
        ("stack<", "栈，单次 O(1)"),
    ]

    static func analyze(_ source: String) -> Analysis {
        let lines = source.components(separatedBy: "\n")
        let depths = loopDepths(lines)

        var findings: [Finding] = []
        var sortCost: Cost?
        var maxDepth = 0

        for (index, raw) in lines.enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("//") else { continue }
            let depth = index < depths.count ? depths[index] : 0
            maxDepth = max(maxDepth, depth)
            for entry in costy where line.contains(entry.pattern) {
                var cost = entry.cost
                for _ in 0..<depth { cost = cost.insideLoop() }
                if cost == .linearithmic { sortCost = max(sortCost ?? .constant, cost) }
                findings.append(Finding(
                    line: index + 1,
                    text: line,
                    cost: cost,
                    reason: depth > 0
                        ? "\(entry.why)，而且这行在 \(depth) 层循环里"
                        : entry.why))
            }
        }

        var overall: Cost
        switch maxDepth {
        case 0: overall = .constant
        case 1: overall = .linear
        case 2: overall = .quadratic
        default: overall = .cubic
        }
        if let sortCost { overall = max(overall, sortCost) }
        for finding in findings { overall = max(overall, finding.cost) }

        return Analysis(overall: overall, findings: findings, maxLoopDepth: maxDepth,
                        safeSizes: safeSizes(for: overall))
    }

    /// How many loops enclose each line, counting any loop the line opens itself.
    ///
    /// Braces decide the nesting, but they arrive in two shapes and both have to work:
    /// `for (...) {` on one line (K&R) and the brace alone on the next (Allman). A brace
    /// on its own line belongs to whatever is waiting for it, so the pending state is
    /// tracked separately from the open-block count — treating it as an ordinary
    /// statement made every Allman-style nested loop count as depth 1.
    ///
    /// Every loop is counted, not only the ones with braces: `for (a) for (b) stmt;` is
    /// two levels, while two separate one-line loops are one each.
    /// How many *loops* enclose each line.
    ///
    /// Blocks are tracked only so braces balance. A function body is a block, not a loop,
    /// and must not multiply the cost of what is inside it — counting `main`'s brace as a
    /// level turned a `sort` in `main` into "sort inside a loop" and O(n log n) into O(n²).
    ///
    /// Both brace styles count: `for (...) {` on one line (K&R) and the brace alone on the
    /// next (Allman). A brace on its own line belongs to whatever is waiting for it, which
    /// is why the pending state is tracked separately — treating it as an ordinary
    /// statement made every Allman-style nested loop count as one level.
    static func loopDepths(_ lines: [String]) -> [Int] {
        var depths: [Int] = []
        var loopDepth = 0
        // Blocks open right now, and which of them were opened by a loop.
        var openBlocks = 0
        var loopBlocks: [Int] = []
        // Loops whose body has not begun yet.
        var pending = 0

        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("//") {
                depths.append(loopDepth)
                continue
            }
            let opensLoop = Self.opensLoop(line)
            let opens = raw.filter { $0 == "{" }.count
            let closes = raw.filter { $0 == "}" }.count

            // This line sits inside every loop already open, plus its own.
            depths.append(loopDepth + (opensLoop ? 1 : 0))

            // A plain `{` on its own line opens the body of the loop above it, so it
            // converts that pending level into an open block without adding a second.
            if line == "{" && pending > 0 {
                pending -= 1
                loopDepth += 1
                openBlocks += 1
                loopBlocks.append(openBlocks)
                continue
            }
            if line == "}" {
                openBlocks = max(0, openBlocks - 1)
                if loopBlocks.last == openBlocks + 1 {
                    loopBlocks.removeLast()
                    loopDepth = max(0, loopDepth - 1)
                }
                continue
            }

            // A brace-less loop owns the one statement after it.
            if pending > 0 && !opensLoop && opens == 0 { pending = 0 }

            if opensLoop {
                if opens > 0 {
                    loopDepth += 1
                    openBlocks += opens
                    loopBlocks.append(openBlocks)
                } else if !line.hasSuffix(";") {
                    // The body is on the next line.
                    pending += 1
                }
            } else {
                openBlocks = max(0, openBlocks + opens - closes)
            }
        }
        return depths
    }

    /// Whether a line opens a `for` or `while`.
    static func opensLoop(_ line: String) -> Bool {
        line.hasPrefix("for (") || line.hasPrefix("for(")
            || line.hasPrefix("while (") || line.hasPrefix("while(")
            || line.hasPrefix("do {")
    }

    /// The largest input sizes this complexity survives in about a second.
    ///
    /// The numbers a contest statement implies: with 10⁸ operations per second, O(n²)
    /// is fine at n = 5000 and hopeless at n = 10⁵. Returning the list lets the panel
    /// answer "my n is 10⁵, is O(n log n) enough?" without the reader doing arithmetic.
    static func safeSizes(for cost: Cost) -> [Int] {
        let candidates = [100, 1_000, 5_000, 10_000, 100_000, 1_000_000]
        return candidates.filter { size in
            let n = Double(size)
            let operations: Double
            switch cost {
            case .constant: operations = 1
            case .logarithmic: operations = log2(max(n, 1))
            case .linear: operations = n
            case .linearithmic: operations = n * log2(max(n, 1))
            case .quadratic: operations = n * n
            case .cubic: operations = n * n * n
            }
            return operations <= operationsPerSecond
        }
    }
}
