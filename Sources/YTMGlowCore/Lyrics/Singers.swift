import Foundation

/// Who sings a karaoke line.
public enum Singer: String, Codable, CaseIterable, Sendable {
    case male, female, both

    public var label: String {
        switch self {
        case .male: return "Male"
        case .female: return "Female"
        case .both: return "Both"
        }
    }

    /// Karaoke screen shortcut: M, F or B.
    public var key: String { String(label.prefix(1)) }
}

/// Who sings each line of one song: what the voice model heard, corrected by
/// marks set by hand. Kept by time rather than line number, so it survives
/// switching between English letters and the original script.
public struct SongSingers: Codable, Equatable, Sendable {
    struct Mark: Codable, Equatable, Sendable {
        var time: Double
        var singer: Singer
    }

    /// Voice scores heard during one line; positive is female.
    struct Heard: Codable, Equatable, Sendable {
        var time: Double
        var sum: Double
        var weight: Double

        /// Nil when the voice isn't clear enough to call. In tests on 35 solo
        /// singers this called about 4 in 5 lines and got 98% of those right.
        var singer: Singer? {
            let score = sum / weight - 0.5
            return abs(score) < 1 ? nil : score > 0 ? .female : .male
        }
    }

    private(set) var marks: [Mark] = []
    private(set) var heard: [Heard] = []

    public init() {}
    public var isEmpty: Bool { marks.isEmpty && heard.isEmpty }

    /// Lyric files for one song differ by a few hundredths of a second.
    private static let slack = 0.25
    /// Clips per line after which more listening wouldn't change much.
    static let enough = 4.0

    public mutating func mark(_ singer: Singer, at time: Double) {
        marks.removeAll { abs($0.time - time) <= Self.slack }
        marks.append(Mark(time: time, singer: singer))
        marks.sort { $0.time < $1.time }
    }

    mutating func hear(_ score: Double, weight: Double, at time: Double) {
        if let index = heard.firstIndex(where: { abs($0.time - time) <= Self.slack }) {
            heard[index].sum += score * weight
            heard[index].weight += weight
        } else {
            heard.append(Heard(time: time, sum: score * weight, weight: weight))
        }
    }

    func hasHeardEnough(at time: Double) -> Bool {
        (heard.first { abs($0.time - time) <= Self.slack }?.weight ?? 0) >= Self.enough
    }

    /// The singer of every line; nil where it isn't known.
    /// - Parameter current: the line being sung, which keeps the previous
    ///   line's singer until something has been heard.
    public func singers(for lines: [LyricLine], current: Int? = nil) -> [Singer?] {
        let evidence = lines.map { line in heard.first { abs($0.time - line.start) <= Self.slack } }
        var voices = evidence.map { $0?.singer }

        // An unclear line between two lines by the same singer is theirs too.
        var last: Int?
        for index in voices.indices where voices[index] != nil {
            if let last, index - last > 1, voices[last] == voices[index] {
                for gap in (last + 1)..<index { voices[gap] = voices[index] }
            }
            last = index
        }

        // A mark holds until the next mark, or until the voice changes.
        var result = voices
        var active: (singer: Singer, replaced: Singer?)?
        for index in lines.indices {
            if let mark = marks.last(where: { abs($0.time - lines[index].start) <= Self.slack }) {
                active = (mark.singer, voices[index])
            } else if let held = active, let voice = voices[index], voice != held.replaced {
                active = nil
            }
            if let active { result[index] = active.singer }
        }
        if let current, lines.indices.contains(current), result[current] == nil, evidence[current] == nil {
            result[current] = result[..<current].last { $0 != nil } ?? nil
        }
        return result
    }
}

/// Remembers the singers of every song on this Mac.
@MainActor
public final class SingerStore: ObservableObject {
    @Published private var songs: [String: SongSingers]
    private let defaults: UserDefaults
    private var pendingSave: DispatchWorkItem?
    private static let storageKey = "karaoke.singers"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        songs = defaults.data(forKey: Self.storageKey).flatMap { try? JSONDecoder().decode([String: SongSingers].self, from: $0) } ?? [:]
    }

    public func song(for track: TrackPayload?) -> SongSingers {
        track.flatMap { songs[Self.key($0)] } ?? SongSingers()
    }

    public func mark(_ singer: Singer, track: TrackPayload?, line: LyricLine?) {
        guard let track, let line else { return }
        songs[Self.key(track), default: SongSingers()].mark(singer, at: line.start)
        save()
    }

    func hear(_ score: Double, weight: Double, track: TrackPayload, line: LyricLine) {
        songs[Self.key(track), default: SongSingers()].hear(score, weight: weight, at: line.start)
        // Comes in about once a second; write it out when it pauses, or every so often.
        guard pendingSave == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.save() }
        }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: work)
    }

    public func clear(_ track: TrackPayload?) {
        guard let track else { return }
        songs[Self.key(track)] = nil
        save()
    }

    private static func key(_ track: TrackPayload) -> String {
        "\(track.title)|\(track.artist)".lowercased()
    }

    public func save() {
        pendingSave?.cancel()
        pendingSave = nil
        defaults.set(try? JSONEncoder().encode(songs), forKey: Self.storageKey)
    }
}

/// Scores one clip: positive for a female voice, negative for a male one.
public protocol VoiceScoring: Sendable {
    func score(_ samples: [Float]) async -> Double?
}

/// Matches clips of the song to lyric lines and records who was heard.
@MainActor
public final class SingerDetector {
    /// How much of a clip must fall inside a line for it to count.
    static let minimumOverlap = 0.6

    private let engine: PlayerEngine
    private let presenter: LyricsPresenter
    private let store: SingerStore
    private let scorer: VoiceScoring
    private var busy = false

    public init(engine: PlayerEngine, presenter: LyricsPresenter, store: SingerStore, scorer: VoiceScoring) {
        self.engine = engine
        self.presenter = presenter
        self.store = store
        self.scorer = scorer
        engine.onVoice = { [weak self] message in self?.handle(message) }
    }

    private func handle(_ message: VoiceMessage) {
        guard !busy, let track = engine.track, let lyrics = engine.lyricsStatus.lyrics else { return }
        let end = message.position - presenter.offset
        guard let (line, overlap) = Self.line(in: lyrics, from: end - VoiceMessage.duration, to: end),
              !store.song(for: track).hasHeardEnough(at: line.start), let samples = message.samples else { return }
        busy = true
        Task { [weak self, scorer] in
            let score = await scorer.score(samples)
            guard let self else { return }
            self.busy = false
            if let score, score.isFinite { self.store.hear(score, weight: overlap, track: track, line: line) }
        }
    }

    /// The line covering most of the clip, and how much of the clip it covers.
    static func line(in lyrics: Lyrics, from start: Double, to end: Double) -> (LyricLine, Double)? {
        guard start >= 0, end > start else { return nil }
        let best = lyrics.lines.map { ($0, (min($0.end, end) - max($0.start, start)) / (end - start)) }.max { $0.1 < $1.1 }
        return best.flatMap { $0.1 >= minimumOverlap ? $0 : nil }
    }
}
