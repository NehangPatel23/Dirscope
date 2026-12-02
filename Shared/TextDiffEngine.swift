import Foundation

enum TextDiffEngine {
    struct Row: Equatable {
        enum Kind: Equatable {
            case same
            case leftOnly
            case rightOnly
            case changed
        }

        let left: String?
        let right: String?
        let kind: Kind
    }

    static func sideBySideRows(leftText: String, rightText: String, lineCap: Int = 5_000) -> [Row] {
        var leftLines = leftText.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        var rightLines = rightText.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)

        if leftLines.count > lineCap { leftLines = Array(leftLines.prefix(lineCap)) }
        if rightLines.count > lineCap { rightLines = Array(rightLines.prefix(lineCap)) }

        let n = leftLines.count
        let m = rightLines.count
        var dp = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        for i in 1...n {
            for j in 1...m {
                if leftLines[i - 1] == rightLines[j - 1] {
                    dp[i][j] = dp[i - 1][j - 1] + 1
                } else {
                    dp[i][j] = max(dp[i - 1][j], dp[i][j - 1])
                }
            }
        }

        var raw: [Row] = []
        var i = n
        var j = m
        while i > 0 || j > 0 {
            if i > 0, j > 0, leftLines[i - 1] == rightLines[j - 1] {
                raw.append(Row(left: leftLines[i - 1], right: rightLines[j - 1], kind: .same))
                i -= 1
                j -= 1
            } else if j > 0, (i == 0 || dp[i][j - 1] >= dp[i - 1][j]) {
                raw.append(Row(left: nil, right: rightLines[j - 1], kind: .rightOnly))
                j -= 1
            } else {
                raw.append(Row(left: leftLines[i - 1], right: nil, kind: .leftOnly))
                i -= 1
            }
        }

        let ordered = Array(raw.reversed())
        var merged: [Row] = []
        var index = 0
        while index < ordered.count {
            if index + 1 < ordered.count,
               ordered[index].kind == .leftOnly,
               ordered[index + 1].kind == .rightOnly {
                merged.append(
                    Row(
                        left: ordered[index].left,
                        right: ordered[index + 1].right,
                        kind: .changed
                    )
                )
                index += 2
            } else {
                merged.append(ordered[index])
                index += 1
            }
        }

        if merged.count > lineCap {
            return Array(merged.prefix(lineCap))
        }
        return merged
    }
}