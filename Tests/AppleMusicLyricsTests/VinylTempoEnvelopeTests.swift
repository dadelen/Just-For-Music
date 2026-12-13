import AppKit
import QuartzCore
import XCTest
@testable import AppleMusicLyrics

@MainActor
final class VinylTempoEnvelopeTests: XCTestCase {
    /// 30 s intro, sparse verse (4 syllables / 4 s), 10 s interlude, dense chorus (12 / 2 s), outro.
    private func sampleLines() -> [LyricLine] {
        var lines: [LyricLine] = []
        for index in 0..<10 {
            let start = 30 + Double(index) * 4
            lines.append(LyricLine(time: start, text: "我在等你", confirmedEnd: start + 4))
        }
        for index in 0..<20 {
            let start = 80 + Double(index) * 2
            lines.append(LyricLine(time: start, text: "快一点再快一点跟着我跳", confirmedEnd: start + 2))
        }
        return lines
    }

    func testRequiresEnoughTimedLines() {
        let few = [LyricLine(time: 1, text: "a"), LyricLine(time: 2, text: "b"), LyricLine(time: 3, text: "c")]
        XCTAssertNil(VinylTempoEnvelope.make(lines: few, duration: 200))
        XCTAssertNil(VinylTempoEnvelope.make(lines: sampleLines(), duration: .nan))
        XCTAssertNil(VinylTempoEnvelope.make(lines: sampleLines(), duration: 5))
    }

    func testSectionsMapToRelaxedSteadyAndDrivingRates() throws {
        let envelope = try XCTUnwrap(VinylTempoEnvelope.make(lines: sampleLines(), duration: 160))
        let intro = envelope.factor(at: 10)
        let verse = envelope.factor(at: 50)
        let interlude = envelope.factor(at: 75)
        let chorus = envelope.factor(at: 100)
        let outro = envelope.factor(at: 150)
        XCTAssertEqual(intro, VinylTempoEnvelope.instrumentalFactor, accuracy: 0.001)
        XCTAssertEqual(outro, VinylTempoEnvelope.instrumentalFactor, accuracy: 0.001)
        XCTAssertLessThan(intro, verse)
        XCTAssertLessThan(verse, chorus)
        XCTAssertLessThan(interlude, verse)
        // The song's own median density is the neutral rate.
        XCTAssertEqual(chorus, 1, accuracy: 0.001)
        XCTAssertEqual(verse, VinylTempoEnvelope.range.lowerBound, accuracy: 0.001)
        XCTAssertEqual(envelope.factor(at: -5), intro, accuracy: 0.001)
        XCTAssertEqual(envelope.factor(at: 10_000), outro, accuracy: 0.001)
    }

    func testCurveIsSmoothAtPlaybackSampleCadence() throws {
        let envelope = try XCTUnwrap(VinylTempoEnvelope.make(lines: sampleLines(), duration: 160))
        var previous = envelope.factor(at: 0)
        // Playback samples arrive about every 1.25 s; each rate step must stay subtle.
        for step in 1...128 {
            let value = envelope.factor(at: Double(step) * 1.25)
            XCTAssertLessThan(abs(value - previous), 0.07)
            XCTAssertGreaterThanOrEqual(value, VinylTempoEnvelope.instrumentalFactor - 0.0001)
            XCTAssertLessThanOrEqual(value, VinylTempoEnvelope.range.upperBound + 0.0001)
            previous = value
        }
    }

    func testShortBreathsBetweenLinesAreNotInterludes() throws {
        let lines = (0..<8).map { LyricLine(time: Double($0) * 5, text: "la la la", confirmedEnd: Double($0) * 5 + 3.5) }
        let envelope = try XCTUnwrap(VinylTempoEnvelope.make(lines: lines, duration: 40))
        XCTAssertEqual(envelope.factor(at: 19.2), 1, accuracy: 0.001)
    }

    func testSyllableCountingAcrossScripts() {
        XCTAssertEqual(VinylTempoEnvelope.syllableCount("我在等你"), 4)
        XCTAssertEqual(VinylTempoEnvelope.syllableCount("I don't know why"), 4)
        XCTAssertEqual(VinylTempoEnvelope.syllableCount("さよなら 사랑해"), 7)
        XCTAssertEqual(VinylTempoEnvelope.syllableCount("  ...  "), 0)
    }

    func testRhythmChangeRebasesRotationWithoutRebuildingTonearmSweep() throws {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let view = VinylPlayerView(frame: NSRect(x: 0, y: 0, width: 240, height: 190))
        let record = try XCTUnwrap(view.layer?.sublayers?.first { $0.name == "vinyl.record" })
        let arm = try XCTUnwrap(view.layer?.sublayers?.first { $0.name == "vinyl.tonearm" })
        view.update(playing: true, visible: true, trackIdentity: "song", position: 10, duration: 160)
        XCTAssertEqual(record.speed, 1)
        let sweep = try XCTUnwrap(arm.animation(forKey: "grooveSweep"))

        view.setTempoEnvelope(VinylTempoEnvelope.make(lines: sampleLines(), duration: 160))
        let changeTime = CACurrentMediaTime()
        let phase = record.convertTime(changeTime, from: nil)
        view.update(playing: true, visible: true, trackIdentity: "song", position: 10, duration: 160)
        XCTAssertEqual(record.speed, 0.88, accuracy: 0.001)
        XCTAssertEqual(record.convertTime(changeTime, from: nil), phase, accuracy: 0.02)
        XCTAssertTrue(arm.animation(forKey: "grooveSweep") === sweep)

        // A track BPM still sets the base rate; the curve only scales it.
        view.update(playing: true, visible: true, trackIdentity: "song", bpm: 90, position: 11, duration: 160)
        XCTAssertEqual(record.speed, 0.75 * 0.88, accuracy: 0.001)

        view.update(playing: false, visible: true, trackIdentity: "song", bpm: 90, position: 11, duration: 160)
        XCTAssertEqual(record.speed, 0)
        view.setTempoEnvelope(nil)
        view.update(playing: false, visible: true, trackIdentity: "song", bpm: 90, position: 11, duration: 160)
        XCTAssertEqual(record.speed, 0)
    }
}
