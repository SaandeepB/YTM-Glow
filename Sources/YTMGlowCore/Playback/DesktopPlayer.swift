import Foundation

/// Native music apps read over AppleScript (needs the user's Automation permission).
public enum DesktopPlayer: String, CaseIterable, Sendable {
    case spotify, appleMusic

    public var displayName: String { self == .spotify ? "Spotify" : "Apple Music" }
    public var bundleID: String { self == .spotify ? "com.spotify.client" : "com.apple.Music" }

    /// Broadcast by the player on play, pause and track changes.
    public var changeNotification: String {
        self == .spotify ? "com.spotify.client.PlaybackStateChanged" : "com.apple.Music.playerInfo"
    }

    /// Takes the place of a WebSocket connection id in `PlayerEngine`; those count up from 1.
    public var clientID: BridgeClientID { BridgeClientID(raw: self == .spotify ? -1 : -2) }

    /// Returns {} when nothing is loaded, else
    /// {playing, id, title, artist, album, duration, position, artwork URL}.
    /// Addressed by bundle id so a missing app is an error, not a "Where is…?" dialog.
    public var script: String {
        let id = self == .spotify ? "id of t" : "persistent ID of t"
        let art = self == .spotify ? "artwork url of t" : "\"\""
        return """
        with timeout of 3 seconds
            tell application id "\(bundleID)"
                if player state is stopped then return {}
                set t to current track
                set art to ""
                try
                    set art to \(art)
                end try
                return {player state is playing, \(id), name of t, artist of t, album of t, duration of t, player position, art}
            end tell
        end timeout
        """
    }

    /// What the script returned, already converted from Apple event descriptors.
    public struct Reply: Equatable, Sendable {
        public var playing: Bool
        public var id: String
        public var title: String
        public var artist: String
        public var album: String
        /// As reported: milliseconds from Spotify, seconds from Apple Music.
        public var duration: Double
        public var position: Double
        public var artwork: String

        public init(playing: Bool, id: String, title: String, artist: String, album: String, duration: Double, position: Double, artwork: String) {
            self.playing = playing
            self.id = id
            self.title = title
            self.artist = artist
            self.album = album
            self.duration = duration
            self.position = position
            self.artwork = artwork
        }
    }

    /// The same message a browser tab would send.
    public func state(from reply: Reply) -> StateMessage {
        let seconds = self == .spotify ? reply.duration / 1000 : reply.duration
        let artwork = reply.artwork.replacingOccurrences(of: "http://", with: "https://", options: .anchored)
        let track = reply.title.isEmpty ? nil : TrackPayload(
            title: reply.title, artist: reply.artist, album: reply.album.isEmpty ? nil : reply.album,
            artwork: artwork.isEmpty ? nil : [ArtworkImage(src: artwork)], videoId: reply.id
        )
        return StateMessage(
            source: rawValue, track: track,
            playback: PlaybackPayload(position: max(0, reply.position), duration: seconds > 0 ? seconds : nil, paused: !reply.playing),
            tap: .off, ad: reply.id.hasPrefix("spotify:ad:")
        )
    }
}
