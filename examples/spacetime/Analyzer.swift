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
        ("sort(", .linearithmic, "排序"),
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
        var findings: [Finding] = []
        var maxDepth = 0
        var sortCost: Cost?
        // Only braces nest. A loop without a brace owns the single statement after it,
        // and that statement is one level deep — but it does not make *later* lines
        // deeper, which is what made two consecutive `for (...) stmt;` loops look nested.
        var depth = 0
        // Depth to apply to the next line only, for a brace-less loop body.
        var oneShotDepth = 0

        for (index, raw) in source.components(separatedBy: "\n").enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("//") else { continue }

            let opensLoop = line.hasPrefix("for (") || line.hasPrefix("for(")
                || line.hasPrefix("while (") || line.hasPrefix("while(")
                || line.hasPrefix("do {")
            let hasBrace = raw.contains("{")
            let closesBrace = raw.contains("}")

            // Where this line sits: the block depth, plus a pending one-shot body level.
            let lineDepth = depth + oneShotDepth
            let ownDepth = opensLoop ? lineDepth + 1 : lineDepth
            if opensLoop { maxDepth = max(maxDepth, ownDepth) }
            // A brace-less loop followed by another loop *is* nesting: the second is the
            // body of the first. Consuming the one-shot level here only when the line is
            // not itself a loop keeps `for (a) for (b) for (c) stmt;` as depth 3, while
            // two separate one-line loops stay at 1 each.
            if oneShotDepth > 0, !opensLoop { oneShotDepth = 0 }

            for entry in costy where line.contains(entry.pattern) {
                var cost = entry.cost
                for _ in 0..<max(lineDepth, 0) { cost = cost.insideLoop() }
                if cost == .linearithmic { sortCost = max(sortCost ?? .constant, cost) }
                findings.append(Finding(
                    line: index + 1,
                    text: line,
                    cost: cost,
                    reason: lineDepth > 0
                        ? "\(entry.why)，而且这行在 \(lineDepth) 层循环里"
                        : entry.why))
            }

            if opensLoop && !hasBrace {
                // Carry the level: a following loop is nested inside this one.
                oneShotDepth += 1
            } else if opensLoop && !closesBrace {
                depth += 1
                oneShotDepth = 0
            }
            if closesBrace && !opensLoop {
                depth = max(0, depth - 1)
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
