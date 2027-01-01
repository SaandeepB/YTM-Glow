#if DEBUG
import AppKit
import AVFoundation
import SwiftUI
import YTMGlowCore

/// Renders vertical marketing videos from the app's real views:
/// `YTMGlow --render-promos <dir> [name]`. Debug builds only.
///
/// The carols are public domain (words and tunes from before 1900) and the
/// music is synthesized here, so the videos carry no one else's recording.
@MainActor
enum PromoRenderer {
    static let size = CGSize(width: 1080, height: 1920)
    static let fps = 30

    static func run(outputDirectory: URL, only: String?) async -> Int32 {
        try? FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        var failures: Int32 = 0
        for promo in Promo.all where only == nil || only == promo.name {
            let url = outputDirectory.appendingPathComponent("\(promo.name).mp4")
            do {
                try await render(promo, to: url)
                print("Wrote \(url.lastPathComponent)")
            } catch {
                print("\(promo.name) failed: \(error)")
                failures += 1
            }
        }
        return failures
    }

    private static func render(_ promo: Promo, to url: URL) async throws {
        let song = promo.song
        let total = song.duration + 2.6 // end card
        let clock = PromoClock()
        let engine = PlayerEngine(lyrics: PromoLyrics(lyrics: song.lyrics), artwork: PromoArtwork(palette: promo.palette), now: { clock.time })
        engine.lyricsDebounce = 0
        let client = BridgeClientID(raw: 1)
        let track = TrackPayload(title: song.title, artist: song.credit, artwork: [ArtworkImage(src: "https://lh3.googleusercontent.com/promo")], videoId: promo.name)
        func report() {
            engine.handle(.message(client, .state(StateMessage(source: "tab-1", track: track,
                playback: PlaybackPayload(position: clock.time, duration: song.duration, paused: false), tap: .active))))
        }
        report()
        for _ in 0..<100 where engine.lyricsStatus.lyrics == nil || engine.palette == nil { try await Task.sleep(nanoseconds: 20_000_000) }

        let presenter = LyricsPresenter(engine: engine)
        let singers = SingerStore(defaults: UserDefaults(suiteName: "promo-\(UUID().uuidString)")!)
        for (line, singer) in zip(song.lyrics.lines, song.singers) { if let singer { singers.mark(singer, track: track, line: line) } }
        let beat = BeatMeter(now: { clock.time })
        let appearance = LyricsAppearance()
        appearance.highlight = promo.palette.primary
        appearance.accent = promo.palette.secondary
        appearance.animation = .karaoke
        appearance.scale = 0.9
        appearance.visible = true

        let state = PromoState()
        let hosting = NSHostingView(rootView: PromoView(promo: promo, state: state, presenter: presenter, engine: engine, appearance: appearance, singers: singers, beat: beat)
            .environment(\.colorScheme, .dark))
        hosting.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = hosting
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8, samplesPerPixel: 4,
                                      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let glow = glowImage(promo.palette)

        // Writer: H.264 + AAC, the format Reels and Shorts expect.
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: size.width, AVVideoHeightKey: size.height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 9_000_000],
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: size.width, kCVPixelBufferHeightKey as String: size.height,
        ])
        let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000,
        ])
        writer.add(video)
        writer.add(audio)
        let wav = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: wav) }
        try Synth.write(song, length: total, to: wav)
        let asset = AVURLAsset(url: wav)
        let reader = try AVAssetReader(asset: asset)
        let samples = AVAssetReaderTrackOutput(track: try await asset.loadTracks(withMediaType: .audio)[0], outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(samples)
        reader.startReading()
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)

        // The writer holds back whichever track gets ahead, so keep audio flowing while waiting.
        var audioTime = 0.0
        var audioDone = false
        func feedAudio(upTo time: Double) {
            while !audioDone, audioTime < time, audio.isReadyForMoreMediaData {
                guard let sample = samples.copyNextSampleBuffer() else {
                    audio.markAsFinished() // or the writer would wait for more
                    audioDone = true
                    return
                }
                audio.append(sample)
                audioTime = (CMSampleBufferGetPresentationTimeStamp(sample) + CMSampleBufferGetDuration(sample)).seconds
            }
        }
        for index in 0..<Int(total * Double(fps)) {
            let time = Double(index) / Double(fps)
            clock.time = time
            let kick = song.kicks.last { $0 <= time }.map { exp(-(time - $0) / 0.13) } ?? 0
            beat.feed(LevelsMessage(source: "tab-1", bass: 0.15 + 0.75 * kick, mid: 0.3 + 0.2 * kick, high: 0.2))
            if index % fps == 0, time < song.duration { report() }
            presenter.refresh()
            state.time = time
            state.ended = time >= song.duration
            // Real time passes too, so the app's own transitions play.
            try await Task.sleep(nanoseconds: UInt64(1_000_000_000 / fps))
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)

            feedAudio(upTo: time + 1)
            while !video.isReadyForMoreMediaData {
                feedAudio(upTo: time + 3)
                if writer.status == .failed { throw writer.error ?? CocoaError(.fileWriteUnknown) }
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
            guard let buffer, let image = bitmap.cgImage else { throw CocoaError(.fileWriteUnknown) }
            CVPixelBufferLockBaseAddress(buffer, [])
            let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                    bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
            let bounds = CGRect(origin: .zero, size: size)
            context.draw(image, in: bounds)
            context.setAlpha(0.45 + 0.55 * beat.current().pulse)
            context.draw(glow, in: bounds)
            CVPixelBufferUnlockBaseAddress(buffer, [])
            if index % 90 == 0 { FileHandle.standardError.write(Data("\(promo.name) \(Int(time))/\(Int(total)) s\n".utf8)) }
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: CMTimeScale(fps))) else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        }
        video.markAsFinished()
        while !audioDone {
            feedAudio(upTo: .infinity)
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    /// The app's own edge glow, drawn once; the beat changes its opacity.
    private static func glowImage(_ palette: Palette) -> CGImage {
        let rect = CGRect(origin: .zero, size: size)
        let view = GlowView(screenSize: size, stripRect: rect)
        view.setGeometry(screenSize: size, stripRect: rect, thickness: 90)
        view.setColors(palette.primary, palette.secondary, animated: false)
        let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        view.layer?.layoutIfNeeded()
        view.layer?.render(in: context)
        return context.makeImage()!
    }
}

// MARK: - Layout

@MainActor
private final class PromoState: ObservableObject {
    @Published var time = 0.0
    @Published var ended = false
}

private struct PromoView: View {
    let promo: Promo
    @ObservedObject var state: PromoState
    let presenter: LyricsPresenter
    let engine: PlayerEngine
    let appearance: LyricsAppearance
    let singers: SingerStore
    let beat: BeatMeter

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.05, green: 0.06, blue: 0.11), Color(red: 0.10, green: 0.07, blue: 0.13)], startPoint: .top, endPoint: .bottom)
            if state.ended {
                VStack(spacing: 28) {
                    if let icon = NSImage(contentsOfFile: "docs/images/icon.png") { Image(nsImage: icon).resizable().frame(width: 260, height: 260) }
                    Text("Lumioke").font(.system(size: 120, weight: .heavy, design: .rounded))
                    Text("Coming soon for Mac").font(.system(size: 50, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.75))
                }
            } else {
                // Kept clear of the top and bottom, where Reels and Shorts put their buttons.
                VStack(spacing: 48) {
                    Text(promo.headlines.last { $0.0 <= state.time }?.1 ?? "")
                        .font(.system(size: 78, weight: .heavy, design: .rounded))
                        .multilineTextAlignment(.center)
                        .frame(width: 900, height: 220, alignment: .bottom)
                    screen
                        .frame(width: 960, height: 1120)
                        .clipShape(RoundedRectangle(cornerRadius: 44, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 44, style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 3))
                }
                .padding(.bottom, 90)
            }
        }
        .foregroundStyle(.white)
        .frame(width: PromoRenderer.size.width, height: PromoRenderer.size.height)
    }

    private var screen: some View {
        StageView(presenter: presenter, engine: engine, appearance: appearance, singers: singers, beat: beat, onClose: {})
    }
}

// MARK: - Content

struct Promo {
    var name: String
    var headlines: [(Double, String)]
    var palette: Palette
    var song: PromoSong

    private static func palette(_ a: String, _ b: String) -> Palette {
        Palette(primary: SRGBColor(hex: a)!, secondary: SRGBColor(hex: b)!, isMonochrome: false)
    }

    static let all: [Promo] = [
        Promo(name: "jingle-bells", headlines: [(0, "Christmas karaoke,\nright on your Mac"), (9.6, "Every word lights up\nas you sing")],
              palette: palette("#FFD75E", "#E5484D"), song: .jingleBells),
        Promo(name: "silent-night-duet", headlines: [(0, "He sings blue"), (11.4, "She sings pink"), (22.8, "Everyone sings gold")],
              palette: palette("#8FB8FF", "#FFD98A"), song: .silentNight),
        Promo(name: "deck-the-halls", headlines: [(0, "Split the room in two"), (6.4, "And everyone does\nthe fa la la"), (19.2, "Who's singing with you?")],
              palette: palette("#57E08C", "#FF6B6B"), song: .deckTheHalls),
        Promo(name: "your-song-template", headlines: [(0, "POV: your Mac\nfeels the music"), (8, "Lyrics light up\nword by word")],
              palette: palette("#FF5CC8", "#5AC8FF"), song: .original),
    ]
}

struct PromoSong {
    struct Note { var midi: Int; var beats: Double }

    var title: String
    var credit: String
    var bpm: Double
    var beatsPerBar: Int
    var lyrics: Lyrics
    var singers: [Singer?]
    var melody: [(start: Double, length: Double, midi: Int)]
    /// Chord roots and whether they're minor, one per `chordBeats`.
    var chords: [(root: Int, minor: Bool)]
    var chordBeats: Double
    var duration: Double
    var kicks: [Double]

    /// A line is words, each with the notes it's sung on.
    private init(_ title: String, credit: String, bpm: Double, beatsPerBar: Int, chordBeats: Double, chords: String, transpose: Int = 0,
                 lines: [(Singer?, [(String, [(Int, Double)])])]) {
        self.title = title
        self.credit = credit
        self.bpm = bpm
        self.beatsPerBar = beatsPerBar
        self.chordBeats = chordBeats
        let beat = 60 / bpm
        var cursor = 0.0
        var built: [LyricLine] = []
        melody = []
        for (_, words) in lines {
            let start = cursor
            var timed: [LyricWord] = []
            for (text, notes) in words {
                let wordStart = cursor
                for (midi, beats) in notes {
                    if midi > 0 { melody.append((cursor, beats * beat, midi + transpose)) }
                    cursor += beats * beat
                }
                timed.append(LyricWord(text: text, start: wordStart, end: cursor - 0.04))
            }
            built.append(LyricLine(text: words.map(\.0).joined(separator: " "), start: start, end: cursor, words: timed))
        }
        lyrics = Lyrics(lines: built, wordTimingEstimated: false)
        singers = lines.map(\.0)
        duration = cursor
        let names = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11]
        self.chords = chords.split(separator: " ").map { (48 + names[String($0.prefix(1))]! + transpose, $0.hasSuffix("m")) }
        kicks = stride(from: 0, to: cursor, by: beat * Double(beatsPerBar == 3 ? 3 : 2)).map { $0 }
    }

    // Notes are MIDI numbers: 60 = middle C.
    static let jingleBells = PromoSong("Jingle Bells", credit: "James Lord Pierpont, 1857", bpm: 200, beatsPerBar: 4, chordBeats: 4,
                                       chords: "G G G G C G A D G G G G C G D G", lines: [
        (nil, [("Jingle", [(71, 1), (71, 1)]), ("bells,", [(71, 2)]), ("jingle", [(71, 1), (71, 1)]), ("bells,", [(71, 2)])]),
        (nil, [("Jingle", [(71, 1), (74, 1)]), ("all", [(67, 1.5)]), ("the", [(69, 0.5)]), ("way!", [(71, 4)])]),
        (nil, [("Oh", [(72, 1)]), ("what", [(72, 1)]), ("fun", [(72, 1.5)]), ("it", [(72, 0.5)]), ("is", [(72, 1)]), ("to", [(71, 1)]), ("ride", [(71, 1)])]),
        (nil, [("In", [(71, 0.5)]), ("a", [(71, 0.5)]), ("one-horse", [(71, 1), (69, 1)]), ("open", [(69, 1), (71, 1)]), ("sleigh!", [(69, 2), (74, 2)])]),
        (nil, [("Jingle", [(71, 1), (71, 1)]), ("bells,", [(71, 2)]), ("jingle", [(71, 1), (71, 1)]), ("bells,", [(71, 2)])]),
        (nil, [("Jingle", [(71, 1), (74, 1)]), ("all", [(67, 1.5)]), ("the", [(69, 0.5)]), ("way!", [(71, 4)])]),
        (nil, [("Oh", [(72, 1)]), ("what", [(72, 1)]), ("fun", [(72, 1.5)]), ("it", [(72, 0.5)]), ("is", [(72, 1)]), ("to", [(71, 1)]), ("ride", [(71, 1)])]),
        (nil, [("In", [(71, 0.5)]), ("a", [(71, 0.5)]), ("one-horse", [(74, 1), (74, 1)]), ("open", [(72, 1), (69, 1)]), ("sleigh!", [(67, 4)])]),
    ])

    static let silentNight = PromoSong("Silent Night", credit: "Gruber and Mohr, English words 1859", bpm: 126, beatsPerBar: 3, chordBeats: 3,
                                       chords: "C C C C G G C C F F C C F F C C G G C C C G C C", lines: [
        (.male, [("Silent", [(67, 1.5), (69, 0.5), (67, 1)]), ("night,", [(64, 3)]), ("holy", [(67, 1.5), (69, 0.5), (67, 1)]), ("night", [(64, 3)])]),
        (.male, [("All", [(74, 2)]), ("is", [(74, 1)]), ("calm,", [(71, 3)]), ("all", [(72, 2)]), ("is", [(72, 1)]), ("bright", [(67, 3)])]),
        (.female, [("Round", [(69, 2)]), ("yon", [(69, 1)]), ("virgin", [(72, 1.5), (71, 0.5), (69, 1)]), ("mother", [(67, 1.5), (69, 0.5)]), ("and", [(67, 1)]), ("child", [(64, 3)])]),
        (.female, [("Holy", [(69, 2), (69, 1)]), ("infant", [(72, 1.5), (71, 0.5)]), ("so", [(69, 1)]), ("tender", [(67, 1.5), (69, 0.5)]), ("and", [(67, 1)]), ("mild", [(64, 3)])]),
        (.both, [("Sleep", [(74, 2)]), ("in", [(74, 1)]), ("heavenly", [(77, 1.5), (74, 0.5), (71, 1)]), ("peace", [(72, 3), (76, 3)])]),
        (.both, [("Sleep", [(72, 1.5), (67, 0.5)]), ("in", [(64, 1)]), ("heavenly", [(67, 1.5), (65, 0.5), (62, 1)]), ("peace", [(60, 6)])]),
    ])

    private static let falala: [(String, [(Int, Double)])] = [("Fa", [(62, 0.5)]), ("la", [(64, 0.5)]), ("la", [(65, 0.5)]), ("la", [(62, 0.5)]), ("la,", [(64, 1.5)]),
                                                              ("la", [(62, 0.5)]), ("la", [(60, 1)]), ("la", [(59, 1)]), ("la!", [(60, 2)])]
    static let deckTheHalls = PromoSong("Deck the Halls", credit: "Welsh carol, English words 1862", bpm: 150, beatsPerBar: 4, chordBeats: 2,
                                        chords: "C C C C G C G C C C C C G C G C G C C G C G D G C C C C F C G C", lines: [
        (.male, [("Deck", [(67, 1.5)]), ("the", [(65, 0.5)]), ("halls", [(64, 1)]), ("with", [(62, 1)]), ("boughs", [(60, 1)]), ("of", [(62, 1)]), ("holly", [(64, 1), (60, 1)])]),
        (.both, falala),
        (.female, [("'Tis", [(67, 1.5)]), ("the", [(65, 0.5)]), ("season", [(64, 1), (62, 1)]), ("to", [(60, 1)]), ("be", [(62, 1)]), ("jolly", [(64, 1), (60, 1)])]),
        (.both, falala),
        (.male, [("Don", [(62, 1.5)]), ("we", [(64, 0.5)]), ("now", [(65, 1)]), ("our", [(62, 1)]), ("gay", [(64, 1.5)]), ("apparel", [(65, 0.5), (67, 1), (62, 1)])]),
        (.both, [("Fa", [(64, 0.5)]), ("la", [(66, 0.5)]), ("la,", [(67, 1)]), ("la", [(69, 0.5)]), ("la", [(71, 0.5)]), ("la,", [(72, 1)]), ("la", [(71, 1)]), ("la", [(69, 1)]), ("la!", [(67, 2)])]),
        (.female, [("Troll", [(67, 1.5)]), ("the", [(65, 0.5)]), ("ancient", [(64, 1), (62, 1)]), ("yuletide", [(60, 1), (62, 0.5), (62, 0.5)]), ("carol", [(64, 1), (60, 1)])]),
        (.both, [("Fa", [(69, 0.5)]), ("la", [(69, 0.5)]), ("la", [(69, 0.5)]), ("la", [(69, 0.5)]), ("la,", [(67, 1.5)]), ("la", [(65, 0.5)]), ("la", [(64, 1)]), ("la", [(62, 1)]), ("la!", [(60, 2)])]),
    ])

    /// Made-up words and tune at 120 BPM: swap in any song you're allowed to use.
    static let original = PromoSong("Glass Lanterns", credit: "Demo song", bpm: 120, beatsPerBar: 4, chordBeats: 4, chords: "Am F C G Am F C G", lines: [
        (nil, [("Hang", [(76, 1)]), ("the", [(74, 0.5)]), ("glass", [(72, 1)]), ("lanterns", [(69, 1), (72, 0.5)]), ("over", [(74, 1), (72, 1)]), ("the", [(69, 0.5)]), ("river", [(72, 1), (0, 0.5)])]),
        (nil, [("Every", [(76, 1), (74, 0.5)]), ("one", [(72, 1)]), ("is", [(74, 0.5)]), ("a", [(76, 0.5)]), ("wish", [(79, 1.5)]), ("we", [(76, 1)]), ("forgot", [(74, 1), (72, 1)])]),
        (nil, [("Hold", [(76, 1)]), ("the", [(74, 0.5)]), ("light", [(72, 1.5)]), ("till", [(69, 1)]), ("the", [(72, 0.5)]), ("morning", [(74, 1), (76, 1)]), ("comes", [(72, 1.5)])]),
        (nil, [("We", [(76, 0.5)]), ("were", [(76, 0.5)]), ("never", [(79, 1), (76, 1)]), ("alone", [(74, 0.5), (72, 1.5)]), ("together", [(74, 0.5), (71, 0.5), (72, 2)])]),
    ])
}

// MARK: - Music

/// A small music box with bass, soft chords, a kick and sleigh bells.
private enum Synth {
    static let rate = 44100.0

    static func write(_ song: PromoSong, length: Double, to url: URL) throws {
        let count = Int(length * rate)
        var left = [Float](repeating: 0, count: count), right = left
        let beat = 60 / song.bpm
        func add(_ start: Double, _ seconds: Double, _ level: Float, pan: Float = 0, _ wave: (Double) -> Double) {
            let first = Int(start * rate)
            for index in 0..<Int(seconds * rate) where first + index < count {
                let value = Float(wave(Double(index) / rate)) * level
                left[first + index] += value * (1 - pan)
                right[first + index] += value * (1 + pan)
            }
        }
        func hz(_ midi: Int) -> Double { 440 * pow(2, Double(midi - 69) / 12) }

        for note in song.melody {
            let f = hz(note.midi) * 2 * .pi
            add(note.start, max(1.6, note.length + 0.8), 0.20, pan: 0.08) { t in
                let body = exp(-t * 2.2) * min(1, t * 400)
                return body * (sin(f * t) + 0.5 * exp(-t * 3) * sin(2 * f * t) + 0.22 * exp(-t * 7) * sin(4.01 * f * t))
            }
        }
        for (index, chord) in song.chords.enumerated() {
            let start = Double(index) * song.chordBeats * beat, seconds = song.chordBeats * beat
            guard start < song.duration else { break }
            for (voice, interval) in [12, chord.minor ? 15 : 16, 19].enumerated() {
                let f = hz(chord.root + interval) * 2 * .pi
                add(start, seconds + 0.15, 0.045, pan: Float(voice - 1) * 0.5) { t in
                    min(1, t * 12) * min(1, max(0, (seconds + 0.15 - t) * 7)) * (sin(f * t) + 0.35 * sin(2 * f * t) + 0.15 * sin(3 * f * t))
                }
            }
            let f = hz(chord.root - (chord.root > 54 ? 12 : 0)) * 2 * .pi
            add(start, seconds, 0.17) { t in min(1, t * 80) * exp(-t * 1.6) * min(1, max(0, (seconds - t) * 20)) * (sin(f * t) + 0.4 * sin(2 * f * t)) }
        }
        for kick in song.kicks { add(kick, 0.3, 0.32) { t in exp(-t * 14) * sin(2 * .pi * (48 * t + 5 * (1 - exp(-t * 30)))) } }
        var seed: UInt32 = 7
        for start in stride(from: beat, to: song.duration, by: beat * (song.beatsPerBar == 3 ? 3 : 1)) {
            add(start, 0.09, 0.035, pan: 0.3) { t in
                seed = seed &* 1664525 &+ 1013904223
                return exp(-t * 45) * (Double(seed >> 8) / Double(1 << 23) - 1)
            }
        }
        // A light echo, then keep peaks safely below full scale.
        let delay = Int(0.19 * rate)
        for index in delay..<count {
            let echo = left[index - delay]
            left[index] += 0.22 * right[index - delay]
            right[index] += 0.22 * echo
        }
        let peak = max(left.map(abs).max() ?? 1, right.map(abs).max() ?? 1, 0.01)
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))!
        buffer.frameLength = AVAudioFrameCount(count)
        for index in 0..<count {
            buffer.floatChannelData![0][index] = left[index] / peak * 0.85
            buffer.floatChannelData![1][index] = right[index] / peak * 0.85
        }
        let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2,
                                                               AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false])
        try file.write(from: buffer)
    }
}

// MARK: - Stand-ins

private final class PromoClock: @unchecked Sendable { var time = 0.0 }

private struct PromoLyrics: LyricsProviding {
    var lyrics: Lyrics
    func lyrics(title: String, artist: String, album: String?, duration: Double?, preference: LyricsPreference) async -> LyricsOutcome { .synced(lyrics) }
}

private struct PromoArtwork: ArtworkProviding {
    var palette: Palette
    func load(_ url: URL) async -> (image: CGImage, palette: Palette?)? { (PreviewRenderer.artwork(palette), palette) }
}
#endif
