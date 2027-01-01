import Foundation
import Testing
@testable import YTMGlowCore

@Suite @MainActor struct DesktopPlayerTests {
    private func reply(playing: Bool = true, id: String = "spotify:track:1", position: Double = 12, duration: Double = 200_000) -> DesktopPlayer.Reply {
        .init(playing: playing, id: id, title: "Glass Lanterns", artist: "The Paper Moths", album: "Night Market",
              duration: duration, position: position, artwork: "http://i.scdn.co/image/abc")
    }

    @Test func spotifyReplyBecomesAState() throws {
        let state = DesktopPlayer.spotify.state(from: reply())
        #expect(state.playback?.duration == 200, "Spotify reports milliseconds")
        #expect(state.playback?.position == 12)
        #expect(state.playback?.paused == false)
        #expect(state.ad == false)
        let art = ArtworkPolicy.pick(state.track?.artwork ?? [], preferredEdge: 120)
        #expect(art?.absoluteString == "https://i.scdn.co/image/abc")
    }

    @Test func appleMusicReportsSecondsAndSpotifyAdsAreFlagged() {
        #expect(DesktopPlayer.appleMusic.state(from: reply(id: "F00", duration: 200)).playback?.duration == 200)
        #expect(DesktopPlayer.spotify.state(from: reply(id: "spotify:ad:9")).ad == true)
    }

    /// Spotify drives the same engine as a browser tab: lyrics, position, and cleanup on quit.
    @Test func spotifyDrivesTheEngine() async {
        let clock = TestClock()
        let engine = PlayerEngine(lyrics: FakeLyricsProvider(lrcByTitle: ["Glass Lanterns": "[00:10.00]One two\n[00:20.00]Three"]),
                                  artwork: FakeArtworkProvider(palette: Palette(primary: SRGBColor(r: 1, g: 0, b: 0), secondary: SRGBColor(r: 0, g: 0, b: 1), isMonochrome: false)),
                                  now: clock.closure)
        engine.lyricsDebounce = 0
        let client = DesktopPlayer.spotify.clientID
        engine.handle(.connected(client))
        engine.handle(.message(client, .state(DesktopPlayer.spotify.state(from: reply()))))
        #expect(engine.isPlaying)
        #expect(await waitUntil { engine.lyricsStatus.lyrics != nil && engine.palette != nil })
        clock.advance(2)
        #expect(engine.position() == 14)
        engine.handle(.message(client, .state(DesktopPlayer.spotify.state(from: reply(playing: false)))))
        #expect(!engine.isPlaying)
        engine.handle(.disconnected(client))
        #expect(engine.track == nil)
    }

    /// Another source's heartbeats used to keep pushing the deadline back forever.
    @Test func hungPlayerGoesStaleWhileAnotherKeepsReporting() async {
        let engine = PlayerEngine(lyrics: FakeLyricsProvider(lrcByTitle: [:]),
                                  artwork: FakeArtworkProvider(palette: Palette(primary: SRGBColor(r: 1, g: 0, b: 0), secondary: SRGBColor(r: 0, g: 0, b: 1), isMonochrome: false)))
        engine.staleAfter = 0.5
        engine.handle(.message(BridgeClientID(raw: 1), .state(DesktopPlayer.spotify.state(from: reply()))))
        #expect(engine.isPlaying)
        let paused = DesktopPlayer.appleMusic.state(from: reply(playing: false, id: "other"))
        for _ in 0..<12 {
            engine.handle(.message(BridgeClientID(raw: 2), .state(paused)))
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        #expect(!engine.isPlaying)
    }
}
