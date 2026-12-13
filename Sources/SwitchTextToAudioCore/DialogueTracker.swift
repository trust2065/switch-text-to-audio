import Foundation

public struct DialogueTracker {
    public private(set) var lastStableText: String?
    public private(set) var lastSpokenText: String?

    private var candidateText: String?
    private var candidateSince: TimeInterval = 0
    private var visibleLines: [String] = []
    private let stableDuration: TimeInterval
    private let similarityThreshold: Double

    public init(stableDuration: TimeInterval = 0.8, similarityThreshold: Double = 0.82) {
        self.stableDuration = stableDuration
        self.similarityThreshold = similarityThreshold
    }

    public mutating func update(rawText: String, now: TimeInterval) -> String? {
        let text = Self.normalize(rawText)

        guard !text.isEmpty else {
            candidateText = nil
            candidateSince = 0
            lastStableText = nil
            return nil
        }

        if let candidateText, Self.isStableOCRVariant(text, of: candidateText, threshold: similarityThreshold) {
            self.candidateText = text
            if now - candidateSince >= stableDuration - 0.001 {
                lastStableText = text
                let lines = Self.normalizedLines(rawText)
                let newLines = Self.newLines(comparedTo: visibleLines, in: lines, threshold: similarityThreshold)
                visibleLines = lines

                guard !newLines.isEmpty else { return nil }
                let spokenText = newLines.joined()
                if let lastSpokenText,
                   Self.similarity(spokenText, lastSpokenText) >= similarityThreshold {
                    return nil
                }

                lastSpokenText = spokenText
                return spokenText
            }
            return nil
        }

        candidateText = text
        candidateSince = now
        lastStableText = nil
        return nil
    }

    public mutating func reset() {
        candidateText = nil
        candidateSince = 0
        lastStableText = nil
        lastSpokenText = nil
        visibleLines = []
    }

    public static func normalize(_ text: String) -> String {
        text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined()
            .trimmingCharacters(in: .punctuationCharacters)
    }

    public static func similarity(_ lhs: String, _ rhs: String) -> Double {
        let lhs = Array(lhs)
        let rhs = Array(rhs)
        guard !lhs.isEmpty || !rhs.isEmpty else { return 1 }
        guard !lhs.isEmpty, !rhs.isEmpty else { return 0 }

        let lhsCount = lhs.count
        let rhsCount = rhs.count
        var previous = Array(repeating: 0, count: rhsCount + 1)
        var current = Array(repeating: 0, count: rhsCount + 1)

        for index in 0...rhsCount {
            previous[index] = index
        }

        for lhsIndex in 1...lhsCount {
            current[0] = lhsIndex
            for rhsIndex in 1...rhsCount {
                let cost = lhs[lhsIndex - 1] == rhs[rhsIndex - 1] ? 0 : 1
                current[rhsIndex] = min(
                    previous[rhsIndex] + 1,
                    current[rhsIndex - 1] + 1,
                    previous[rhsIndex - 1] + cost
                )
            }
            previous = current
        }

        let distance = previous[rhsCount]
        return 1 - (Double(distance) / Double(max(lhsCount, rhsCount)))
    }

    private static func isStableOCRVariant(_ text: String, of candidate: String, threshold: Double) -> Bool {
        let textLength = text.count
        let candidateLength = candidate.count
        let lengthDifference = abs(textLength - candidateLength)
        let lengthRatio = Double(lengthDifference) / Double(max(textLength, candidateLength))
        let isGrowingPrefix = textLength > candidateLength && text.hasPrefix(candidate)

        return !isGrowingPrefix
            && lengthRatio <= 0.05
            && similarity(text, candidate) >= threshold
    }

    private static func normalizedLines(_ rawText: String) -> [String] {
        rawText
            .components(separatedBy: .newlines)
            .map(normalize)
            .filter { !$0.isEmpty }
    }

    private static func newLines(comparedTo previous: [String], in current: [String], threshold: Double) -> [String] {
        guard !previous.isEmpty else { return current }
        guard !current.isEmpty else { return [] }

        var longestLength = 0
        var longestCurrentStart = 0

        for previousStart in 0..<previous.count {
            for currentStart in 0..<current.count {
                var length = 0
                while previousStart + length < previous.count
                    && currentStart + length < current.count
                    && similarity(previous[previousStart + length], current[currentStart + length]) >= threshold {
                    length += 1
                }
                if length > longestLength {
                    longestLength = length
                    longestCurrentStart = currentStart
                }
            }
        }

        guard longestLength > 0 else { return current }

        let firstUnmatchedIndex = longestCurrentStart + longestLength
        guard firstUnmatchedIndex < current.count else { return [] }
        return Array(current[firstUnmatchedIndex...])
    }
}

public struct MenuSelectionTracker {
    private var candidateText: String?
    private var candidateSince: TimeInterval = 0
    private var lastAnnouncedText: String?
    private var menuAbsentSince: TimeInterval?

    private let stableDuration: TimeInterval
    private let similarityThreshold: Double

    public init(stableDuration: TimeInterval = 0.3, similarityThreshold: Double = 0.82) {
        self.stableDuration = stableDuration
        self.similarityThreshold = similarityThreshold
    }

    public mutating func update(selectedText rawText: String?, now: TimeInterval) -> String? {
        let text = DialogueTracker.normalize(rawText ?? "")
        guard !text.isEmpty else {
            candidateText = nil
            candidateSince = 0
            if menuAbsentSince == nil {
                menuAbsentSince = now
            } else if let menuAbsentSince, now - menuAbsentSince >= 1.0 {
                lastAnnouncedText = nil
            }
            return nil
        }

        menuAbsentSince = nil
        if let candidateText,
           !Self.isGrowingPrefix(text, comparedTo: candidateText),
           DialogueTracker.similarity(text, candidateText) >= similarityThreshold {
            self.candidateText = text
            guard now - candidateSince >= stableDuration - 0.001 else { return nil }

            if let lastAnnouncedText,
               DialogueTracker.similarity(text, lastAnnouncedText) >= similarityThreshold {
                return nil
            }

            lastAnnouncedText = text
            return text
        }

        candidateText = text
        candidateSince = now
        return nil
    }

    public mutating func reset() {
        candidateText = nil
        candidateSince = 0
        lastAnnouncedText = nil
        menuAbsentSince = nil
    }

    private static func isGrowingPrefix(_ text: String, comparedTo candidate: String) -> Bool {
        text.count > candidate.count && text.hasPrefix(candidate)
    }
}
