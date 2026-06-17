import AppKit
import CryptoKit
import QuartzCore
import Security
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
    private let settings = AppSettings()
    private lazy var model = SpotifyNowPlayingModel(settings: settings)
    private var statusController: StatusItemController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusController = StatusItemController(model: model, settings: settings)
        model.startPolling()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        urls.forEach { model.handleAuthorizationCallback($0) }
    }
}

@MainActor
final class AppSettings: ObservableObject {
    private static let menuBarWidthKey = "menuBarWidth"
    private static let spotifyClientIDKey = "spotifyClientID"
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

    @Published var spotifyClientID: String {
        didSet {
            UserDefaults.standard.set(spotifyClientID.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.spotifyClientIDKey)
        }
    }

    init() {
        let savedWidth = UserDefaults.standard.double(forKey: Self.menuBarWidthKey)
        menuBarWidth = savedWidth > 0 ? savedWidth : Self.defaultMenuBarWidth
        spotifyClientID = UserDefaults.standard.string(forKey: Self.spotifyClientIDKey) ?? ""
    }
}

@MainActor
final class StatusItemController: NSObject, ObservableObject {
    private static let marqueeGap = "     "
    private static let minimumLength: CGFloat = 150
    private static let titleHorizontalPadding: CGFloat = 44

    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let statusView = NowPlayingStatusView(frame: NSRect(x: 0, y: 0, width: minimumLength, height: NSStatusBar.system.thickness))
    private let popover = NSPopover()
    private let model: SpotifyNowPlayingModel
    private let settings: AppSettings
    private var settingsWindowController: NSWindowController?
    private var observation: NSKeyValueObservation?
    private var marqueeTimer: Timer?
    private var marqueeTitle = ""
    private var marqueeOffset = 0
    private var currentTrackIdentifier: String?

    init(model: SpotifyNowPlayingModel, settings: AppSettings) {
        self.model = model
        self.settings = settings
        super.init()

        popover.behavior = .transient
        popover.contentSize = NSSize(width: 430, height: 580)
        popover.contentViewController = NSHostingController(
            rootView: NowPlayingPopoverView(
                model: model,
                settings: settings,
                openSettings: { [weak self] in self?.openSettingsWindow() }
            )
        )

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

    private func openSettingsWindow() {
        popover.performClose(nil)

        if settingsWindowController == nil {
            let hostingController = NSHostingController(rootView: SettingsWindowView(model: model, settings: settings))
            let window = NSWindow(contentViewController: hostingController)
            window.title = "NowPlayingBar Settings"
            window.setContentSize(NSSize(width: 430, height: 310))
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            settingsWindowController = NSWindowController(window: window)
        }

        settingsWindowController?.showWindow(nil)
        settingsWindowController?.window?.center()
        NSApp.activate(ignoringOtherApps: true)
    }

    private func updateStatusItem() {
        updateTrackChangeEffect()
        updateMenuBarTitle()
        statusView.toolTip = model.tooltipTitle

        let image = model.menuBarArtwork ?? NSImage(systemSymbolName: "music.note", accessibilityDescription: "Now playing")
        image?.size = NSSize(width: 18, height: 18)
        statusView.image = image
    }

    private func updateTrackChangeEffect() {
        guard let newIdentifier = model.track.changeEffectIdentifier else { return }

        if let currentTrackIdentifier, currentTrackIdentifier != newIdentifier {
            statusView.playTrackChangeEffect()
        }

        currentTrackIdentifier = newIdentifier
    }

    private func updateMenuBarTitle() {
        let title = model.menuBarTitle
        let statusLength = max(CGFloat(settings.menuBarWidth), Self.minimumLength)
        setStatusLength(statusLength)

        guard measuredTitleWidth(for: title) > statusLength - Self.titleHorizontalPadding else {
            stopMarquee()
            statusView.title = title
            return
        }

        if title != marqueeTitle {
            marqueeTitle = title
            marqueeOffset = 0
        }

        statusView.title = marqueeText()
        startMarquee()
    }

    private func startMarquee() {
        guard marqueeTimer == nil else { return }

        let timer = Timer(timeInterval: 0.35, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.advanceMarquee()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        marqueeTimer = timer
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
        guard !characters.isEmpty else { return marqueeTitle }

        let rotatedCharacters = (0..<characters.count).map { index in
            characters[(marqueeOffset + index) % characters.count]
        }

        return String(rotatedCharacters) + marqueeTitle
    }

    private func measuredTitleWidth(for title: String) -> CGFloat {
        let font = NSFont.menuBarFont(ofSize: 0)
        return ceil((title as NSString).size(withAttributes: [.font: font]).width)
    }

    private func setStatusLength(_ length: Double) {
        let cgLength = CGFloat(length)
        statusItem.length = cgLength
        statusView.frame = NSRect(x: 0, y: 0, width: cgLength, height: NSStatusBar.system.thickness)
    }
}

final class NowPlayingStatusView: NSView {
    private let imageView = NSImageView(frame: .zero)
    private let trackChangeLayer = CALayer()
    private let shineLayer = CAGradientLayer()
    private let titleEffectLayer = CATextLayer()
    private let particleContainerLayer = CALayer()
    private var renderedTitle = ""
    private var suppressTitleDrawing = false
    private var effectGeneration = 0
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
        trackChangeLayer.frame = bounds.insetBy(dx: 2, dy: 1)
        particleContainerLayer.frame = bounds

        let titleRect = titleDrawingRect
        titleEffectLayer.frame = titleRect
        shineLayer.frame = NSRect(x: -70, y: 0, width: 56, height: bounds.height)

        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        guard !suppressTitleDrawing else { return }

        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineBreakMode = .byClipping
        paragraphStyle.alignment = .left

        renderedTitle.draw(
            with: titleDrawingRect,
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

    func playTrackChangeEffect() {
        effectGeneration += 1
        let generation = effectGeneration

        trackChangeLayer.removeAllAnimations()
        shineLayer.removeAllAnimations()
        titleEffectLayer.removeAllAnimations()
        imageView.layer?.removeAllAnimations()
        particleContainerLayer.sublayers?.forEach { $0.removeFromSuperlayer() }

        let highlight = CAKeyframeAnimation(keyPath: "opacity")
        highlight.values = [0, 0.82, 0.48, 0.18, 0]
        highlight.keyTimes = [0, 0.1, 0.28, 0.68, 1]
        highlight.duration = 1.45
        highlight.timingFunction = CAMediaTimingFunction(name: .easeOut)

        let artworkBounce = CAKeyframeAnimation(keyPath: "transform.scale")
        artworkBounce.values = [1, 1.48, 0.82, 1.18, 1]
        artworkBounce.keyTimes = [0, 0.2, 0.48, 0.72, 1]
        artworkBounce.duration = 0.9
        artworkBounce.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)

        let artworkGlow = CAKeyframeAnimation(keyPath: "shadowOpacity")
        artworkGlow.values = [0, 0.9, 0.35, 0]
        artworkGlow.keyTimes = [0, 0.2, 0.65, 1]
        artworkGlow.duration = 1.15

        let shine = CABasicAnimation(keyPath: "position.x")
        shine.fromValue = -42
        shine.toValue = bounds.width + 70
        shine.duration = 0.72
        shine.beginTime = CACurrentMediaTime() + 0.12
        shine.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)

        prepareTitleEffect()
        let titleSlide = CAKeyframeAnimation(keyPath: "transform.translation.x")
        titleSlide.values = [-42, 8, -3, 0]
        titleSlide.keyTimes = [0, 0.5, 0.76, 1]
        titleSlide.duration = 0.72
        titleSlide.timingFunction = CAMediaTimingFunction(name: .easeOut)

        let titleFade = CAKeyframeAnimation(keyPath: "opacity")
        titleFade.values = [0, 1, 1]
        titleFade.keyTimes = [0, 0.3, 1]
        titleFade.duration = 0.72

        trackChangeLayer.add(highlight, forKey: "trackChangeHighlight")
        imageView.layer?.add(artworkBounce, forKey: "trackChangeBounce")
        imageView.layer?.add(artworkGlow, forKey: "trackChangeGlow")
        shineLayer.add(shine, forKey: "trackChangeShine")
        titleEffectLayer.add(titleSlide, forKey: "trackChangeTitleSlide")
        titleEffectLayer.add(titleFade, forKey: "trackChangeTitleFade")
        emitParticles()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.78) { [weak self] in
            guard let self, self.effectGeneration == generation else { return }
            self.suppressTitleDrawing = false
            self.titleEffectLayer.opacity = 0
            self.needsDisplay = true
        }
    }

    private func setup() {
        wantsLayer = true
        layer?.masksToBounds = false

        trackChangeLayer.backgroundColor = NSColor.systemGreen.cgColor
        trackChangeLayer.cornerRadius = 6
        trackChangeLayer.opacity = 0
        layer?.insertSublayer(trackChangeLayer, at: 0)

        shineLayer.colors = [
            NSColor.clear.cgColor,
            NSColor.white.withAlphaComponent(0.95).cgColor,
            NSColor.systemGreen.withAlphaComponent(0.72).cgColor,
            NSColor.clear.cgColor
        ]
        shineLayer.locations = [0, 0.42, 0.58, 1]
        shineLayer.startPoint = CGPoint(x: 0, y: 0.5)
        shineLayer.endPoint = CGPoint(x: 1, y: 0.5)
        shineLayer.transform = CATransform3DMakeAffineTransform(CGAffineTransform(a: 1, b: 0, c: 0.45, d: 1, tx: 0, ty: 0))
        layer?.addSublayer(shineLayer)

        titleEffectLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        titleEffectLayer.font = titleFont
        titleEffectLayer.fontSize = titleFont.pointSize
        titleEffectLayer.foregroundColor = NSColor.labelColor.cgColor
        titleEffectLayer.alignmentMode = .left
        titleEffectLayer.truncationMode = .none
        titleEffectLayer.opacity = 0
        layer?.addSublayer(titleEffectLayer)

        layer?.addSublayer(particleContainerLayer)

        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.wantsLayer = true
        imageView.layer?.cornerRadius = 4
        imageView.layer?.masksToBounds = true
        imageView.layer?.shadowColor = NSColor.systemGreen.cgColor
        imageView.layer?.shadowRadius = 7
        imageView.layer?.shadowOffset = .zero
        imageView.layer?.shadowOpacity = 0

        addSubview(imageView)
    }

    private var titleDrawingRect: NSRect {
        let imageSize: CGFloat = 18
        let horizontalPadding: CGFloat = 8
        let imageTitleGap: CGFloat = 5
        let titleX = horizontalPadding + imageSize + imageTitleGap
        let titleWidth = max(bounds.width - titleX - horizontalPadding, 0)
        return NSRect(x: titleX, y: -1, width: titleWidth, height: bounds.height)
    }

    private func prepareTitleEffect() {
        suppressTitleDrawing = true
        titleEffectLayer.string = renderedTitle
        titleEffectLayer.foregroundColor = NSColor.labelColor.cgColor
        titleEffectLayer.frame = titleDrawingRect
        titleEffectLayer.opacity = 1
        needsDisplay = true
    }

    private func emitParticles() {
        let colors = [
            NSColor.systemGreen,
            NSColor.white,
            NSColor.systemYellow,
            NSColor.systemMint
        ]
        let origin = CGPoint(x: 18, y: bounds.midY)

        for index in 0..<12 {
            let particle = CALayer()
            let size = CGFloat(2 + index % 3)
            particle.frame = NSRect(x: origin.x, y: origin.y, width: size, height: size)
            particle.backgroundColor = colors[index % colors.count].cgColor
            particle.cornerRadius = size / 2
            particle.shadowColor = particle.backgroundColor
            particle.shadowRadius = 3
            particle.shadowOpacity = 0.9
            particleContainerLayer.addSublayer(particle)

            let angle = (CGFloat(index) / 12 * .pi * 2) - (.pi / 8)
            let distance = CGFloat(18 + (index % 4) * 8)
            let destination = CGPoint(
                x: origin.x + cos(angle) * distance,
                y: origin.y + sin(angle) * min(distance, 16)
            )

            let movement = CAKeyframeAnimation(keyPath: "position")
            movement.values = [
                NSValue(point: origin),
                NSValue(point: CGPoint(
                    x: (origin.x + destination.x) / 2,
                    y: (origin.y + destination.y) / 2 + 5
                )),
                NSValue(point: destination)
            ]
            movement.keyTimes = [0, 0.45, 1]

            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [0, 1, 0]
            fade.keyTimes = [0, 0.2, 1]

            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 0.4
            scale.toValue = 1.45

            let group = CAAnimationGroup()
            group.animations = [movement, fade, scale]
            group.duration = 0.75 + Double(index % 3) * 0.12
            group.beginTime = CACurrentMediaTime() + Double(index % 4) * 0.035
            group.timingFunction = CAMediaTimingFunction(name: .easeOut)
            group.isRemovedOnCompletion = true
            particle.add(group, forKey: "trackChangeParticle")
        }
    }
}

struct NowPlayingPopoverView: View {
    @ObservedObject var model: SpotifyNowPlayingModel
    @ObservedObject var settings: AppSettings
    let openSettings: () -> Void

    var body: some View {
        ZStack {
            AlbumBackdropView(url: model.displayArtworkURL)

            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Spacer()

                    CompactIconButton(systemName: "gearshape.fill", label: "Settings") {
                        openSettings()
                    }
                }

                Spacer()

                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 8) {
                        PlaybackPill(state: model.track.playbackState)

                        Text(model.track.title.isEmpty ? model.menuBarTitle : model.track.title)
                            .font(.system(size: 28, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .minimumScaleFactor(0.72)
                            .textSelection(.enabled)

                        Text(model.track.artist.isEmpty ? "Unknown artist" : model.track.artist)
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.90))
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                            .textSelection(.enabled)

                        if !model.track.album.isEmpty {
                            Text(model.track.album)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.white.opacity(0.72))
                                .lineLimit(1)
                                .minimumScaleFactor(0.82)
                                .textSelection(.enabled)
                        }
                    }

                    if model.richInfo.hasTrackMetadata {
                        WrapRow(spacing: 6) {
                            if let popularity = model.richInfo.trackPopularity {
                                InfoChip(label: "Popularity \(popularity)", systemName: "chart.bar.fill")
                            }
                            if let releaseYear = model.richInfo.releaseYear {
                                InfoChip(label: releaseYear, systemName: "calendar")
                            }
                            if model.richInfo.isExplicit == true {
                                InfoChip(label: "Explicit", systemName: "e.square.fill")
                            }
                        }
                    }

                    PlaybackProgressView(info: model.richInfo)

                    HStack(spacing: 22) {
                        Spacer()

                        PlaybackControlButton(systemName: "backward.fill", label: "Previous Track", size: 56) {
                            model.runControl(.previous)
                        }
                        .disabled(!model.canControlSpotify)

                        PlaybackControlButton(
                            systemName: model.track.playbackState == .playing ? "pause.fill" : "play.fill",
                            label: model.track.playbackState == .playing ? "Pause" : "Play",
                            size: 68
                        ) {
                            model.runControl(.playPause)
                        }
                        .keyboardShortcut(.space, modifiers: [])
                        .disabled(!model.canControlSpotify)

                        PlaybackControlButton(systemName: "forward.fill", label: "Next Track", size: 56) {
                            model.runControl(.next)
                        }
                        .disabled(!model.canControlSpotify)

                        Spacer()
                    }

                    HStack(spacing: 8) {
                        ArtistOverlayLink(info: model.richInfo) {
                            model.openCurrentArtist()
                        }

                        if model.richInfo.hasPlaybackState {
                            if let shuffleEnabled = model.richInfo.shuffleEnabled {
                                InfoChip(label: shuffleEnabled ? "Shuffle On" : "Shuffle Off", systemName: "shuffle")
                            }
                            if let repeatMode = model.richInfo.repeatMode, repeatMode != .off {
                                InfoChip(label: repeatMode.displayName, systemName: "repeat")
                            }
                        }

                        Spacer(minLength: 0)

                        CompactIconButton(systemName: "arrow.clockwise", label: "Refresh") {
                            model.refresh()
                        }

                        CompactIconButton(systemName: "arrow.up.forward.app", label: "Open Spotify") {
                            model.openCurrentTrack()
                        }
                        .disabled(model.currentTrackURL == nil)
                    }
                }
                .shadow(color: .black.opacity(0.45), radius: 12, x: 0, y: 4)
            }
            .padding(16)
        }
        .frame(width: 430, height: 580)
        .clipShape(RoundedRectangle(cornerRadius: 20))
    }
}

struct AlbumBackdropView: View {
    let url: URL?

    var body: some View {
        ZStack {
            if let url {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .scaledToFill()
                            .saturation(1.08)
                            .scaleEffect(1.02)
                    default:
                        fallback
                    }
                }
            } else {
                fallback
            }

            LinearGradient(
                colors: [
                    .black.opacity(0.10),
                    .black.opacity(0.22),
                    .black.opacity(0.76),
                    .black.opacity(0.90)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            LinearGradient(
                colors: [
                    .black.opacity(0.16),
                    .clear,
                    .black.opacity(0.20)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
        .frame(width: 430, height: 580)
        .clipped()
    }

    private var fallback: some View {
        LinearGradient(
            colors: [
                Color(red: 0.14, green: 0.17, blue: 0.18),
                Color(red: 0.06, green: 0.07, blue: 0.08)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

struct SettingsWindowView: View {
    @ObservedObject var model: SpotifyNowPlayingModel
    @ObservedObject var settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SpotifyConnectionView(model: model, settings: settings)

            Divider()

            MenuBarSettingsView(settings: settings)

            Spacer(minLength: 0)

            Divider()

            HStack {
                Spacer()

                Button {
                    NSApplication.shared.terminate(nil)
                } label: {
                    Label("Quit NowPlayingBar", systemImage: "power")
                }
                .keyboardShortcut("q")
            }
        }
        .padding(18)
        .frame(width: 430, height: 350, alignment: .topLeading)
        .background(.regularMaterial)
    }
}

struct PlaybackProgressView: View {
    let info: SpotifyRichInfo

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ProgressView(value: info.progressFraction)
                .controlSize(.small)
                .tint(.white.opacity(0.82))

            HStack {
                Text(info.progressText)
                Spacer()
                Text(info.durationText)
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.white.opacity(0.70))
        }
        .opacity(info.hasProgress ? 1 : 0.55)
    }
}

struct ArtistOverlayLink: View {
    let info: SpotifyRichInfo
    let openArtist: () -> Void
    @State private var isHovered = false

    var body: some View {
        if info.hasArtistMetadata {
            Button(action: openArtist) {
                HStack(spacing: 6) {
                    Image(systemName: "person.crop.circle")
                        .font(.caption.weight(.semibold))

                    Text(info.artistName ?? "Artist")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)

                    Image(systemName: "arrow.up.forward")
                        .font(.caption2.weight(.bold))
                }
                .foregroundStyle(.white.opacity(0.90))
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(.ultraThinMaterial, in: Capsule())
                .background(.white.opacity(isHovered ? 0.20 : 0.10), in: Capsule())
                .overlay {
                    Capsule()
                        .stroke(.white.opacity(isHovered ? 0.24 : 0.12), lineWidth: 1)
                }
            }
            .buttonStyle(.plain)
            .disabled(info.artistSpotifyURL == nil)
            .onHover { isHovered = $0 }
            .animation(.easeOut(duration: 0.14), value: isHovered)
            .help("Open artist in Spotify")
        }
    }
}

struct SpotifyConnectionView: View {
    @ObservedObject var model: SpotifyNowPlayingModel
    @ObservedObject var settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Spotify API", systemImage: "sparkles")
                .font(.headline)

            TextField("Spotify Client ID", text: $settings.spotifyClientID)
                .textFieldStyle(.roundedBorder)

            HStack {
                Label(model.authorizationStatusText, systemImage: model.isSpotifyAuthorized ? "checkmark.seal.fill" : "key.fill")
                    .font(.caption)
                    .foregroundStyle(model.isSpotifyAuthorized ? .green : .secondary)

                Spacer()

                Button {
                    model.connectSpotify()
                } label: {
                    Label(model.isSpotifyAuthorized ? "Reconnect" : "Connect", systemImage: "link")
                }
                .disabled(settings.spotifyClientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                if model.isSpotifyAuthorized {
                    Button {
                        model.disconnectSpotify()
                    } label: {
                        Label("Disconnect", systemImage: "xmark.circle")
                    }
                }
            }

            Text("Redirect URI: \(SpotifyAuthorization.redirectURI)")
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }
}

struct MenuBarSettingsView: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Menu Bar", systemImage: "menubar.rectangle")
                .font(.headline)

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
    }
}

struct InfoChip: View {
    let label: String
    let systemName: String

    var body: some View {
        Label(label, systemImage: systemName)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.white.opacity(0.84))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.white.opacity(0.15), in: Capsule())
    }
}

struct WrapRow<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: Content

    init(spacing: CGFloat, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        HStack(spacing: spacing) {
            content
        }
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
        .background(tint.opacity(0.18), in: Capsule())
    }

    private var tint: Color {
        switch state {
        case .playing:
            return .green
        case .paused:
            return .orange
        case .stopped, .notRunning, .unknown:
            return .white.opacity(0.70)
        }
    }
}

struct PlaybackControlButton: View {
    let systemName: String
    let label: String
    let size: CGFloat
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: size >= 64 ? 26 : 22, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .background(.ultraThinMaterial, in: Circle())
        .background(.white.opacity(isHovered ? 0.22 : 0.10), in: Circle())
        .overlay {
            Circle()
                .stroke(.white.opacity(isHovered ? 0.24 : 0.12), lineWidth: 1)
        }
        .scaleEffect(isHovered ? 1.05 : 1)
        .shadow(color: .black.opacity(isHovered ? 0.32 : 0.22), radius: isHovered ? 14 : 10, x: 0, y: 5)
        .animation(.easeOut(duration: 0.14), value: isHovered)
        .onHover { isHovered = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

struct CompactIconButton: View {
    let systemName: String
    let label: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white.opacity(0.92))
                .frame(width: 34, height: 34)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .background(.ultraThinMaterial, in: Circle())
        .background(.white.opacity(isHovered ? 0.20 : 0.08), in: Circle())
        .overlay {
            Circle()
                .stroke(.white.opacity(isHovered ? 0.24 : 0.12), lineWidth: 1)
        }
        .scaleEffect(isHovered ? 1.06 : 1)
        .animation(.easeOut(duration: 0.14), value: isHovered)
        .onHover { isHovered = $0 }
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
    @Published private(set) var richInfo = SpotifyRichInfo.empty
    @Published private(set) var authorizationStatusText = "Not connected"

    var onChange: (() -> Void)?

    private let settings: AppSettings
    private var tokenBundle: SpotifyTokenBundle?
    private var pendingAuthorization: SpotifyAuthorization.PendingRequest?
    private var pollingTask: Task<Void, Never>?
    private var artworkTask: Task<Void, Never>?

    init(settings: AppSettings) {
        self.settings = settings
        tokenBundle = SpotifyTokenStore.load()
        updateAuthorizationStatus()
    }

    var canControlSpotify: Bool {
        track.playbackState != .notRunning && track.playbackState != .unknown
    }

    var isSpotifyAuthorized: Bool {
        tokenBundle != nil
    }

    var displayArtworkURL: URL? {
        richInfo.albumArtworkURL ?? track.artworkURL
    }

    var currentTrackURL: URL? {
        richInfo.trackSpotifyURL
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

    func connectSpotify() {
        let clientID = settings.spotifyClientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clientID.isEmpty else {
            authorizationStatusText = "Add a Spotify Client ID first"
            return
        }

        do {
            let request = try SpotifyAuthorization.makeAuthorizationRequest(clientID: clientID)
            pendingAuthorization = request
            SpotifyAuthorization.savePendingRequest(request)
            authorizationStatusText = "Waiting for Spotify sign in..."
            NSWorkspace.shared.open(request.authorizationURL)
        } catch {
            authorizationStatusText = "Could not start Spotify sign in"
            NSLog("Spotify auth start error: \(error.localizedDescription)")
        }
    }

    func disconnectSpotify() {
        SpotifyTokenStore.delete()
        tokenBundle = nil
        richInfo = .empty
        pendingAuthorization = nil
        updateAuthorizationStatus()
        onChange?()
    }

    func handleAuthorizationCallback(_ url: URL) {
        guard SpotifyAuthorization.canHandleCallback(url) else { return }

        let pendingAuthorization = pendingAuthorization ?? SpotifyAuthorization.loadPendingRequest()

        guard let pendingAuthorization else {
            authorizationStatusText = "No pending Spotify sign in"
            return
        }

        let result = SpotifyAuthorization.parseCallback(url)
        guard result.state == pendingAuthorization.state else {
            authorizationStatusText = "Spotify sign in state mismatch"
            return
        }

        if let error = result.error {
            authorizationStatusText = "Spotify sign in failed: \(error)"
            return
        }

        guard let code = result.code else {
            authorizationStatusText = "Spotify sign in did not return a code"
            return
        }

        authorizationStatusText = "Connecting Spotify..."

        Task {
            do {
                let token = try await SpotifyWebAPIClient.exchangeAuthorizationCode(
                    code: code,
                    codeVerifier: pendingAuthorization.codeVerifier,
                    clientID: pendingAuthorization.clientID
                )
                tokenBundle = token
                SpotifyTokenStore.save(token)
                self.pendingAuthorization = nil
                SpotifyAuthorization.clearPendingRequest()
                updateAuthorizationStatus()
                await refreshAsync()
            } catch {
                authorizationStatusText = SpotifyWebAPIClient.userFacingMessage(for: error)
                NSLog("Spotify token exchange error: \(error.localizedDescription)")
            }
        }
    }

    func runControl(_ control: SpotifyControl) {
        Task {
            await AppleScriptSpotifyClient.runControl(control)
            await refreshAsync()
        }
    }

    func openCurrentTrack() {
        if let currentTrackURL {
            NSWorkspace.shared.open(currentTrackURL)
        } else {
            SpotifyAppLauncher.open()
        }
    }

    func openCurrentArtist() {
        guard let url = richInfo.artistSpotifyURL else { return }
        NSWorkspace.shared.open(url)
    }

    private func refreshAsync() async {
        let previousArtworkURL = track.artworkURL
        let newTrack = await AppleScriptSpotifyClient.fetchCurrentTrack()
        track = newTrack

        await refreshRichInfo()

        if newTrack.artworkURL != previousArtworkURL {
            loadMenuBarArtwork(from: newTrack.artworkURL)
        }

        onChange?()
    }

    private func refreshRichInfo() async {
        guard let accessToken = await validAccessToken() else {
            richInfo = .empty
            return
        }

        do {
            guard let playback = try await SpotifyWebAPIClient.fetchPlayback(accessToken: accessToken) else {
                richInfo = .empty
                return
            }

            var info = SpotifyRichInfo(playback: playback)

            if let artistID = playback.item?.artists.first?.id {
                do {
                    if let artist = try await SpotifyWebAPIClient.fetchArtist(id: artistID, accessToken: accessToken) {
                        info.apply(artist: artist)
                    }
                } catch {
                    NSLog("Spotify artist refresh warning: \(error.localizedDescription)")
                }
            }

            richInfo = info
            updateAuthorizationStatus()
        } catch {
            authorizationStatusText = "Spotify API refresh failed"
            NSLog("Spotify API refresh error: \(error.localizedDescription)")
        }
    }

    private func validAccessToken() async -> String? {
        guard var tokenBundle else {
            updateAuthorizationStatus()
            return nil
        }

        if !tokenBundle.needsRefresh {
            updateAuthorizationStatus()
            return tokenBundle.accessToken
        }

        do {
            tokenBundle = try await SpotifyWebAPIClient.refreshToken(
                refreshToken: tokenBundle.refreshToken,
                clientID: settings.spotifyClientID.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            self.tokenBundle = tokenBundle
            SpotifyTokenStore.save(tokenBundle)
            updateAuthorizationStatus()
            return tokenBundle.accessToken
        } catch {
            authorizationStatusText = "Spotify token refresh failed"
            NSLog("Spotify token refresh error: \(error.localizedDescription)")
            return nil
        }
    }

    private func updateAuthorizationStatus() {
        authorizationStatusText = tokenBundle == nil ? "Not connected" : "Connected"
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

    var changeEffectIdentifier: String? {
        guard !title.isEmpty || !artist.isEmpty else { return nil }
        return "\(artist)\u{1F}\(title)"
    }

    static let empty = SpotifyTrack(
        title: "",
        artist: "",
        album: "",
        playbackState: .notRunning,
        artworkURL: nil
    )
}

struct SpotifyRichInfo: Equatable {
    var progressMilliseconds: Int?
    var durationMilliseconds: Int?
    var shuffleEnabled: Bool?
    var repeatMode: SpotifyRepeatMode?
    var trackPopularity: Int?
    var isExplicit: Bool?
    var releaseDate: String?
    var albumArtworkURL: URL?
    var trackSpotifyURL: URL?
    var artistName: String?
    var artistGenres: [String]?
    var artistFollowers: Int?
    var artistPopularity: Int?
    var artistImageURL: URL?
    var artistSpotifyURL: URL?

    static let empty = SpotifyRichInfo()

    init() {}

    init(playback: SpotifyPlaybackResponse) {
        progressMilliseconds = playback.progressMS
        durationMilliseconds = playback.item?.durationMS
        shuffleEnabled = playback.shuffleState
        repeatMode = SpotifyRepeatMode(rawValue: playback.repeatState ?? "off") ?? .off
        trackPopularity = playback.item?.popularity
        isExplicit = playback.item?.explicit
        releaseDate = playback.item?.album.releaseDate
        albumArtworkURL = playback.item?.album.images.largestURL
        trackSpotifyURL = playback.item?.externalURLs.spotifyURL
        artistName = playback.item?.artists.first?.name
        artistSpotifyURL = playback.item?.artists.first?.externalURLs?.spotifyURL
    }

    mutating func apply(artist: SpotifyArtistResponse) {
        artistName = artist.name
        artistGenres = artist.genres
        artistFollowers = artist.followers?.total
        artistPopularity = artist.popularity
        artistImageURL = artist.images.largestURL
        artistSpotifyURL = artist.externalURLs.spotifyURL
    }

    var hasProgress: Bool {
        progressMilliseconds != nil && durationMilliseconds != nil
    }

    var hasPlaybackState: Bool {
        shuffleEnabled != nil || repeatMode != nil
    }

    var hasTrackMetadata: Bool {
        trackPopularity != nil || releaseYear != nil || isExplicit == true
    }

    var hasArtistMetadata: Bool {
        artistName != nil || artistImageURL != nil || artistFollowers != nil || artistGenres?.isEmpty == false
    }

    var releaseYear: String? {
        releaseDate?.components(separatedBy: "-").first
    }

    var progressFraction: Double {
        guard let progressMilliseconds,
              let durationMilliseconds,
              durationMilliseconds > 0
        else { return 0 }

        return min(max(Double(progressMilliseconds) / Double(durationMilliseconds), 0), 1)
    }

    var progressText: String {
        guard let progressMilliseconds else { return "--:--" }
        return Self.timeText(milliseconds: progressMilliseconds)
    }

    var durationText: String {
        guard let durationMilliseconds else { return "--:--" }
        return Self.timeText(milliseconds: durationMilliseconds)
    }

    var artistFollowersText: String? {
        guard let artistFollowers else { return nil }
        return NumberFormatter.localizedString(from: NSNumber(value: artistFollowers), number: .decimal)
    }

    private static func timeText(milliseconds: Int) -> String {
        let totalSeconds = max(milliseconds / 1000, 0)
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return "\(minutes):\(String(format: "%02d", seconds))"
    }
}

enum SpotifyRepeatMode: String, Equatable {
    case off
    case track
    case context

    var displayName: String {
        switch self {
        case .off:
            return "Repeat Off"
        case .track:
            return "Repeat Track"
        case .context:
            return "Repeat Context"
        }
    }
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

@MainActor
enum SpotifyAppLauncher {
    private static let bundleIdentifier = "com.spotify.client"

    static func open() {
        let workspace = NSWorkspace.shared

        if let applicationURL = workspace.urlForApplication(withBundleIdentifier: bundleIdentifier) {
            workspace.openApplication(
                at: applicationURL,
                configuration: NSWorkspace.OpenConfiguration()
            ) { _, error in
                if let error {
                    NSLog("Spotify launch error: \(error.localizedDescription)")
                }
            }
            return
        }

        if let spotifyURL = URL(string: "spotify:") {
            workspace.open(spotifyURL)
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

enum SpotifyAuthorization {
    static let redirectURI = "nowplayingbar://spotify-callback"
    private static let pendingRequestKey = "spotifyPendingAuthorization"
    private static let authorizeURL = URL(string: "https://accounts.spotify.com/authorize")!
    private static let scopes = [
        "user-read-playback-state",
        "user-read-currently-playing"
    ].joined(separator: " ")

    struct PendingRequest {
        let authorizationURL: URL
        let codeVerifier: String
        let state: String
        let clientID: String
    }

    struct CallbackResult {
        let code: String?
        let state: String?
        let error: String?
    }

    static func makeAuthorizationRequest(clientID: String) throws -> PendingRequest {
        let codeVerifier = randomBase64URL(byteCount: 64)
        let codeChallenge = codeChallenge(for: codeVerifier)
        let state = randomBase64URL(byteCount: 24)

        var components = URLComponents(url: authorizeURL, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "scope", value: scopes),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: codeChallenge)
        ]

        guard let url = components.url else {
            throw URLError(.badURL)
        }

        return PendingRequest(authorizationURL: url, codeVerifier: codeVerifier, state: state, clientID: clientID)
    }

    static func canHandleCallback(_ url: URL) -> Bool {
        url.scheme == "nowplayingbar" && url.host == "spotify-callback"
    }

    static func parseCallback(_ url: URL) -> CallbackResult {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return CallbackResult(
            code: items.first { $0.name == "code" }?.value,
            state: items.first { $0.name == "state" }?.value,
            error: items.first { $0.name == "error" }?.value
        )
    }

    static func savePendingRequest(_ request: PendingRequest) {
        let stored = StoredPendingRequest(
            authorizationURL: request.authorizationURL,
            codeVerifier: request.codeVerifier,
            state: request.state,
            clientID: request.clientID,
            createdAt: Date()
        )
        guard let data = try? JSONEncoder().encode(stored) else { return }
        UserDefaults.standard.set(data, forKey: pendingRequestKey)
    }

    static func loadPendingRequest() -> PendingRequest? {
        guard let data = UserDefaults.standard.data(forKey: pendingRequestKey),
              let stored = try? JSONDecoder().decode(StoredPendingRequest.self, from: data),
              stored.createdAt.timeIntervalSinceNow > -600
        else { return nil }

        return PendingRequest(
            authorizationURL: stored.authorizationURL,
            codeVerifier: stored.codeVerifier,
            state: stored.state,
            clientID: stored.clientID
        )
    }

    static func clearPendingRequest() {
        UserDefaults.standard.removeObject(forKey: pendingRequestKey)
    }

    private static func codeChallenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return Data(digest).base64URLEncodedString()
    }

    private static func randomBase64URL(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64URLEncodedString()
    }

    private struct StoredPendingRequest: Codable {
        let authorizationURL: URL
        let codeVerifier: String
        let state: String
        let clientID: String
        let createdAt: Date
    }
}

struct SpotifyTokenBundle: Codable, Equatable {
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date

    var needsRefresh: Bool {
        expiresAt.timeIntervalSinceNow < 90
    }
}

enum SpotifyTokenStore {
    private static let service = "dev.local.NowPlayingBar.spotify"
    private static let account = "oauth-token"

    static func load() -> SpotifyTokenBundle? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data
        else { return nil }

        return try? JSONDecoder().decode(SpotifyTokenBundle.self, from: data)
    }

    static func save(_ tokenBundle: SpotifyTokenBundle) {
        delete()

        guard let data = try? JSONEncoder().encode(tokenBundle) else { return }
        var query = baseQuery
        query[kSecValueData as String] = data
        SecItemAdd(query as CFDictionary, nil)
    }

    static func delete() {
        SecItemDelete(baseQuery as CFDictionary)
    }

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }
}

enum SpotifyWebAPIClient {
    private static let tokenURL = URL(string: "https://accounts.spotify.com/api/token")!
    private static let apiBaseURL = URL(string: "https://api.spotify.com/v1")!

    struct HTTPError: LocalizedError {
        let statusCode: Int
        let message: String

        var errorDescription: String? {
            "HTTP \(statusCode): \(message)"
        }
    }

    static func userFacingMessage(for error: Error) -> String {
        if let httpError = error as? HTTPError {
            return "Spotify auth failed: \(httpError.message)"
        }

        return "Spotify auth failed: \(error.localizedDescription)"
    }

    static func exchangeAuthorizationCode(code: String, codeVerifier: String, clientID: String) async throws -> SpotifyTokenBundle {
        let body = formBody([
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": SpotifyAuthorization.redirectURI,
            "client_id": clientID,
            "code_verifier": codeVerifier
        ])
        let response = try await performTokenRequest(body: body)

        guard let refreshToken = response.refreshToken else {
            throw URLError(.cannotParseResponse)
        }

        return SpotifyTokenBundle(
            accessToken: response.accessToken,
            refreshToken: refreshToken,
            expiresAt: Date().addingTimeInterval(TimeInterval(response.expiresIn))
        )
    }

    static func refreshToken(refreshToken: String, clientID: String) async throws -> SpotifyTokenBundle {
        let body = formBody([
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "client_id": clientID
        ])
        let response = try await performTokenRequest(body: body)

        return SpotifyTokenBundle(
            accessToken: response.accessToken,
            refreshToken: response.refreshToken ?? refreshToken,
            expiresAt: Date().addingTimeInterval(TimeInterval(response.expiresIn))
        )
    }

    static func fetchPlayback(accessToken: String) async throws -> SpotifyPlaybackResponse? {
        let url = apiBaseURL.appendingPathComponent("me/player")
        let request = authorizedRequest(url: url, accessToken: accessToken)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }

        if httpResponse.statusCode == 204 {
            return nil
        }

        guard (200..<300).contains(httpResponse.statusCode) else {
            throw HTTPError(statusCode: httpResponse.statusCode, message: responseMessage(from: data))
        }

        return try JSONDecoder.spotify.decode(SpotifyPlaybackResponse.self, from: data)
    }

    static func fetchArtist(id: String, accessToken: String) async throws -> SpotifyArtistResponse? {
        let url = apiBaseURL.appendingPathComponent("artists").appendingPathComponent(id)
        let request = authorizedRequest(url: url, accessToken: accessToken)

        let (data, response) = try await URLSession.shared.data(for: request)
        if (response as? HTTPURLResponse)?.statusCode == 304 {
            return nil
        }

        guard let httpResponse = response as? HTTPURLResponse,
              (200..<300).contains(httpResponse.statusCode)
        else {
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw HTTPError(statusCode: statusCode, message: responseMessage(from: data))
        }

        return try JSONDecoder.spotify.decode(SpotifyArtistResponse.self, from: data)
    }

    private static func authorizedRequest(url: URL, accessToken: String) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue("no-cache", forHTTPHeaderField: "Pragma")
        return request
    }

    private static func performTokenRequest(body: Data) async throws -> SpotifyTokenResponse {
        var request = URLRequest(url: tokenURL, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
              (200..<300).contains(httpResponse.statusCode)
        else {
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw HTTPError(statusCode: statusCode, message: responseMessage(from: data))
        }

        return try JSONDecoder.spotify.decode(SpotifyTokenResponse.self, from: data)
    }

    private static func formBody(_ values: [String: String]) -> Data {
        var components = URLComponents()
        components.queryItems = values.map { URLQueryItem(name: $0.key, value: $0.value) }
        return Data((components.percentEncodedQuery ?? "").utf8)
    }

    private static func responseMessage(from data: Data) -> String {
        if let error = try? JSONDecoder.spotify.decode(SpotifyErrorResponse.self, from: data) {
            if let description = error.errorDescription, !description.isEmpty {
                return "\(error.error): \(description)"
            }

            return error.error
        }

        return String(data: data, encoding: .utf8) ?? "Unexpected Spotify response"
    }
}

struct SpotifyTokenResponse: Codable {
    let accessToken: String
    let refreshToken: String?
    let expiresIn: Int

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
    }
}

struct SpotifyErrorResponse: Codable {
    let error: String
    let errorDescription: String?

    enum CodingKeys: String, CodingKey {
        case error
        case errorDescription = "error_description"
    }
}

struct SpotifyPlaybackResponse: Codable {
    let progressMS: Int?
    let isPlaying: Bool
    let shuffleState: Bool?
    let repeatState: String?
    let item: SpotifyTrackItem?

    enum CodingKeys: String, CodingKey {
        case progressMS = "progress_ms"
        case isPlaying = "is_playing"
        case shuffleState = "shuffle_state"
        case repeatState = "repeat_state"
        case item
    }
}

struct SpotifyTrackItem: Codable {
    let id: String
    let name: String
    let durationMS: Int
    let popularity: Int?
    let explicit: Bool
    let album: SpotifyAlbumItem
    let artists: [SpotifyArtistSummary]
    let externalURLs: SpotifyExternalURLs

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case durationMS = "duration_ms"
        case popularity
        case explicit
        case album
        case artists
        case externalURLs = "external_urls"
    }
}

struct SpotifyAlbumItem: Codable {
    let name: String
    let releaseDate: String?
    let images: [SpotifyImage]

    enum CodingKeys: String, CodingKey {
        case name
        case releaseDate = "release_date"
        case images
    }
}

struct SpotifyArtistSummary: Codable {
    let id: String
    let name: String
    let externalURLs: SpotifyExternalURLs?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case externalURLs = "external_urls"
    }
}

struct SpotifyArtistResponse: Codable {
    let name: String
    let genres: [String]
    let followers: SpotifyFollowers?
    let popularity: Int?
    let images: [SpotifyImage]
    let externalURLs: SpotifyExternalURLs

    enum CodingKeys: String, CodingKey {
        case name
        case genres
        case followers
        case popularity
        case images
        case externalURLs = "external_urls"
    }
}

struct SpotifyFollowers: Codable {
    let total: Int
}

struct SpotifyImage: Codable {
    let url: URL
    let width: Int?
    let height: Int?
}

struct SpotifyExternalURLs: Codable {
    let spotify: URL?

    var spotifyURL: URL? { spotify }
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

extension Array where Element == SpotifyImage {
    var largestURL: URL? {
        sorted { ($0.width ?? 0) > ($1.width ?? 0) }.first?.url
    }
}

extension Data {
    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

extension JSONDecoder {
    static var spotify: JSONDecoder {
        JSONDecoder()
    }
}
