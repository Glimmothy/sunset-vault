import AppKit
import Foundation

/// How to make a password. Uses the system's secure random numbers.
struct PasswordRecipe: Equatable {
    var length = 20
    var upper = true
    var lower = true
    var digits = true
    var symbols = true
    /// Leaves out characters that look alike, such as 0 and O.
    var easyToRead = false

    static let lengths = 8...64

    var sets: [[Character]] {
        let alike = Set("0O1lI|")
        return [(upper, "ABCDEFGHIJKLMNOPQRSTUVWXYZ"), (lower, "abcdefghijklmnopqrstuvwxyz"), (digits, "0123456789"), (symbols, "!#$%&*+-=?@_.:")]
            .filter(\.0).map { $1.filter { !easyToRead || !alike.contains($0) } }
    }

    func make() -> String {
        var random = SystemRandomNumberGenerator()
        let sets = sets.isEmpty ? [Array("abcdefghijklmnopqrstuvwxyz")] : sets, all = sets.flatMap { $0 }
        let count = min(max(length, Self.lengths.lowerBound), Self.lengths.upperBound)
        // One of each kind first, so no chosen kind is ever missing.
        var out = sets.map { $0.randomElement(using: &random)! }
        while out.count < count { out.append(all.randomElement(using: &random)!) }
        return String(out.shuffled(using: &random))
    }
}

/// A rough estimate of how long guessing would take, from 0 (very weak) to 4 (very strong).
/// A guesser tries words, names and years first, so those count as one guess each and not letter by letter.
struct PasswordStrength {
    let bits: Double
    let level: Int
    private static let common: Set<String> = ["password", "qwerty", "admin", "welcome", "letmein", "iloveyou", "summer", "winter", "sommar", "hejsan", "losenord", "football", "dragon"]

    init(_ password: String) {
        let chars = Array(password)
        let letter = log2(chars.contains(where: \.isUppercase) && chars.contains(where: \.isLowercase) ? 52.0 : 26)
        var total = 0.0, i = 0
        while i < chars.count {
            // One word: letters in a row, where a capital starts a new word unless all are capitals.
            var end = i + 1
            if chars[i].isLetter {
                while end < chars.count, chars[end].isLowercase || (chars[end].isUppercase && chars[i..<end].allSatisfy(\.isUppercase)) { end += 1 }
            } else if chars[i].isNumber {
                while end < chars.count, chars[end].isNumber { end += 1 }
            }
            let part = chars[i..<end], text = String(part).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            let each = chars[i].isLetter ? letter : log2(chars[i].isNumber ? 10.0 : 20)
            // Repeats and runs like "aaa" or "1234" add almost nothing.
            var value = part.indices.reduce(0.0) { sum, n in
                guard n > part.startIndex, let a = chars[n - 1].unicodeScalars.first?.value, let b = chars[n].unicodeScalars.first?.value else { return sum + each }
                return sum + each * (abs(Int(a) - Int(b)) <= 1 ? 0.25 : 1)
            }
            if chars[i].isLetter, part.count >= 4, text.contains(where: "aeiouy".contains) {
                let word = Self.common.contains(text) ? 6.0 : 13
                value = min(value, word + Double(max(0, part.count - 10)) * each)
            } else if part.count == 4, text.hasPrefix("19") || text.hasPrefix("20") { value = min(value, 7) }
            total += value
            i = end
        }
        // "abababab" is long but holds only two different characters.
        bits = chars.isEmpty ? 0 : total * min(1, Double(Set(chars).count) * 2 / Double(chars.count))
        level = bits < 28 ? 0 : bits < 45 ? 1 : bits < 60 ? 2 : bits < 85 ? 3 : 4
    }
    static func label(_ level: Int) -> String {
        [String(localized: "Very weak"), String(localized: "Weak"), String(localized: "Fair"), String(localized: "Strong"), String(localized: "Very strong")][min(max(level, 0), 4)]
    }
}

/// Copies secrets so they stay on this Mac, are skipped by clipboard managers that follow the common
/// "concealed" marker, and disappear after 30 seconds.
@MainActor
final class Clipboard {
    #if DEBUG
    /// Demo runs must not touch what you have copied.
    static let demo = NSPasteboard(name: .init("sunset-vault-demo"))
    static let shared = Clipboard(DemoMode.args.contains("-demo") ? demo : .general)
    #else
    static let shared = Clipboard()
    #endif
    private let board: NSPasteboard
    private var mine: Int?
    private var timer: Task<Void, Never>?
    init(_ board: NSPasteboard = .general) { self.board = board }

    func copySecret(_ text: String, seconds: Double = 30) {
        board.prepareForNewContents(with: .currentHostOnly)
        board.setString(text, forType: .string)
        board.setString("", forType: .init("org.nspasteboard.ConcealedType"))
        mine = board.changeCount
        timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.clearIfOurs() }
        }
    }
    /// Leaves the clipboard alone if you have copied something else since.
    func clearIfOurs() {
        if let mine, board.changeCount == mine { board.clearContents() }
        mine = nil
    }
}
