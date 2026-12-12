import Foundation

public struct DialogueTracker {
    public private(set) var lastStableText: String?
    public private(set) var lastSpokenText: String?

    private var candidateText: String?
    private var candidateSince: TimeInterval = 0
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

                if let lastSpokenText,
                   Self.similarity(text, lastSpokenText) >= similarityThreshold {
                    return nil
                }

                lastSpokenText = text
                return text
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
