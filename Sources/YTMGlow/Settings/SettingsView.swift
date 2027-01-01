import SwiftUI
import YTMGlowCore

/// Everything in the menu bar popover.
struct SettingsView: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var engine: PlayerEngine
    @ObservedObject var lockScreen: LockScreenController
    @ObservedObject var launchAtLogin: LaunchAtLogin
    var extensionSetup: ExtensionSetup
    @ObservedObject var license: LicenseManager
    @ObservedObject var players: DesktopPlayerMonitor
    var onQuit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Header(engine: engine)
            NowPlayingCard(engine: engine)
            if let config = license.config { LicenseSection(license: license, config: config) }
            if license.isEntitled { GlowSection(settings: settings, engine: engine) }
            LyricsSection(settings: settings, engine: engine)
            KaraokeScreenSection(settings: settings)
            PlayersSection(settings: settings, players: players)
            ExperimentalSection(settings: settings, lockScreen: lockScreen)
            GeneralSection(launchAtLogin: launchAtLogin, extensionSetup: extensionSetup, onQuit: onQuit)
        }
        .padding(16)
        .frame(width: 360)
        .toggleStyle(.switch)
        .controlSize(.small)
    }
}

// MARK: - Header & now playing

private struct Header: View {
    @ObservedObject var engine: PlayerEngine

    var body: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(LinearGradient(colors: [Color(red: 1, green: 0.36, blue: 0.78), Color(red: 0.35, green: 0.78, blue: 1)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 2.5)
                .frame(width: 22, height: 18)
                .shadow(color: Color(red: 1, green: 0.36, blue: 0.78).opacity(0.6), radius: 4)
            Text("Lumioke").font(.headline)
            Spacer()
            StatusPill(text: statusText, color: statusColor)
        }
    }

    private var statusText: String {
        switch engine.bridgeStatus {
        case .starting: return "Starting…"
        case .failed: return "Bridge error"
        case .listening: return engine.isConnected ? "Connected" : "Waiting for music"
        }
    }

    private var statusColor: Color {
        switch engine.bridgeStatus {
        case .failed: return .red
        case .starting: return .gray
        case .listening: return engine.isConnected ? .green : .orange
        }
    }
}

private struct StatusPill: View {
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(.quaternary.opacity(0.6)))
    }
}

private struct NowPlayingCard: View {
    @ObservedObject var engine: PlayerEngine

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let art = engine.artwork {
                    Image(decorative: art, scale: 1).resizable().aspectRatio(contentMode: .fill)
                } else {
                    LinearGradient(colors: paletteColors, startPoint: .topLeading, endPoint: .bottomTrailing)
                        .overlay(Image(systemName: "music.note").foregroundStyle(.white.opacity(0.8)))
                }
            }
            .frame(width: 46, height: 46)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(engine.track?.title ?? "Nothing playing")
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text(engine.track?.artist ?? hint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                HStack(spacing: 8) {
                    Label(lyricsText, systemImage: "quote.bubble").lineLimit(1)
                    Label(beatText, systemImage: "waveform").lineLimit(1)
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.quaternary.opacity(0.45)))
    }

    private var paletteColors: [Color] {
        let (a, b) = engine.palette?.glowColors ?? ThemeColors.fallbackGlow
        return [a.swiftUI, b.swiftUI]
    }

    private var hint: String {
        if case let .failed(message) = engine.bridgeStatus { return message }
        return engine.isConnected ? "Play a song to begin" : "Play YouTube Music in Chrome, or turn on Spotify below"
    }

    private var lyricsText: String {
        switch engine.lyricsStatus {
        case .idle: return "Lyrics —"
        case .loading: return "Finding lyrics…"
        case let .synced(lyrics): return lyrics.transliteratedFrom == nil ? "Synced lyrics" : "Synced · English letters"
        case .plainOnly: return "No synced lyrics"
        case .instrumental: return "Instrumental"
        case .notFound: return "No lyrics found"
        case .failed: return "Lyrics offline"
        }
    }

    private var beatText: String {
        switch engine.tapStatus {
        case .active: return "Beat sync"
        case .pending: return "Click the YTM tab"
        case .failed: return "Steady (no audio tap)"
        case .off, nil: return "Steady"
        }
    }
}

// MARK: - Sections

private struct SectionCard<Content: View>: View {
    let title: String
    let systemImage: String
    @Binding var isOn: Bool
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(title, systemImage: systemImage).font(.system(size: 13, weight: .semibold))
                Spacer()
                Toggle(title, isOn: $isOn).labelsHidden()
            }
            if isOn {
                VStack(alignment: .leading, spacing: 9) { content }
                    .transition(.opacity)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.quaternary.opacity(0.3)))
        .animation(.easeInOut(duration: 0.15), value: isOn)
    }
}

private struct GlowSection: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var engine: PlayerEngine

    var body: some View {
        SectionCard(title: "Edge glow", systemImage: "rectangle.dashed", isOn: $settings.glowEnabled) {
            Picker("Mode", selection: $settings.glowMode) {
                ForEach(GlowMode.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            LabeledSlider(title: "Thickness", value: $settings.glowThickness, range: 8...160, format: { "\(Int($0)) pt" })
            LabeledSlider(title: "Intensity", value: $settings.glowIntensity, range: 0.1...1, format: { "\(Int($0 * 100))%" })

            ColorSourceRow(source: $settings.glowColorSource) {
                HexColorWell(hex: $settings.glowCustomA)
                HexColorWell(hex: $settings.glowCustomB)
            }
        }
    }
}

private struct LyricsSection: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var engine: PlayerEngine

    var body: some View {
        SectionCard(title: "Lyrics", systemImage: "music.mic", isOn: $settings.lyricsEnabled) {
            Picker("Style", selection: $settings.lyricsStyle) {
                ForEach(LyricsStyle.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            HStack(spacing: 8) {
                Text("Animation").frame(width: 64, alignment: .leading)
                Picker("Animation", selection: $settings.lyricsAnimation) {
                    ForEach(LyricsAnimation.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            .font(.caption)
            .help("Light up: words switch on. Pop: words spring up as they're sung. Karaoke: color sweeps through each word (redraws every frame while playing).")

            ColorSourceRow(source: $settings.lyricsColorSource) {
                HexColorWell(hex: $settings.lyricsCustomColor)
            }

            LabeledSlider(title: "Size", value: $settings.lyricsScale, range: 0.7...1.6, format: { String(format: "%.0f%%", $0 * 100) })

            HStack(spacing: 6) {
                Text("Timing").frame(width: 64, alignment: .leading)
                Button { settings.lyricsOffset = max(-5, settings.lyricsOffset - 0.1) } label: { Image(systemName: "minus") }
                Text(offsetText).monospacedDigit().frame(minWidth: 56)
                Button { settings.lyricsOffset = min(5, settings.lyricsOffset + 0.1) } label: { Image(systemName: "plus") }
                Spacer()
                Button("Reset") { settings.lyricsOffset = 0 }.disabled(settings.lyricsOffset == 0)
            }
            .font(.caption)

            HStack(spacing: 8) {
                Text("Indian").frame(width: 64, alignment: .leading)
                Picker("Indian lyrics", selection: $settings.lyricsWriting) {
                    Text("English letters").tag(LyricsPreference.Writing.english)
                    Text("Original script").tag(LyricsPreference.Writing.original)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            .font(.caption)
            .help("English letters: Telugu, Hindi, Tamil and other Indian lyrics are shown romanized, using a romanized version when one exists and transliterating on your Mac otherwise. Original script: తెలుగు, हिन्दी, தமிழ்… when available.")

            HStack(spacing: 8) {
                Text("Language").frame(width: 64, alignment: .leading)
                Picker("Language", selection: $settings.lyricsLanguage) {
                    Text("Auto").tag("auto")
                    ForEach(IndianLanguage.allCases, id: \.rawValue) { language in
                        Text(language.displayName).tag(language.rawValue)
                    }
                }
                .labelsHidden()
                .frame(width: 130)
                Spacer(minLength: 0)
            }
            .font(.caption)
            .help("Your language. Film songs are often released in several languages with the same title; this picks your language's version when YouTube Music doesn't say which it is.")

            if settings.proUnlocked {
                SwitchRow(title: "Beat animation when there are no lyrics", isOn: $settings.beatWhenNoLyrics)
            }
            SwitchRow(title: "Keep display awake while playing", isOn: $settings.keepDisplayAwake)

            if case .failed = engine.lyricsStatus {
                Button("Retry lyrics lookup") { engine.retryLyrics() }.font(.caption)
            }
        }
    }

    private var offsetText: String {
        let rounded = (settings.lyricsOffset * 10).rounded() / 10
        if rounded == 0 { return "0.0 s" }
        return String(format: "%+.1f s", rounded)
    }
}

private struct KaraokeScreenSection: View {
    @ObservedObject var settings: AppSettings
    @State private var displays: [DisplayInfo] = []

    var body: some View {
        SectionCard(title: "Karaoke screen", systemImage: "tv", isOn: $settings.stageEnabled) {
            HStack(spacing: 8) {
                Text("Display").frame(width: 64, alignment: .leading)
                Picker("Display", selection: $settings.stageDisplayID) {
                    Text("Automatic (other display)").tag(UInt32(0))
                    ForEach(displays, id: \.id) { display in
                        Text(display.isMain ? "\(display.name) (main)" : display.name).tag(display.id)
                    }
                }
                .labelsHidden()
            }
            .font(.caption)
            SwitchRow(title: "Color male and female voices", isOn: $settings.singerColors)
                .help("Listens to the song on this Mac to tell the singers apart. Needs YouTube Music; with other apps, mark singers with M, F and B.")
            Text(caption)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { displays = StageController.displays() }
    }

    private var caption: String {
        if StageDisplayPicker.pick(displays, preferredID: settings.stageDisplayID) == nil {
            return "Connect a second display, or pick this one, to use the karaoke screen."
        }
        return "Full-screen karaoke on that display while music plays. Press Esc or the × to close."
    }
}

private struct PlayersSection: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var players: DesktopPlayerMonitor

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SwitchRow(title: "Follow the Spotify app", isOn: $settings.spotifyEnabled)
            SwitchRow(title: "Follow the Apple Music app", isOn: $settings.appleMusicEnabled)
            if !players.denied.isEmpty {
                Button("Allow Lumioke in System Settings → Automation") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!)
                }
                .font(.caption2)
            }
        }
        .padding(.horizontal, 12)
        .help("Reads the current song from the desktop app; macOS asks for permission once. YouTube Music uses the browser extension. The glow stays steady because these apps don't share their audio.")
    }
}

private struct LicenseSection: View {
    @ObservedObject var license: LicenseManager
    let config: LicenseConfig
    @State private var key = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if license.isEntitled {
                HStack {
                    Label("Pro is on", systemImage: "checkmark.seal")
                    Spacer()
                    Button("Remove from this Mac") { Task { await license.deactivate() } }
                }
            } else {
                Text("Light up your screen with Pro").font(.system(size: 13, weight: .semibold))
                Text("Edge glow in the album's colors that moves with the beat, and beat visuals for songs without lyrics.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button(config.price.isEmpty ? "Get Pro" : "Get Pro for \(config.price)") { NSWorkspace.shared.open(config.checkoutURL) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                HStack {
                    TextField("License key from your email", text: $key).textFieldStyle(.roundedBorder).onSubmit(activate)
                    Button("Activate", action: activate).disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if license.hasKey {
                    Button("Check my license again") { Task { await license.refresh(force: true) } }
                }
            }
            if let message = license.message {
                Text(message).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.caption)
        .disabled(license.isBusy)
        .padding(.horizontal, 12)
    }

    private func activate() {
        Task { await license.activate(key) }
    }
}

private struct ExperimentalSection: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var lockScreen: LockScreenController

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Show on lock screen", systemImage: "lock.display").font(.system(size: 12, weight: .semibold))
                Spacer()
                Toggle("Show on lock screen", isOn: $settings.lockScreenEnabled).labelsHidden()
            }
            Text(caption)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.orange.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
    }

    private var caption: String {
        switch lockScreen.status {
        case let .unsupported(reason): return "Not available on this macOS (\(reason))."
        case .showing: return "Showing on the lock screen now."
        default: return "Experimental. Uses private macOS APIs and may stop working after an update."
        }
    }
}

private struct GeneralSection: View {
    @ObservedObject var launchAtLogin: LaunchAtLogin
    var extensionSetup: ExtensionSetup
    var onQuit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SwitchRow(title: "Open at login", isOn: Binding(get: { launchAtLogin.isEnabled }, set: { launchAtLogin.setEnabled($0) }))
            if launchAtLogin.needsApproval {
                Button("Allow in System Settings → Login Items") { launchAtLogin.openLoginItemsSettings() }
                    .font(.caption2)
            }
            if let message = launchAtLogin.errorMessage {
                Text(message).font(.caption2).foregroundStyle(.red)
            }
            HStack {
                Button {
                    extensionSetup.revealExtension()
                } label: {
                    Label("Browser extension…", systemImage: "puzzlepiece.extension")
                }
                .help("Copies the Chrome extension to a stable folder and shows it in Finder. Load it from chrome://extensions → Load unpacked.")
                Spacer()
                Text("v\(AppDelegate.appVersion)").foregroundStyle(.tertiary)
                Button("Quit", action: onQuit)
            }
            .font(.caption)
        }
        .onAppear { launchAtLogin.refresh() }
    }
}

// MARK: - Controls

/// Caption-sized label with its switch aligned to the trailing edge.
private struct SwitchRow: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        HStack {
            Text(title).font(.caption)
            Spacer()
            Toggle(title, isOn: $isOn).labelsHidden()
        }
    }
}

private struct LabeledSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let format: (Double) -> String

    var body: some View {
        HStack(spacing: 8) {
            Text(title).frame(width: 64, alignment: .leading)
            Slider(value: $value, in: range)
            Text(format(value)).monospacedDigit().foregroundStyle(.secondary).frame(width: 44, alignment: .trailing)
        }
        .font(.caption)
    }
}

private struct ColorSourceRow<Wells: View>: View {
    @Binding var source: ColorSource
    @ViewBuilder var wells: Wells

    var body: some View {
        HStack(spacing: 8) {
            Text("Colors").frame(width: 64, alignment: .leading)
            Picker("Colors", selection: $source) {
                ForEach(ColorSource.allCases) { Text($0.label).tag($0) }
            }
            .labelsHidden()
            .frame(width: 110)
            if source == .custom { wells }
            Spacer(minLength: 0)
        }
        .font(.caption)
    }
}

/// Color well bound to a "#RRGGBB" string.
private struct HexColorWell: View {
    @Binding var hex: String

    var body: some View {
        ColorPicker("", selection: Binding(
            get: { (SRGBColor(hex: hex) ?? SRGBColor(r: 1, g: 1, b: 1)).swiftUI },
            set: { hex = SRGBColor($0).hex }
        ), supportsOpacity: false)
        .labelsHidden()
        .frame(width: 34)
    }
}
