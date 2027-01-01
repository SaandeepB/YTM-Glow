import Foundation
import Testing
@testable import YTMGlowCore

private struct FixedScore: VoiceScoring {
    var value: Double
    func score(_ samples: [Float]) async -> Double? { value }
}

@Suite @MainActor struct SingersTests {
    private let track = TrackPayload(title: "Duet", artist: "A & B")
    private let lyrics = Lyrics(lrc: "[00:10.00]One two three\n[00:14.00]Two three four\n[00:18.00]Three four five\n[00:22.00]Four five six")!

    private func song(_ scores: [Double?]) -> SongSingers {
        var song = SongSingers()
        for (line, score) in zip(lyrics.lines, scores) { if let score { song.hear(score, weight: 1, at: line.start) } }
        return song
    }

    @Test func clearVoicesAreColoredAndUnclearOnesAreNot() {
        #expect(song([-3, 4, 0.6, nil]).singers(for: lyrics.lines) == [.male, .female, nil, nil])
        #expect(song([-3, 0.6, -3, nil]).singers(for: lyrics.lines) == [.male, .male, .male, nil], "unclear, but the same singer on both sides")
        #expect(song([-3, nil, nil, nil]).singers(for: lyrics.lines, current: 1) == [.male, .male, nil, nil], "the line being sung carries on until heard")
        #expect(song([-3, 0.6, nil, nil]).singers(for: lyrics.lines, current: 1) == [.male, nil, nil, nil])
    }

    @Test func marksCorrectTheVoiceUntilItChanges() {
        var corrected = song([-3, -3, 4, 4])
        corrected.mark(.both, at: 10)
        #expect(corrected.singers(for: lyrics.lines) == [.both, .both, .female, .female])
        corrected.mark(.male, at: 14.1) // another lyric file's timing
        #expect(corrected.singers(for: lyrics.lines) == [.both, .male, .female, .female])
        var manual = SongSingers() // Spotify: nothing heard, so a mark holds until the next
        manual.mark(.female, at: 14)
        #expect(manual.singers(for: lyrics.lines) == [nil, .female, .female, .female])
    }

    @Test func singersAreSavedPerSongAndCanBeCleared() {
        let defaults = UserDefaults(suiteName: "singers-tests-\(UUID().uuidString)")!
        let store = SingerStore(defaults: defaults)
        store.mark(.male, track: track, line: lyrics.lines[0])
        store.hear(5, weight: 1, track: track, line: lyrics.lines[2])
        store.save()
        let relaunched = SingerStore(defaults: defaults)
        #expect(relaunched.song(for: track).singers(for: lyrics.lines) == [.male, .male, .female, nil])
        #expect(relaunched.song(for: TrackPayload(title: "Other", artist: "A")).isEmpty)
        relaunched.clear(track)
        #expect(SingerStore(defaults: defaults).song(for: track).isEmpty)
    }

    @Test func clipsGoToTheLineTheyMostlyCover() {
        #expect(SingerDetector.line(in: lyrics, from: 13.5, to: 15.5)?.0.text == "Two three four")
        #expect(SingerDetector.line(in: lyrics, from: 13, to: 15) == nil, "half and half")
        #expect(SingerDetector.line(in: lyrics, from: -1, to: 1) == nil)
    }

    /// A clip from the active tab reaches the store; ads and other tabs don't.
    @Test func detectsThroughTheEngine() async throws {
        let engine = PlayerEngine(lyrics: FakeLyricsProvider(lrcByTitle: ["Duet": "[00:10.00]One two three\n[00:14.00]Two three four"]),
                                  artwork: FakeArtworkProvider(palette: Palette(primary: SRGBColor(r: 1, g: 0, b: 0), secondary: SRGBColor(r: 0, g: 0, b: 1), isMonochrome: false)))
        engine.lyricsDebounce = 0
        let store = SingerStore(defaults: UserDefaults(suiteName: "singers-tests-\(UUID().uuidString)")!)
        let detector = SingerDetector(engine: engine, presenter: LyricsPresenter(engine: engine), store: store, scorer: FixedScore(value: 4))
        let client = BridgeClientID(raw: 1)
        func state(ad: Bool) -> BridgeEvent {
            .message(client, .state(StateMessage(source: "tab-1", track: track, playback: PlaybackPayload(position: 12.5, duration: 60, paused: false), ad: ad)))
        }
        let pcm = Data(count: VoiceMessage.sampleCount * 2).base64EncodedString()
        func clip(from source: String) throws -> BridgeEvent {
            .message(client, try MessageDecoder.decode(#"{"type":"voice","source":"\#(source)","position":12.5,"pcm":"\#(pcm)"}"#))
        }
        engine.handle(state(ad: true))
        #expect(await waitUntil { engine.lyricsStatus.lyrics != nil })
        engine.handle(try clip(from: "tab-1"))
        engine.handle(state(ad: false))
        engine.handle(try clip(from: "tab-2"))
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(store.song(for: track).isEmpty)
        engine.handle(try clip(from: "tab-1"))
        #expect(await waitUntil { store.song(for: self.track).singers(for: self.lyrics.lines).first == .some(.female) })
        _ = detector
    }

    /// The shipped model loads and returns a sane score.
    @Test func bundledModelRuns() async throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Resources/SingerVoice.mlpackage").standardizedFileURL
        let model = VoiceModel(url: url)
        let tone = (0..<VoiceMessage.sampleCount).map { index -> Float in
            let t = Float(index) / 16000
            return sin(2 * .pi * 220 * t) * (1 + sin(6 * t)) * 0.2
        }
        let score = try #require(await model.score(tone))
        #expect(score.isFinite && abs(score) < 20)
        let start = Date()
        for _ in 0..<10 { _ = await model.score(tone) }
        print("voice model: \(Int(Date().timeIntervalSince(start) * 100)) ms per clip")
    }
}
