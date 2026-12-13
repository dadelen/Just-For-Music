import Foundation

/// A per-song rotation-rate multiplier derived from the synced lyric timeline.
///
/// Built once when a lyric document arrives (O(lines + samples), well under a
/// millisecond) and then only sampled at the existing playback cadence. There is
/// no timer, display link or audio analysis behind it.
///
/// Heuristic: denser singing (more syllables per second than the song's own
/// median) turns slightly faster; sparse, lyrical passages slightly slower;
/// intros, interludes and outros without vocals relax further. The curve is
/// low-pass filtered so the record never visibly jerks between sections.
struct VinylTempoEnvelope {
    static let resolution: TimeInterval = 0.5
    static let instrumentalFactor = 0.88
    static let range: ClosedRange<Double> = 0.9...1.12
    /// Gaps shorter than this between vocal lines count as phrasing, not as an interlude.
    static let phrasingGap: TimeInterval = 2.5
    /// Radius of each of the two box-filter passes (≈ triangular kernel of ±6 s).
    static let smoothingRadius: TimeInterval = 3

    private let samples: [Float]

    func factor(at position: TimeInterval) -> Double {
        guard let first = samples.first else { return 1 }
        guard position.isFinite, position > 0 else { return Double(first) }
        let index = position / Self.resolution
        let lower = Int(index)
        guard lower + 1 < samples.count else { return Double(samples[samples.count - 1]) }
        let fraction = Float(index - Double(lower))
        return Double(samples[lower] + (samples[lower + 1] - samples[lower]) * fraction)
    }

    static func make(lines: [LyricLine], duration: TimeInterval) -> VinylTempoEnvelope? {
        guard duration.isFinite, duration > 10, duration <= 3600 else { return nil }
        let vocal = lines
            .filter { !$0.isGap && $0.time.isFinite && $0.time >= 0 && $0.time < duration }
            .sorted { $0.time < $1.time }
        struct Span { let start: TimeInterval; let end: TimeInterval; let density: Double }
        var spans: [Span] = []
        for (index, line) in vocal.enumerated() {
            let units = syllableCount(line.text)
            guard units > 0 else { continue }
            let next = index + 1 < vocal.count ? vocal[index + 1].time : duration
            let timedEnd = line.confirmedEnd ?? line.words.lazy.map(\.end).max()
            var end = timedEnd.flatMap { $0.isFinite ? $0 : nil } ?? next
            if end <= line.time + 0.3 { end = min(next, line.time + 4) }
            end = min(duration, line.time + 10, max(end, line.time + 0.3))
            spans.append(Span(start: line.time, end: end, density: Double(units) / (end - line.time)))
        }
        guard spans.count >= 4 else { return nil }
        let densities = spans.map(\.density).sorted()
        let median = densities[densities.count / 2]
        guard median.isFinite, median > 0 else { return nil }

        let count = Int((duration / resolution).rounded(.up)) + 1
        var density = [Double?](repeating: nil, count: count)
        for span in spans {
            let lower = max(0, Int(span.start / resolution))
            let upper = min(count, Int((span.end / resolution).rounded(.up)))
            guard lower < upper else { continue }
            for index in lower..<upper {
                // Overlapping duet or harmony lines represent more vocal activity.
                density[index] = max(density[index] ?? 0, span.density)
            }
        }
        // Breaths between consecutive lines belong to the phrase.
        var index = 0
        while index < count {
            guard density[index] == nil else { index += 1; continue }
            var end = index
            while end < count, density[end] == nil { end += 1 }
            if index > 0, end < count, Double(end - index) * resolution < phrasingGap,
               let left = density[index - 1], let right = density[end] {
                for fill in index..<end { density[fill] = (left + right) / 2 }
            }
            index = end
        }

        var factors = density.map { value -> Double in
            guard let value else { return instrumentalFactor }
            return min(range.upperBound, max(range.lowerBound, pow(value / median, 0.4)))
        }
        let radius = max(1, Int(smoothingRadius / resolution))
        factors = boxFilter(boxFilter(factors, radius: radius), radius: radius)
        return VinylTempoEnvelope(samples: factors.map(Float.init))
    }

    private static func boxFilter(_ values: [Double], radius: Int) -> [Double] {
        var prefix = [0.0]
        prefix.reserveCapacity(values.count + 1)
        for value in values { prefix.append(prefix[prefix.count - 1] + value) }
        return values.indices.map { index in
            let lower = max(0, index - radius)
            let upper = min(values.count, index + radius + 1)
            return (prefix[upper] - prefix[lower]) / Double(upper - lower)
        }
    }

    /// CJK, kana and Hangul count one unit per character; other scripts count one per word.
    static func syllableCount(_ text: String) -> Int {
        var count = 0
        var inWord = false
        for scalar in text.unicodeScalars {
            let value = scalar.value
            if (0x3040...0x30FF).contains(value) || (0x3400...0x9FFF).contains(value)
                || (0xAC00...0xD7AF).contains(value) || (0xF900...0xFAFF).contains(value)
                || (0x20000...0x323AF).contains(value) {
                count += 1
                inWord = false
            } else if CharacterSet.alphanumerics.contains(scalar) {
                if !inWord { count += 1 }
                inWord = true
            } else if scalar != "'" && scalar != "’" {
                inWord = false
            }
        }
        return count
    }
}
