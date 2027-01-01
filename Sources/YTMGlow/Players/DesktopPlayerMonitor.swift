import AppKit
import YTMGlowCore

/// Polls the enabled desktop players while they run and reports them as
/// bridge events, exactly like a browser tab. Never launches a player.
@MainActor
final class DesktopPlayerMonitor: ObservableObject {
    /// Players macOS won't let us read (Automation permission refused).
    @Published private(set) var denied: Set<DesktopPlayer> = []

    private let onEvent: (BridgeEvent) -> Void
    private let runner = ScriptRunner()
    private var enabled: Set<DesktopPlayer> = []
    private var connected: Set<DesktopPlayer> = []
    private var playing: Set<DesktopPlayer> = []
    private var inFlight: Set<DesktopPlayer> = []
    private var timer: Timer?
    private var ticks = 0

    init(onEvent: @escaping (BridgeEvent) -> Void) {
        self.onEvent = onEvent
        for player in DesktopPlayer.allCases {
            DistributedNotificationCenter.default().addObserver(forName: .init(player.changeNotification), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.poll(player) }
            }
        }
    }

    func setEnabled(_ players: Set<DesktopPlayer>) {
        guard players != enabled else { return }
        for player in enabled.subtracting(players) { disconnect(player) }
        denied.formIntersection(players)
        enabled = players
        timer?.invalidate()
        timer = nil
        guard !players.isEmpty else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        players.forEach(poll)
    }

    /// Every second while playing (catches seeks), every five otherwise.
    private func tick() {
        ticks += 1
        for player in enabled where playing.contains(player) || ticks % 5 == 0 { poll(player) }
    }

    private func poll(_ player: DesktopPlayer) {
        guard enabled.contains(player), !inFlight.contains(player) else { return }
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: player.bundleID).isEmpty else {
            return disconnect(player)
        }
        inFlight.insert(player)
        runner.run(player) { [weak self] result in
            MainActor.assumeIsolated { self?.finish(player, result) }
        }
    }

    private func finish(_ player: DesktopPlayer, _ result: ScriptRunner.Result) {
        inFlight.remove(player)
        guard enabled.contains(player) else { return }
        if result == .denied {
            if !denied.contains(player) { denied.insert(player) }
        } else if denied.contains(player) {
            denied.remove(player)
        }
        switch result {
        case let .playing(reply):
            if connected.insert(player).inserted { onEvent(.connected(player.clientID)) }
            if reply.playing { playing.insert(player) } else { playing.remove(player) }
            onEvent(.message(player.clientID, .state(player.state(from: reply))))
        case .nothing, .denied:
            disconnect(player)
        case .failed:
            break // busy; the engine freezes playback if this keeps up
        }
    }

    private func disconnect(_ player: DesktopPlayer) {
        playing.remove(player)
        if connected.remove(player) != nil { onEvent(.disconnected(player.clientID)) }
    }
}

/// Runs the scripts on one background queue, so a slow player or the
/// permission prompt never blocks the overlays.
private final class ScriptRunner: @unchecked Sendable {
    enum Result: Equatable, Sendable {
        case playing(DesktopPlayer.Reply)
        case nothing, denied, failed
    }

    private let queue = DispatchQueue(label: "io.github.saandeepb.lumioke.players", qos: .userInitiated)
    private var scripts: [DesktopPlayer: NSAppleScript] = [:] // only touched on `queue`

    func run(_ player: DesktopPlayer, completion: @escaping @Sendable (Result) -> Void) {
        queue.async {
            let result = autoreleasepool { self.execute(player) }
            DispatchQueue.main.async { completion(result) }
        }
    }

    private func execute(_ player: DesktopPlayer) -> Result {
        guard let script = scripts[player] ?? NSAppleScript(source: player.script) else { return .failed }
        scripts[player] = script
        var error: NSDictionary?
        let list = script.executeAndReturnError(&error)
        if let error {
            let code = error[NSAppleScript.errorNumber] as? Int
            if code == Int(errAEEventNotPermitted) { return .denied }
            Log.player.error("\(player.displayName, privacy: .public) script failed: \(code ?? 0)")
            return .failed
        }
        guard list.numberOfItems == 8 else { return .nothing }
        func text(_ index: Int) -> String { list.atIndex(index)?.stringValue ?? "" }
        func number(_ index: Int) -> Double { list.atIndex(index)?.doubleValue ?? 0 }
        return .playing(.init(playing: list.atIndex(1)?.booleanValue ?? false, id: text(2), title: text(3), artist: text(4),
                              album: text(5), duration: number(6), position: number(7), artwork: text(8)))
    }
}
