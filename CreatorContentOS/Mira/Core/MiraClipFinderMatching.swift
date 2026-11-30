import Foundation

enum MiraClipFinderFraming: Sendable, Equatable {
    case face, chestUp, fullBody, noPerson
}

struct MiraClipFinderWord: Sendable, Equatable {
    let text: String
    let start: Double
    let end: Double
}

struct MiraClipFinderFrame: Sendable, Equatable {
    let time: Double
    let framing: MiraClipFinderFraming
    let motion: Double
}

struct MiraClipFinderCandidate: Sendable, Equatable {
    let sourceID: String
    let name: String
    let duration: Double
    let createdAt: Date
    let words: [MiraClipFinderWord]?
    let frames: [MiraClipFinderFrame]
}

struct MiraClipFinderMatch: Sendable, Equatable {
    let candidate: MiraClipFinderCandidate
    let start: Double
    let duration: Double
    var weak: Bool
}

enum MiraClipFinderMatching {
    static func assign(
        _ candidates: [MiraClipFinderCandidate], shots: [MiraShot], excluding: Set<UUID>
    ) -> [UUID: MiraClipFinderMatch] {
        let ordered = inFilmingOrder(candidates)
        let openShots = shots.enumerated().filter { !excluding.contains($0.element.id) }
        guard !ordered.isEmpty, !openShots.isEmpty else { return [:] }
        let scores = openShots.map { shot in
            ordered.enumerated().map { video in
                let orderDifference = abs(
                    position(shot.offset, shots.count) - position(video.offset, ordered.count)
                )
                return score(video.element, for: shot.element, orderBonus: 0.16 * (1 - orderDifference))
            }
        }
        let columns = bestColumns(scores.map { row in
            row.map { $0?.value ?? -100 } + Array(repeating: 0, count: openShots.count)
        })
        var matches: [UUID: MiraClipFinderMatch] = [:]
        for (row, column) in columns.enumerated() {
            guard column < ordered.count, let result = scores[row][column], result.value > 0 else { continue }
            var match = result.match
            let ambiguous = scores[row].enumerated().contains { alternative in
                alternative.offset != column && (alternative.element?.value ?? 0) >= max(0.01, result.value - 0.19)
            }
            match.weak = match.weak || ambiguous
            matches[openShots[row].element.id] = match
        }
        return matches
    }

    static func match(
        _ candidate: MiraClipFinderCandidate, for shot: MiraShot, index: Int,
        in candidates: [MiraClipFinderCandidate]
    ) -> MiraClipFinderMatch? {
        let ordered = inFilmingOrder(candidates)
        let rank = ordered.firstIndex { $0.sourceID == candidate.sourceID } ?? index
        return score(candidate, for: shot, orderBonus: rank == index ? 0.16 : 0)?.match
    }

    private struct ScoredMatch {
        let match: MiraClipFinderMatch
        let value: Double
    }

    private static func score(
        _ candidate: MiraClipFinderCandidate, for shot: MiraShot, orderBonus: Double
    ) -> ScoredMatch? {
        let seconds = Double(shot.editedSeconds)
        guard seconds > 0, candidate.duration.isFinite, candidate.duration > 1,
              candidate.duration + 0.05 >= seconds else { return nil }
        let duration = min(seconds, candidate.duration)
        let desiredFraming = framing(for: shot)
        let expected = shot.voiceover ? [] : tokens(shot.words)
        let speech = candidate.words.flatMap { recognized in
            expected.isEmpty ? nil : speechMatch(expected, recognized: recognized, duration: duration)
        }
        let start: Double
        if let speech, speech.quality >= 0.48 {
            let padding = max(0, (duration - (speech.end - speech.start)) / 2)
            start = trimStart(speech.start - padding, assetDuration: candidate.duration, duration: duration)
        } else {
            start = stableStart(for: candidate, duration: duration, desiredFraming: desiredFraming)
        }
        let support = framingSupport(
            for: desiredFraming, frames: candidate.frames, start: start, duration: duration
        )
        let lengthBonus = 0.38 / (1 + 0.2 * max(0, candidate.duration - seconds))
        let speechValue = speech.map { 7 * $0.quality - 4 } ?? 0
        let value = 0.42 + lengthBonus + orderBonus + support * 1.35 + speechValue
        let strongSpeech = speech.map {
            $0.quality >= 0.76 && ($0.matches >= 2 || (expected.first?.count ?? 0) >= 5)
        }
        let weak = !(strongSpeech ?? (support >= 0.72))
        return .init(match: .init(candidate: candidate, start: start, duration: duration, weak: weak), value: value)
    }

    private static func inFilmingOrder(_ candidates: [MiraClipFinderCandidate]) -> [MiraClipFinderCandidate] {
        candidates.sorted {
            if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
            return $0.sourceID < $1.sourceID
        }
    }

    private static func position(_ index: Int, _ count: Int) -> Double {
        count > 1 ? Double(index) / Double(count - 1) : 0.5
    }

    private static func tokens(_ text: String) -> [String] {
        text.lowercased()
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "’", with: "")
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
    }

    private struct Alignment {
        var value = 0.0
        var start = 0.0
        var end = 0.0
        var matches = 0
        var quality = 0.0

        func afterSkipping(_ penalty: Double) -> Self {
            guard value > penalty else { return Self() }
            var next = self
            next.value -= penalty
            return next
        }

        func adding(_ word: MiraClipFinderWord, weight: Double, duration: Double, total: Double) -> Self {
            let first = matches == 0 ? word.start : start
            let overflow = max(0, word.end - first - duration)
            let nextValue = value + weight
            return Self(
                value: nextValue, start: first, end: word.end, matches: matches + 1,
                quality: max(0, nextValue / total - 0.55 * overflow / duration)
            )
        }

        func preferred(to other: Self) -> Self {
            if value != other.value { return value > other.value ? self : other }
            return start >= other.start ? self : other
        }
    }

    private static func speechMatch(
        _ expected: [String], recognized: [MiraClipFinderWord], duration: Double
    ) -> Alignment {
        let words = recognized.flatMap { segment -> [MiraClipFinderWord] in
            let segmentTokens = tokens(segment.text)
            guard !segmentTokens.isEmpty, segment.start.isFinite, segment.end.isFinite,
                  segment.start >= 0, segment.end >= segment.start else { return [] }
            let step = (segment.end - segment.start) / Double(segmentTokens.count)
            return segmentTokens.enumerated().map { token in
                let start = segment.start + Double(token.offset) * step
                return .init(text: token.element, start: start, end: start + step)
            }
        }
        let weights = expected.map { $0.count <= 3 ? 0.65 : 1.0 }
        let total = weights.reduce(0, +)
        var previous = Array(repeating: Alignment(), count: words.count + 1)
        var best = Alignment()
        for (expectedWord, weight) in zip(expected, weights) {
            var current = Array(repeating: Alignment(), count: words.count + 1)
            for (index, word) in words.enumerated() {
                var step = previous[index + 1].afterSkipping(0.55)
                    .preferred(to: current[index].afterSkipping(0.4))
                    .preferred(to: previous[index].afterSkipping(0.82))
                if expectedWord == word.text {
                    let running = previous[index]
                    let continuation = running.afterSkipping(max(0, word.start - running.end - 1) * 0.5)
                    let extended = continuation.adding(word, weight: weight, duration: duration, total: total)
                    let fresh = Alignment().adding(word, weight: weight, duration: duration, total: total)
                    let alignment = extended.quality >= fresh.quality ? extended : fresh
                    if alignment.quality > best.quality {
                        best = alignment
                    }
                    step = step.preferred(to: alignment)
                }
                current[index + 1] = step
            }
            previous = current
        }
        return best
    }

    private static func framing(for shot: MiraShot) -> MiraClipFinderFraming? {
        let text = shot.framing.lowercased().replacingOccurrences(of: "-", with: " ")
        if ["no person", "no people", "only hands", "hands only", "prop only"].contains(where: text.contains) {
            return .noPerson
        }
        switch shot.pictureType {
        case .face: return .face
        case .headShoulders: return .chestUp
        case .fullBody: return .fullBody
        case .halfBody, .side, .closeUp: break
        }
        if ["full body", "whole body", "head to toe", "head to feet"].contains(where: text.contains) {
            return .fullBody
        }
        if ["chest up", "waist", "torso", "half body", "medium shot"].contains(where: text.contains) {
            return .chestUp
        }
        if ["gear", "equipment", "shoes", "object", "bowl", "plate", "food"].contains(where: text.contains) {
            return .noPerson
        }
        return nil
    }

    private static func framingAffinity(
        _ desired: MiraClipFinderFraming, _ observed: MiraClipFinderFraming
    ) -> Double {
        if desired == observed { return 1 }
        if desired == .noPerson || observed == .noPerson { return -0.88 }
        if desired == .chestUp || observed == .chestUp { return 0.32 }
        return -0.55
    }

    private static func framingSupport(
        for framing: MiraClipFinderFraming?, frames: [MiraClipFinderFrame], start: Double, duration: Double
    ) -> Double {
        guard let framing, !frames.isEmpty else { return 0 }
        let inside = frames.filter { (start...(start + duration)).contains($0.time) }
        let samples = inside.isEmpty ? frames : inside
        let support = samples.reduce(0.0) { $0 + framingAffinity(framing, $1.framing) }
        return support / Double(samples.count) * (samples.count == 1 ? 0.68 : 1)
    }

    private static func stableStart(
        for candidate: MiraClipFinderCandidate, duration: Double, desiredFraming: MiraClipFinderFraming?
    ) -> Double {
        let frames = candidate.frames
        guard !frames.isEmpty else { return 0 }
        let starts = [0.0] + frames.map { frame in
            trimStart(frame.time - duration / 2, assetDuration: candidate.duration, duration: duration)
        }
        var bestStart = 0.0
        var bestValue = Double.infinity
        for start in starts {
            let inside = frames.filter { (start...(start + duration)).contains($0.time) }
            guard !inside.isEmpty else { continue }
            let differences = inside.count > 1 ? inside.dropFirst() : inside[...]
            let motion = differences.reduce(0.0) { $0 + ($1.motion.isFinite ? $1.motion : 1) }
                / Double(differences.count)
            let support = framingSupport(for: desiredFraming, frames: inside, start: start, duration: duration)
            let value = motion - 0.15 * support + (inside.count == 1 ? 0.10 : 0)
            if value < bestValue {
                bestValue = value
                bestStart = start
            }
        }
        return bestStart
    }

    private static func trimStart(_ start: Double, assetDuration: Double, duration: Double) -> Double {
        min(max(0, start), max(0, assetDuration - duration))
    }

    private static func bestColumns(_ scores: [[Double]]) -> [Int] {
        let rowCount = scores.count
        let columnCount = scores[0].count
        var rowPotentials = Array(repeating: 0.0, count: rowCount + 1)
        var columnPotentials = Array(repeating: 0.0, count: columnCount + 1)
        var rowAtColumn = Array(repeating: 0, count: columnCount + 1)
        var previousColumn = Array(repeating: 0, count: columnCount + 1)
        for row in 1...rowCount {
            rowAtColumn[0] = row
            var column = 0
            var bestCost = Array(repeating: Double.infinity, count: columnCount + 1)
            var visited = Array(repeating: false, count: columnCount + 1)
            repeat {
                visited[column] = true
                let activeRow = rowAtColumn[column]
                var nextColumn = 0
                var delta = Double.infinity
                for option in 1...columnCount where !visited[option] {
                    let cost = -scores[activeRow - 1][option - 1]
                        - rowPotentials[activeRow] - columnPotentials[option]
                    if cost < bestCost[option] {
                        bestCost[option] = cost
                        previousColumn[option] = column
                    }
                    if bestCost[option] < delta {
                        delta = bestCost[option]
                        nextColumn = option
                    }
                }
                for option in 0...columnCount {
                    if visited[option] {
                        rowPotentials[rowAtColumn[option]] += delta
                        columnPotentials[option] -= delta
                    } else {
                        bestCost[option] -= delta
                    }
                }
                column = nextColumn
            } while rowAtColumn[column] != 0
            repeat {
                let prior = previousColumn[column]
                rowAtColumn[column] = rowAtColumn[prior]
                column = prior
            } while column != 0
        }
        var assigned = Array(repeating: 0, count: rowCount)
        for column in 1...columnCount where rowAtColumn[column] != 0 {
            assigned[rowAtColumn[column] - 1] = column - 1
        }
        return assigned
    }
}
