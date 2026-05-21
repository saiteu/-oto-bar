import AppKit
import SwiftUI

@main
struct NowPlayingBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = SpotifyNowPlayingModel()
    private let settings = AppSettings()
    private var statusController: StatusItemController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusController = StatusItemController(model: model, settings: settings)
        model.startPolling()
    }
}

@MainActor
final class AppSettings: ObservableObject {
    private static let menuBarWidthKey = "menuBarWidth"
    private static let defaultMenuBarWidth: Double = 220

    var onChange: (() -> Void)?

    @Published var menuBarWidth: Double {
        didSet {
            let clampedWidth = min(max(menuBarWidth, 160), 280)

            if clampedWidth != menuBarWidth {
                menuBarWidth = clampedWidth
                return
            }

            UserDefaults.standard.set(clampedWidth, forKey: Self.menuBarWidthKey)
            onChange?()
        }
    }

    init() {
        let savedWidth = UserDefaults.standard.double(forKey: Self.menuBarWidthKey)
        menuBarWidth = savedWidth > 0 ? savedWidth : Self.defaultMenuBarWidth
    }
}

@MainActor
final class StatusItemController: NSObject, ObservableObject {
    private static let marqueeThreshold = 32
    private static let marqueeVisibleCharacters = 32
    private static let marqueeGap = "     "
    private static let minimumLength: CGFloat = 150
    private static let titleHorizontalPadding: CGFloat = 44

    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let statusView = NowPlayingStatusView(frame: NSRect(x: 0, y: 0, width: minimumLength, height: NSStatusBar.system.thickness))
    private let popover = NSPopover()
    private let model: SpotifyNowPlayingModel
    private let settings: AppSettings
    private var observation: NSKeyValueObservation?
    private var marqueeTimer: Timer?
    private var marqueeTitle = ""
    private var marqueeOffset = 0

    init(model: SpotifyNowPlayingModel, settings: AppSettings) {
        self.model = model
        self.settings = settings
        super.init()

        popover.behavior = .transient
        popover.contentSize = NSSize(width: 400, height: 320)
        popover.contentViewController = NSHostingController(rootView: NowPlayingPopoverView(model: model, settings: settings))

        if let button = statusItem.button {
            button.action = #selector(togglePopover)
            button.target = self
            button.title = ""
            button.image = nil
            statusView.autoresizingMask = [.width, .height]
            button.addSubview(statusView)
        }

        model.onChange = { [weak self] in
            Task { @MainActor in
                self?.updateStatusItem()
            }
        }

        settings.onChange = { [weak self] in
            self?.updateStatusItem()
        }

        updateStatusItem()
    }

    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }

        if popover.isShown {
            popover.performClose(nil)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func updateStatusItem() {
        updateMenuBarTitle()
        statusView.toolTip = model.tooltipTitle

        let image = model.menuBarArtwork ?? NSImage(systemSymbolName: "music.note", accessibilityDescription: "Now playing")
        image?.size = NSSize(width: 18, height: 18)
        statusView.image = image
    }

    private func updateMenuBarTitle() {
        let title = model.menuBarTitle

        guard title.count > Self.marqueeThreshold else {
            stopMarquee()
            setStatusLength(measuredLength(for: title))
            statusView.title = title
            return
        }

        setStatusLength(settings.menuBarWidth)

        if title != marqueeTitle {
            marqueeTitle = title
            marqueeOffset = 0
        }

        statusView.title = marqueeText()
        startMarquee()
    }

    private func startMarquee() {
        guard marqueeTimer == nil else { return }

        marqueeTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.advanceMarquee()
            }
        }
    }

    private func stopMarquee() {
        marqueeTimer?.invalidate()
        marqueeTimer = nil
        marqueeTitle = ""
        marqueeOffset = 0
    }

    private func advanceMarquee() {
        guard !marqueeTitle.isEmpty else { return }

        let sourceCount = Array(marqueeTitle + Self.marqueeGap).count
        marqueeOffset = (marqueeOffset + 1) % max(sourceCount, 1)
        statusView.title = marqueeText()
    }

    private func marqueeText() -> String {
        let characters = Array(marqueeTitle + Self.marqueeGap)
        guard characters.count > Self.marqueeVisibleCharacters else { return marqueeTitle }

        let visibleCharacters = (0..<Self.marqueeVisibleCharacters).map { index in
            characters[(marqueeOffset + index) % characters.count]
        }

        return String(visibleCharacters)
    }

    private func measuredLength(for title: String) -> CGFloat {
        let font = NSFont.menuBarFont(ofSize: 0)
        let width = ceil((title as NSString).size(withAttributes: [.font: font]).width)
        return min(max(width + Self.titleHorizontalPadding, Self.minimumLength), settings.menuBarWidth)
    }

    private func setStatusLength(_ length: Double) {
        let cgLength = CGFloat(length)
        statusItem.length = cgLength
        statusView.frame = NSRect(x: 0, y: 0, width: cgLength, height: NSStatusBar.system.thickness)
    }
}

final class NowPlayingStatusView: NSView {
    private let imageView = NSImageView(frame: .zero)
    private var renderedTitle = ""
    private let titleFont = NSFont.menuBarFont(ofSize: 0)

    var image: NSImage? {
        get { imageView.image }
        set { imageView.image = newValue }
    }

    var title: String {
        get { renderedTitle }
        set {
            renderedTitle = newValue
            needsDisplay = true
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    override func layout() {
        super.layout()

        let imageSize: CGFloat = 18
        let horizontalPadding: CGFloat = 8
        let imageY = floor((bounds.height - imageSize) / 2)

        imageView.frame = NSRect(x: horizontalPadding, y: imageY, width: imageSize, height: imageSize)

        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        let imageSize: CGFloat = 18
        let horizontalPadding: CGFloat = 8
        let imageTitleGap: CGFloat = 5
        let titleX = horizontalPadding + imageSize + imageTitleGap
        let titleWidth = max(bounds.width - titleX - horizontalPadding, 0)
        let titleRect = NSRect(x: titleX, y: -1, width: titleWidth, height: bounds.height)

        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineBreakMode = .byClipping
        paragraphStyle.alignment = .left

        renderedTitle.draw(
            with: titleRect,
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [
                .font: titleFont,
                .foregroundColor: NSColor.labelColor,
                .paragraphStyle: paragraphStyle
            ]
        )
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    private func setup() {
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.wantsLayer = true
        imageView.layer?.cornerRadius = 4
        imageView.layer?.masksToBounds = true

        addSubview(imageView)
    }
}

struct NowPlayingPopoverView: View {
    @ObservedObject var model: SpotifyNowPlayingModel
    @ObservedObject var settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 14) {
                ArtworkView(url: model.track.artworkURL, size: 136)

                VStack(alignment: .leading, spacing: 8) {
                    PlaybackPill(state: model.track.playbackState)

                    Text(model.track.title.isEmpty ? model.menuBarTitle : model.track.title)
                        .font(.title3.weight(.semibold))
                        .lineLimit(3)
                        .textSelection(.enabled)

                    Text(model.track.artist.isEmpty ? "Unknown artist" : model.track.artist)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .textSelection(.enabled)

                    if !model.track.album.isEmpty {
                        Text(model.track.album)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Divider()

            HStack(spacing: 14) {
                Spacer()

                IconButton(systemName: "backward.fill", label: "Previous Track") {
                    model.runControl(.previous)
                }
                .disabled(!model.canControlSpotify)

                IconButton(
                    systemName: model.track.playbackState == .playing ? "pause.fill" : "play.fill",
                    label: model.track.playbackState == .playing ? "Pause" : "Play"
                ) {
                    model.runControl(.playPause)
                }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(!model.canControlSpotify)

                IconButton(systemName: "forward.fill", label: "Next Track") {
                    model.runControl(.next)
                }
                .disabled(!model.canControlSpotify)

                Spacer()
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label("Menu bar width", systemImage: "textformat.size")
                    Spacer()
                    Text("\(Int(settings.menuBarWidth))")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .font(.caption)

                Slider(value: $settings.menuBarWidth, in: 160...280, step: 10)
            }

            Divider()

            HStack {
                Button {
                    model.refresh()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }

                Spacer()

                Button {
                    NSApplication.shared.terminate(nil)
                } label: {
                    Label("Quit", systemImage: "power")
                }
                .keyboardShortcut("q")
            }
        }
        .padding(16)
        .frame(width: 400)
        .background(.regularMaterial)
    }
}

struct PlaybackPill: View {
    let state: PlaybackState

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(tint)
                .frame(width: 7, height: 7)

            Text(state.displayName)
                .font(.caption.weight(.semibold))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(tint.opacity(0.12), in: Capsule())
    }

    private var tint: Color {
        switch state {
        case .playing:
            return .green
        case .paused:
            return .orange
        case .stopped, .notRunning, .unknown:
            return .secondary
        }
    }
}

struct IconButton: View {
    let systemName: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 19, weight: .semibold))
                .frame(width: 42, height: 42)
                .contentShape(Rectangle())
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .help(label)
        .accessibilityLabel(label)
    }
}

struct ArtworkView: View {
    let url: URL?
    let size: CGFloat

    var body: some View {
        Group {
            if let url {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .scaledToFill()
                    default:
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var placeholder: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .fill(.quaternary)
            Image(systemName: "music.note")
                .font(.system(size: size * 0.32))
                .foregroundStyle(.secondary)
        }
    }
}

@MainActor
final class SpotifyNowPlayingModel: ObservableObject {
    @Published private(set) var track = SpotifyTrack.empty
    @Published private(set) var menuBarArtwork: NSImage?

    var onChange: (() -> Void)?

    private var pollingTask: Task<Void, Never>?
    private var artworkTask: Task<Void, Never>?

    var canControlSpotify: Bool {
        track.playbackState != .notRunning && track.playbackState != .unknown
    }

    var menuBarTitle: String {
        switch track.playbackState {
        case .notRunning:
            return "Spotify not running"
        case .playing:
            return "♪ \(track.artist) - \(track.title)"
        case .paused, .stopped, .unknown:
            return "Not playing"
        }
    }

    var tooltipTitle: String {
        guard !track.artist.isEmpty || !track.title.isEmpty else { return menuBarTitle }
        return "\(track.artist) - \(track.title)"
    }

    func startPolling() {
        guard pollingTask == nil else { return }

        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshAsync()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    func refresh() {
        Task {
            await refreshAsync()
        }
    }

    func runControl(_ control: SpotifyControl) {
        Task {
            await AppleScriptSpotifyClient.runControl(control)
            await refreshAsync()
        }
    }

    private func refreshAsync() async {
        let previousArtworkURL = track.artworkURL
        let newTrack = await AppleScriptSpotifyClient.fetchCurrentTrack()
        track = newTrack

        if newTrack.artworkURL != previousArtworkURL {
            loadMenuBarArtwork(from: newTrack.artworkURL)
        }

        onChange?()
    }

    private func loadMenuBarArtwork(from url: URL?) {
        artworkTask?.cancel()
        menuBarArtwork = nil
        onChange?()

        guard let url else { return }

        artworkTask = Task { [weak self] in
            guard let image = await ArtworkLoader.loadMenuBarImage(from: url) else { return }
            await MainActor.run {
                self?.menuBarArtwork = image
                self?.onChange?()
            }
        }
    }

}

struct SpotifyTrack: Equatable {
    var title: String
    var artist: String
    var album: String
    var playbackState: PlaybackState
    var artworkURL: URL?

    static let empty = SpotifyTrack(
        title: "",
        artist: "",
        album: "",
        playbackState: .notRunning,
        artworkURL: nil
    )
}

enum PlaybackState: String, Equatable {
    case playing
    case paused
    case stopped
    case notRunning
    case unknown

    var displayName: String {
        switch self {
        case .playing:
            return "Playing"
        case .paused:
            return "Paused"
        case .stopped:
            return "Stopped"
        case .notRunning:
            return "Spotify not running"
        case .unknown:
            return "Unknown"
        }
    }
}

enum SpotifyControl {
    case playPause
    case next
    case previous

    var appleScriptCommand: String {
        switch self {
        case .playPause:
            return "playpause"
        case .next:
            return "next track"
        case .previous:
            return "previous track"
        }
    }
}

enum ArtworkLoader {
    static func loadMenuBarImage(from url: URL) async -> NSImage? {
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            guard let image = NSImage(data: data) else { return nil }
            return image.resizedForMenuBar()
        } catch {
            NSLog("Artwork load error: \(error.localizedDescription)")
            return nil
        }
    }
}

enum AppleScriptSpotifyClient {
    private static let separator = "\u{1F}"

    // macOS will ask for Automation permission the first time this app sends
    // Apple Events to Spotify. If the user denies it, enable permission later in
    // System Settings > Privacy & Security > Automation for NowPlayingBar.
    static func fetchCurrentTrack() async -> SpotifyTrack {
        await Task.detached(priority: .background) {
            let script = """
            tell application "Spotify"
                if it is running then
                    set playbackState to player state as string

                    try
                        set trackName to name of current track
                        set artistName to artist of current track
                        set albumName to album of current track
                        set artURL to artwork url of current track
                    on error
                        set trackName to ""
                        set artistName to ""
                        set albumName to ""
                        set artURL to ""
                    end try

                    return playbackState & "\(separator)" & trackName & "\(separator)" & artistName & "\(separator)" & albumName & "\(separator)" & artURL
                else
                    return "notRunning\(separator)\(separator)\(separator)\(separator)"
                end if
            end tell
            """

            guard let result = run(script) else {
                return SpotifyTrack(
                    title: "",
                    artist: "",
                    album: "",
                    playbackState: .unknown,
                    artworkURL: nil
                )
            }

            let parts = result.components(separatedBy: separator)
            let state = PlaybackState(rawValue: parts[safe: 0] ?? "") ?? .unknown

            return SpotifyTrack(
                title: parts[safe: 1] ?? "",
                artist: parts[safe: 2] ?? "",
                album: parts[safe: 3] ?? "",
                playbackState: state,
                artworkURL: URL(string: parts[safe: 4] ?? "")
            )
        }.value
    }

    static func runControl(_ control: SpotifyControl) async {
        await Task.detached(priority: .userInitiated) {
            let script = """
            tell application "Spotify"
                if it is running then
                    \(control.appleScriptCommand)
                end if
            end tell
            """

            _ = run(script)
        }.value
    }

    private static func run(_ source: String) -> String? {
        var error: NSDictionary?
        let script = NSAppleScript(source: source)
        let output = script?.executeAndReturnError(&error)

        if let error {
            NSLog("AppleScript error: \(error)")
            return nil
        }

        return output?.stringValue
    }
}

extension NSImage {
    func resizedForMenuBar() -> NSImage {
        let targetSize = NSSize(width: 18, height: 18)
        let newImage = NSImage(size: targetSize)

        newImage.lockFocus()
        NSGraphicsContext.current?.imageInterpolation = .high

        let sourceRect = centeredSquareRect()
        let destinationRect = NSRect(origin: .zero, size: targetSize)
        let path = NSBezierPath(roundedRect: destinationRect, xRadius: 4, yRadius: 4)

        path.addClip()
        draw(in: destinationRect, from: sourceRect, operation: .copy, fraction: 1)
        newImage.unlockFocus()
        newImage.isTemplate = false

        return newImage
    }

    private func centeredSquareRect() -> NSRect {
        let square = min(size.width, size.height)
        return NSRect(
            x: (size.width - square) / 2,
            y: (size.height - square) / 2,
            width: square,
            height: square
        )
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
