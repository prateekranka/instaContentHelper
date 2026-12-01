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
    let framing: MiraClipFinderFraming?
    let motion: Double
}

struct MiraClipFinderCandidate: Sendable, Equatable {
    let sourceID: String
    let name: String
    let duration: Double
    let createdAt: Date
    let scores: [UUID: MiraClipFinderScore]
}

struct MiraClipFinderScore: Sendable, Equatable {
    let start: Double
    let duration: Double
    let weak: Bool
    let value: Double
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
                return video.element.scores[shot.element.id].map { $0.value + 0.16 * (1 - orderDifference) }
            }
        }
        let columns = bestColumns(scores.map { row in
            row.map { $0 ?? -100 } + Array(repeating: 0, count: openShots.count)
        })
        var matches: [UUID: MiraClipFinderMatch] = [:]
        for (row, column) in columns.enumerated() {
            guard column < ordered.count, let value = scores[row][column], value > 0,
                var match = match(ordered[column], for: openShots[row].element) else { continue }
            let ambiguous = scores[row].enumerated().contains { alternative in
                alternative.offset != column && (alternative.element ?? 0) >= max(0.01, value - 0.19)
            }
            match.weak = match.weak || ambiguous
            matches[openShots[row].element.id] = match
        }
        let unmatchedShots = openShots.map(\.element).filter { matches[$0.id] == nil && $0.editedSeconds > 0 }
        if !unmatchedShots.isEmpty {
            var usedRangesBySource: [String: [(start: Double, end: Double)]] = [:]
            for match in matches.values {
                usedRangesBySource[match.candidate.sourceID, default: []].append((match.start, match.start + match.duration))
            }
            for shot in unmatchedShots {
                let needed = Double(shot.editedSeconds)
                for candidate in ordered where candidate.duration >= 25.0 && candidate.duration >= needed * 2.5 {
                    let occupied = (usedRangesBySource[candidate.sourceID] ?? []).sorted { $0.start < $1.start }
                    if let start = freeWindow(length: needed, in: candidate.duration, avoiding: occupied) {
                        usedRangesBySource[candidate.sourceID, default: []].append((start, start + needed))
                        matches[shot.id] = MiraClipFinderMatch(
                            candidate: candidate, start: start, duration: needed, weak: true)
                        break
                    }
                }
            }
        }
        return matches
    }

    private static func freeWindow(
        length: Double, in total: Double, avoiding occupied: [(start: Double, end: Double)]
    ) -> Double? {
        let gap = 0.5
        var cursor = 0.0
        for range in occupied {
            if range.start - gap - cursor >= length { return cursor }
            cursor = max(cursor, range.end + gap)
        }
        return total - cursor >= length ? cursor : nil
    }

    static func match(_ candidate: MiraClipFinderCandidate, for shot: MiraShot) -> MiraClipFinderMatch? {
        guard let score = candidate.scores[shot.id] else { return nil }
        return .init(candidate: candidate, start: score.start, duration: score.duration, weak: score.weak)
    }

    static func scores(
        for shots: [MiraShot], assetDuration: Double, frames: [MiraClipFinderFrame], speech: SpeechAnalysis?
    ) -> [UUID: MiraClipFinderScore] {
        var results: [UUID: MiraClipFinderScore] = [:]
        for shot in shots {
            let seconds = Double(shot.editedSeconds)
            guard seconds > 0, assetDuration.isFinite, assetDuration > 1, assetDuration + 0.05 >= seconds else { continue }
            let line = speech?.lines.first { $0.shotID == shot.id }
            results[shot.id] = score(for: shot, duration: min(seconds, assetDuration), assetDuration: assetDuration,
                frames: frames, line: line)
        }
        return results
    }

    private static func score(
        for shot: MiraShot, duration: Double, assetDuration: Double, frames: [MiraClipFinderFrame], line: SpeechLine?
    ) -> MiraClipFinderScore {
        let desiredFraming = framing(for: shot)
        let speech = line?.best
        let start: Double
        if let speech, speech.quality >= 0.48 {
            let padding = max(0, (duration - (speech.end - speech.start)) / 2)
            start = trimStart(speech.start - padding, assetDuration: assetDuration, duration: duration)
        } else {
            start = stableStart(frames: frames, assetDuration: assetDuration, duration: duration, desiredFraming: desiredFraming)
        }
        let support = framingSupport(
            for: desiredFraming, frames: frames, start: start, duration: duration
        )
        let lengthBonus = 0.38 / (1 + 0.2 * max(0, assetDuration - duration))
        let speechValue = speech.map { 7 * $0.quality - 4 } ?? 0
        let value = 0.42 + lengthBonus + support * 1.35 + speechValue
        let strongSpeech = speech.map {
            $0.quality >= 0.76 && ($0.matches >= 2 || (line?.expected.first?.count ?? 0) >= 5)
        }
        let weak = !(strongSpeech ?? (support >= 0.72))
        return .init(start: start, duration: duration, weak: weak, value: value)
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

    fileprivate struct Alignment {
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

    struct SpeechAnalysis {
        fileprivate var lines: [SpeechLine]

        init(shots: [MiraShot]) {
            lines = shots.compactMap(SpeechLine.init)
        }

        mutating func consume(_ segments: [MiraClipFinderWord]) {
            for segment in segments {
                let words = tokens(segment.text)
                guard !words.isEmpty, segment.start.isFinite, segment.end.isFinite,
                    segment.start >= 0, segment.end >= segment.start else { continue }
                let step = (segment.end - segment.start) / Double(words.count)
                for (index, text) in words.enumerated() {
                    let start = segment.start + Double(index) * step
                    let word = MiraClipFinderWord(text: text, start: start, end: start + step)
                    for index in lines.indices {
                        lines[index].append(word)
                    }
                }
            }
        }
    }

    fileprivate struct SpeechLine {
        let shotID: UUID
        let expected: [String]
        let weights: [Double]
        let total: Double
        let duration: Double
        var cells: [Alignment]
        var best = Alignment()

        init?(_ shot: MiraShot) {
            expected = tokens(shot.words)
            guard !shot.voiceover, !expected.isEmpty, shot.editedSeconds > 0 else { return nil }
            shotID = shot.id
            duration = Double(shot.editedSeconds)
            weights = expected.map { $0.count <= 3 ? 0.65 : 1.0 }
            total = weights.reduce(0, +)
            cells = Array(repeating: Alignment(), count: expected.count + 1)
        }

        mutating func append(_ word: MiraClipFinderWord) {
            var diagonal = Alignment()
            for index in expected.indices {
                let old = cells[index + 1]
                var step = cells[index].afterSkipping(0.55)
                    .preferred(to: old.afterSkipping(0.4))
                    .preferred(to: diagonal.afterSkipping(0.82))
                if expected[index] == word.text {
                    let continuation = diagonal.afterSkipping(max(0, word.start - diagonal.end - 1) * 0.5)
                    let extended = continuation.adding(word, weight: weights[index], duration: duration, total: total)
                    let fresh = Alignment().adding(word, weight: weights[index], duration: duration, total: total)
                    let alignment = extended.quality >= fresh.quality ? extended : fresh
                    if alignment.quality > best.quality { best = alignment }
                    step = step.preferred(to: alignment)
                }
                cells[index + 1] = step
                diagonal = old
            }
        }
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
        let observations = samples.compactMap(\.framing)
        guard !observations.isEmpty else { return 0 }
        let support = observations.reduce(0.0) { $0 + framingAffinity(framing, $1) }
        return support / Double(observations.count) * (observations.count == 1 ? 0.68 : 1)
    }

    private static func stableStart(
        frames: [MiraClipFinderFrame], assetDuration: Double, duration: Double, desiredFraming: MiraClipFinderFraming?
    ) -> Double {
        guard !frames.isEmpty else { return 0 }
        let starts = [0.0] + frames.map { frame in
            trimStart(frame.time - duration / 2, assetDuration: assetDuration, duration: duration)
        }
        var bestStart = 0.0
        var bestValue = Double.infinity
        for start in starts {
            let inside = frames.filter { (start...(start + duration)).contains($0.time) }
            guard !inside.isEmpty else { continue }
            let motion = inside.reduce(0.0) { $0 + ($1.motion.isFinite ? $1.motion : 1) }
                / Double(inside.count)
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
