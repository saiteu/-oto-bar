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
        popover.contentSize = NSSize(width: PopoverLayout.artworkSize, height: PopoverLayout.artworkSize)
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

enum PopoverLayout {
    static let artworkSize: CGFloat = 430
}

struct NowPlayingPopoverView: View {
    @ObservedObject var model: SpotifyNowPlayingModel
    @ObservedObject var settings: AppSettings
    let openSettings: () -> Void

    var body: some View {
        ZStack(alignment: .bottom) {
            AlbumBackdropView(url: model.displayArtworkURL)

            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Spacer()

                    CompactIconButton(systemName: "gearshape.fill", label: "Settings") {
                        openSettings()
                    }
                }

                Spacer()

                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 6) {
                        PlaybackPill(state: model.track.playbackState)

                        Text(model.track.title.isEmpty ? model.menuBarTitle : model.track.title)
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .minimumScaleFactor(0.72)
                            .textSelection(.enabled)

                        Text(model.track.artist.isEmpty ? "Unknown artist" : model.track.artist)
                            .font(.subheadline.weight(.semibold))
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

                    HStack(spacing: 16) {
                        Spacer()

                        PlaybackControlButton(systemName: "backward.fill", label: "Previous Track", size: 46) {
                            model.runControl(.previous)
                        }
                        .disabled(!model.canControlSpotify)

                        PlaybackControlButton(
                            systemName: model.track.playbackState == .playing ? "pause.fill" : "play.fill",
                            label: model.track.playbackState == .playing ? "Pause" : "Play",
                            size: 58
                        ) {
                            model.runControl(.playPause)
                        }
                        .keyboardShortcut(.space, modifiers: [])
                        .disabled(!model.canControlSpotify)

                        PlaybackControlButton(systemName: "forward.fill", label: "Next Track", size: 46) {
                            model.runControl(.next)
                        }
                        .disabled(!model.canControlSpotify)

                        Spacer()
                    }

                    HStack(spacing: 8) {
                        if model.richInfo.hasPlaybackState {
                            if let shuffleEnabled = model.richInfo.shuffleEnabled {
                                InfoChip(label: shuffleEnabled ? "Shuffle On" : "Shuffle Off", systemName: "shuffle")
                            }
                            if let repeatMode = model.richInfo.repeatMode, repeatMode != .off {
                                InfoChip(label: repeatMode.displayName, systemName: "repeat")
                            }
                        }

                        Spacer(minLength: 0)

                        LibraryStateButton(
                            isActive: model.richInfo.isTrackSaved,
                            activeLabel: "Saved",
                            inactiveLabel: "Save",
                            systemName: "heart.fill"
                        ) {
                            model.toggleTrackSaved()
                        }
                        .disabled(model.richInfo.trackID == nil)

                        LibraryStateButton(
                            isActive: model.richInfo.isArtistFollowed,
                            activeLabel: "Following",
                            inactiveLabel: "Follow",
                            systemName: "person.crop.circle.badge.checkmark"
                        ) {
                            model.toggleArtistFollowed()
                        }
                        .disabled(model.richInfo.artistID == nil)

                        SpotifyOpenButton {
                            model.openSpotifyApp()
                        }
                    }

                    if model.shouldShowAuthorizationNotice {
                        Label(model.authorizationStatusText, systemImage: model.spotifyAuthorizationIconName)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(model.spotifyAuthorizationTint)
                            .lineLimit(2)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(.black.opacity(0.24), in: Capsule())
                            .background(.ultraThinMaterial, in: Capsule())
                    }

                }
                .padding(.horizontal, 8)
                .padding(.bottom, 4)
                .shadow(color: .black.opacity(0.45), radius: 12, x: 0, y: 4)
            }
            .padding(14)
        }
        .frame(width: PopoverLayout.artworkSize, height: PopoverLayout.artworkSize)
        .clipShape(RoundedRectangle(cornerRadius: 20))
    }
}

struct AlbumBackdropView: View {
    let url: URL?
    private let popoverSize = CGSize(width: PopoverLayout.artworkSize, height: PopoverLayout.artworkSize)

    var body: some View {
        ZStack(alignment: .top) {
            if let url {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        fittedArtwork(image)
                    default:
                        fallback
                    }
                }
            } else {
                fallback
            }

            LinearGradient(
                colors: [
                    .black.opacity(0.06),
                    .clear,
                    .black.opacity(0.46),
                    .black.opacity(0.78)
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
        .frame(width: popoverSize.width, height: popoverSize.height)
        .clipped()
    }

    private func fittedArtwork(_ image: Image) -> some View {
        ZStack {
            image
                .resizable()
                .scaledToFill()
                .frame(width: popoverSize.width, height: popoverSize.height)
                .blur(radius: 18)
                .saturation(1.18)
                .scaleEffect(1.10)
                .opacity(0.72)

            image
                .resizable()
                .scaledToFill()
                .frame(width: popoverSize.width, height: popoverSize.height)
                .saturation(1.08)
        }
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

struct ArtistDiscoveryPanel: View {
    @ObservedObject var model: SpotifyNowPlayingModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.richInfo.hasGenreTags {
                VStack(alignment: .leading, spacing: 7) {
                    Text("Genre Tags")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white.opacity(0.58))
                        .textCase(.uppercase)

                    WrapRow(spacing: 6) {
                        ForEach(model.richInfo.genreTags.prefix(4), id: \.self) { genre in
                            InfoChip(label: genre.capitalized, systemName: "tag.fill")
                        }
                    }
                }
            }

            if model.richInfo.hasRelatedArtists {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Artist Orbit")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white.opacity(0.58))
                        .textCase(.uppercase)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(model.richInfo.relatedArtists.prefix(6)) { artist in
                                ArtistOrbitButton(artist: artist) {
                                    model.openRelatedArtist(artist)
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .background(.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .stroke(.white.opacity(0.10), lineWidth: 1)
        }
        .opacity(model.richInfo.hasDiscoveryContent ? 1 : 0)
        .frame(height: model.richInfo.hasDiscoveryContent ? nil : 0)
    }
}

struct ArtistOrbitButton: View {
    let artist: SpotifyRelatedArtist
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                ArtworkCircleView(url: artist.imageURL, size: 46)
                    .overlay(alignment: .bottomTrailing) {
                        Circle()
                            .fill(.green)
                            .frame(width: 9, height: 9)
                            .overlay(Circle().stroke(.black.opacity(0.45), lineWidth: 1))
                    }

                Text(artist.name)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.88))
                    .lineLimit(1)
                    .frame(width: 58)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
            .background(.white.opacity(isHovered ? 0.16 : 0.05), in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .disabled(artist.spotifyURL == nil)
        .scaleEffect(isHovered ? 1.04 : 1)
        .animation(.easeOut(duration: 0.14), value: isHovered)
        .onHover { isHovered = $0 }
        .help("Open \(artist.name) in Spotify")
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
                Label(model.authorizationStatusText, systemImage: model.spotifyAuthorizationIconName)
                    .font(.caption)
                    .foregroundStyle(model.spotifyAuthorizationTint)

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

                Button {
                    model.refresh()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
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

struct SpotifyOpenButton: View {
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(Color(red: 0.12, green: 0.84, blue: 0.38))

                SpotifyGlyph()
                    .stroke(.black.opacity(0.84), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                    .frame(width: 18, height: 14)
            }
            .frame(width: 34, height: 34)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .overlay {
            Circle()
                .stroke(.white.opacity(isHovered ? 0.30 : 0.14), lineWidth: 1)
        }
        .shadow(color: Color(red: 0.12, green: 0.84, blue: 0.38).opacity(isHovered ? 0.42 : 0.16), radius: isHovered ? 10 : 5)
        .scaleEffect(isHovered ? 1.07 : 1)
        .animation(.easeOut(duration: 0.14), value: isHovered)
        .onHover { isHovered = $0 }
        .help("Open Spotify")
        .accessibilityLabel("Open Spotify")
    }
}

struct SpotifyGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let left = rect.minX + 1
        let right = rect.maxX - 1
        let midX = rect.midX

        path.move(to: CGPoint(x: left, y: rect.minY + 3))
        path.addQuadCurve(
            to: CGPoint(x: right, y: rect.minY + 5),
            control: CGPoint(x: midX, y: rect.minY - 1)
        )

        path.move(to: CGPoint(x: left + 2, y: rect.midY))
        path.addQuadCurve(
            to: CGPoint(x: right - 2, y: rect.midY + 1.5),
            control: CGPoint(x: midX, y: rect.midY - 2)
        )

        path.move(to: CGPoint(x: left + 4, y: rect.maxY - 3))
        path.addQuadCurve(
            to: CGPoint(x: right - 4, y: rect.maxY - 2),
            control: CGPoint(x: midX, y: rect.maxY - 5)
        )

        return path
    }
}

struct LibraryStateButton: View {
    let isActive: Bool?
    let activeLabel: String
    let inactiveLabel: String
    let systemName: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Label(label, systemImage: systemName)
                .font(.caption2.weight(.bold))
                .foregroundStyle(foreground)
                .lineLimit(1)
                .padding(.horizontal, 9)
                .padding(.vertical, 8)
                .background(background, in: Capsule())
                .overlay {
                    Capsule()
                        .stroke(.white.opacity(isHovered ? 0.26 : 0.12), lineWidth: 1)
                }
        }
        .buttonStyle(.plain)
        .scaleEffect(isHovered ? 1.04 : 1)
        .animation(.easeOut(duration: 0.14), value: isHovered)
        .onHover { isHovered = $0 }
        .help(label)
        .accessibilityLabel(label)
    }

    private var label: String {
        guard let isActive else { return inactiveLabel }
        return isActive ? activeLabel : inactiveLabel
    }

    private var foreground: Color {
        isActive == true ? .black.opacity(0.82) : .white.opacity(0.86)
    }

    private var background: Color {
        if isActive == true {
            return Color(red: 0.92, green: 0.94, blue: 0.96).opacity(isHovered ? 0.96 : 0.82)
        }

        return .white.opacity(isHovered ? 0.18 : 0.09)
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
    private var persistentAuthorizationNotice: String?
    private var pendingAuthorization: SpotifyAuthorization.PendingRequest?
    private var pollingTask: Task<Void, Never>?
    private var artworkTask: Task<Void, Never>?

    init(settings: AppSettings) {
        self.settings = settings
        tokenBundle = SpotifyTokenStore.load(fallbackClientID: settings.spotifyClientID.trimmingCharacters(in: .whitespacesAndNewlines))
        updateAuthorizationStatus()
    }

    var canControlSpotify: Bool {
        track.playbackState != .notRunning && track.playbackState != .unknown
    }

    var isSpotifyAuthorized: Bool {
        tokenBundle != nil
    }

    var spotifyAuthorizationIconName: String {
        if authorizationStatusText.hasPrefix("Connected") {
            return "checkmark.seal.fill"
        }

        if authorizationStatusText.hasPrefix("Reconnect") || authorizationStatusText.contains("failed") {
            return "exclamationmark.triangle.fill"
        }

        return "key.fill"
    }

    var spotifyAuthorizationTint: Color {
        if authorizationStatusText.hasPrefix("Connected") {
            return .green
        }

        if authorizationStatusText.hasPrefix("Reconnect") || authorizationStatusText.contains("failed") {
            return .orange
        }

        return .secondary
    }

    var displayArtworkURL: URL? {
        richInfo.albumArtworkURL ?? track.artworkURL
    }

    var currentTrackURL: URL? {
        richInfo.trackSpotifyURL
    }

    var canUseLibraryControls: Bool {
        tokenBundle?.hasRequiredScopes == true
    }

    var shouldShowAuthorizationNotice: Bool {
        authorizationStatusText != "Connected" && authorizationStatusText != "Not connected"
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
            persistentAuthorizationNotice = nil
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
        persistentAuthorizationNotice = nil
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
                persistentAuthorizationNotice = nil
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

    func openSpotifyApp() {
        SpotifyAppLauncher.open()
    }

    func openCurrentArtist() {
        guard let url = richInfo.artistSpotifyURL else { return }
        NSWorkspace.shared.open(url)
    }

    func openRelatedArtist(_ artist: SpotifyRelatedArtist) {
        guard let url = artist.spotifyURL else { return }
        NSWorkspace.shared.open(url)
    }

    func toggleTrackSaved() {
        guard let trackID = richInfo.trackID else { return }

        Task {
            guard let accessToken = await validAccessToken(requireFullScopes: true) else { return }

            do {
                let shouldSave = richInfo.isTrackSaved != true
                try await SpotifyWebAPIClient.setTrackSaved(trackID: trackID, saved: shouldSave, accessToken: accessToken)
                var updatedInfo = richInfo
                updatedInfo.isTrackSaved = shouldSave
                richInfo = updatedInfo
            } catch {
                authorizationStatusText = SpotifyWebAPIClient.userFacingMessage(for: error)
                NSLog("Spotify save track error: \(error.localizedDescription)")
            }
        }
    }

    func toggleArtistFollowed() {
        guard let artistID = richInfo.artistID else { return }

        Task {
            guard let accessToken = await validAccessToken(requireFullScopes: true) else { return }

            do {
                let isCurrentlyFollowed = try await SpotifyWebAPIClient.checkArtistFollowed(artistID: artistID, accessToken: accessToken)
                let shouldFollow = !isCurrentlyFollowed
                try await SpotifyWebAPIClient.setArtistFollowed(artistID: artistID, followed: shouldFollow, accessToken: accessToken)
                var updatedInfo = richInfo
                updatedInfo.isArtistFollowed = shouldFollow
                richInfo = updatedInfo
            } catch {
                if let isFollowed = try? await SpotifyWebAPIClient.checkArtistFollowed(artistID: artistID, accessToken: accessToken) {
                    var updatedInfo = richInfo
                    updatedInfo.isArtistFollowed = isFollowed
                    richInfo = updatedInfo
                } else {
                    authorizationStatusText = SpotifyWebAPIClient.userFacingMessage(for: error)
                }
                NSLog("Spotify follow artist error: \(error.localizedDescription)")
            }
        }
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

                do {
                    let related = try await SpotifyWebAPIClient.fetchRelatedArtists(id: artistID, accessToken: accessToken)
                    info.relatedArtists = Array(related.prefix(8))
                } catch {
                    NSLog("Spotify related artists refresh warning: \(error.localizedDescription)")
                }
            }

            if tokenBundle?.hasRequiredScopes == true {
                if let trackID = playback.item?.id {
                    do {
                        info.isTrackSaved = try await SpotifyWebAPIClient.checkTrackSaved(trackID: trackID, accessToken: accessToken)
                    } catch {
                        NSLog("Spotify saved track refresh warning: \(error.localizedDescription)")
                    }
                }

                if let artistID = playback.item?.artists.first?.id {
                    do {
                        info.isArtistFollowed = try await SpotifyWebAPIClient.checkArtistFollowed(artistID: artistID, accessToken: accessToken)
                    } catch {
                        NSLog("Spotify artist follow refresh warning: \(error.localizedDescription)")
                    }
                }
            }

            richInfo = info
            updateAuthorizationStatus()
        } catch {
            authorizationStatusText = "Spotify API refresh failed"
            NSLog("Spotify API refresh error: \(error.localizedDescription)")
        }
    }

    private func validAccessToken(requireFullScopes: Bool = false) async -> String? {
        guard var tokenBundle else {
            updateAuthorizationStatus()
            return nil
        }

        if requireFullScopes && !tokenBundle.hasRequiredScopes {
            authorizationStatusText = "Reconnect required: Spotify permissions updated"
            return nil
        }

        if !tokenBundle.needsRefresh {
            updateAuthorizationStatus()
            return tokenBundle.accessToken
        }

        do {
            tokenBundle = try await SpotifyWebAPIClient.refreshToken(
                refreshToken: tokenBundle.refreshToken,
                clientID: tokenBundle.clientID,
                currentScopes: tokenBundle.scopes,
                issuedAt: tokenBundle.issuedAt
            )
            self.tokenBundle = tokenBundle
            SpotifyTokenStore.save(tokenBundle)
            updateAuthorizationStatus()
            return tokenBundle.accessToken
        } catch {
            authorizationStatusText = SpotifyWebAPIClient.refreshFailureMessage(for: error)
            if SpotifyWebAPIClient.requiresReconnect(error) {
                persistentAuthorizationNotice = authorizationStatusText
                SpotifyTokenStore.delete()
                self.tokenBundle = nil
                richInfo = .empty
            }
            NSLog("Spotify token refresh error: \(error.localizedDescription)")
            return nil
        }
    }

    private func updateAuthorizationStatus() {
        guard let tokenBundle else {
            authorizationStatusText = persistentAuthorizationNotice ?? "Not connected"
            return
        }

        let currentClientID = settings.spotifyClientID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !currentClientID.isEmpty && currentClientID != tokenBundle.clientID {
            authorizationStatusText = "Reconnect required: Client ID changed"
            return
        }

        if !tokenBundle.hasRequiredScopes {
            authorizationStatusText = "Reconnect required: Spotify permissions updated"
            return
        }

        if tokenBundle.refreshTokenExpiresSoon {
            authorizationStatusText = "Reconnect soon: Spotify refresh token expiring"
            return
        }

        authorizationStatusText = "Connected"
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
    var trackID: String?
    var artistID: String?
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
    var relatedArtists: [SpotifyRelatedArtist] = []
    var isTrackSaved: Bool?
    var isArtistFollowed: Bool?

    static let empty = SpotifyRichInfo()

    init() {}

    init(playback: SpotifyPlaybackResponse) {
        trackID = playback.item?.id
        artistID = playback.item?.artists.first?.id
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

    var hasGenreTags: Bool {
        !genreTags.isEmpty
    }

    var hasRelatedArtists: Bool {
        !relatedArtists.isEmpty
    }

    var hasDiscoveryContent: Bool {
        hasGenreTags || hasRelatedArtists
    }

    var genreTags: [String] {
        Array((artistGenres ?? [])
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .prefix(6))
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

struct ArtworkCircleView: View {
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
        .clipShape(Circle())
        .overlay {
            Circle()
                .stroke(.white.opacity(0.18), lineWidth: 1)
        }
    }

    private var placeholder: some View {
        ZStack {
            Circle()
                .fill(.white.opacity(0.12))
            Image(systemName: "person.fill")
                .font(.system(size: size * 0.36, weight: .semibold))
                .foregroundStyle(.white.opacity(0.56))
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
    static let requiredScopes: Set<String> = [
        "user-read-playback-state",
        "user-read-currently-playing",
        "user-library-read",
        "user-library-modify",
        "user-follow-read",
        "user-follow-modify"
    ]

    private static var scopeString: String {
        requiredScopes.sorted().joined(separator: " ")
    }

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
            URLQueryItem(name: "scope", value: scopeString),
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
    private static let refreshTokenLifetime: TimeInterval = 60 * 60 * 24 * 30 * 6
    private static let refreshTokenWarningLeadTime: TimeInterval = 60 * 60 * 24 * 14

    var accessToken: String
    var refreshToken: String
    var clientID: String
    var scopes: Set<String>
    var expiresAt: Date
    var issuedAt: Date

    var needsRefresh: Bool {
        expiresAt.timeIntervalSinceNow < 90
    }

    var hasRequiredScopes: Bool {
        SpotifyAuthorization.requiredScopes.isSubset(of: scopes)
    }

    var refreshTokenExpiresAt: Date {
        issuedAt.addingTimeInterval(Self.refreshTokenLifetime)
    }

    var refreshTokenExpiresSoon: Bool {
        refreshTokenExpiresAt.timeIntervalSinceNow < Self.refreshTokenWarningLeadTime
    }
}

enum SpotifyTokenStore {
    private static let service = "dev.local.NowPlayingBar.spotify"
    private static let account = "oauth-token"

    static func load(fallbackClientID: String) -> SpotifyTokenBundle? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data
        else { return nil }

        if let tokenBundle = try? JSONDecoder().decode(SpotifyTokenBundle.self, from: data) {
            return tokenBundle
        }

        if let tokenBundle = try? JSONDecoder().decode(PreRefreshExpirySpotifyTokenBundle.self, from: data) {
            let migratedTokenBundle = SpotifyTokenBundle(
                accessToken: tokenBundle.accessToken,
                refreshToken: tokenBundle.refreshToken,
                clientID: tokenBundle.clientID,
                scopes: tokenBundle.scopes,
                expiresAt: tokenBundle.expiresAt,
                issuedAt: Date()
            )
            save(migratedTokenBundle)
            return migratedTokenBundle
        }

        if let tokenBundle = try? JSONDecoder().decode(PreScopeSpotifyTokenBundle.self, from: data) {
            let migratedTokenBundle = SpotifyTokenBundle(
                accessToken: tokenBundle.accessToken,
                refreshToken: tokenBundle.refreshToken,
                clientID: tokenBundle.clientID,
                scopes: [
                    "user-read-playback-state",
                    "user-read-currently-playing"
                ],
                expiresAt: tokenBundle.expiresAt,
                issuedAt: Date()
            )
            save(migratedTokenBundle)
            return migratedTokenBundle
        }

        guard !fallbackClientID.isEmpty,
              let legacyTokenBundle = try? JSONDecoder().decode(LegacySpotifyTokenBundle.self, from: data)
        else { return nil }

        let migratedTokenBundle = SpotifyTokenBundle(
            accessToken: legacyTokenBundle.accessToken,
            refreshToken: legacyTokenBundle.refreshToken,
            clientID: fallbackClientID,
            scopes: [
                "user-read-playback-state",
                "user-read-currently-playing"
            ],
            expiresAt: legacyTokenBundle.expiresAt,
            issuedAt: Date()
        )
        save(migratedTokenBundle)
        return migratedTokenBundle
    }

    static func save(_ tokenBundle: SpotifyTokenBundle) {
        guard let data = try? JSONEncoder().encode(tokenBundle) else { return }

        let attributes: [String: Any] = [
            kSecValueData as String: data
        ]
        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return }

        guard updateStatus == errSecItemNotFound else {
            NSLog("Spotify token Keychain update failed: \(updateStatus)")
            return
        }

        var addQuery = baseQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus != errSecSuccess {
            NSLog("Spotify token Keychain add failed: \(addStatus)")
        }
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

    private struct LegacySpotifyTokenBundle: Codable {
        let accessToken: String
        let refreshToken: String
        let expiresAt: Date
    }

    private struct PreRefreshExpirySpotifyTokenBundle: Codable {
        let accessToken: String
        let refreshToken: String
        let clientID: String
        let scopes: Set<String>
        let expiresAt: Date
    }

    private struct PreScopeSpotifyTokenBundle: Codable {
        let accessToken: String
        let refreshToken: String
        let clientID: String
        let expiresAt: Date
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

    static func refreshFailureMessage(for error: Error) -> String {
        if let httpError = error as? HTTPError {
            if httpError.message.contains("invalid_grant") {
                return "Reconnect required: Spotify session expired"
            }

            if httpError.message.contains("invalid_client") {
                return "Reconnect required: Spotify Client ID invalid"
            }

            return "Spotify refresh failed: \(httpError.message)"
        }

        return "Spotify refresh failed: \(error.localizedDescription)"
    }

    static func requiresReconnect(_ error: Error) -> Bool {
        guard let httpError = error as? HTTPError else { return false }
        return httpError.message.contains("invalid_grant") || httpError.message.contains("invalid_client")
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
            clientID: clientID,
            scopes: response.scopeSet,
            expiresAt: Date().addingTimeInterval(TimeInterval(response.expiresIn)),
            issuedAt: Date()
        )
    }

    static func refreshToken(refreshToken: String, clientID: String, currentScopes: Set<String>, issuedAt: Date) async throws -> SpotifyTokenBundle {
        let body = formBody([
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "client_id": clientID
        ])
        let response = try await performTokenRequest(body: body)

        return SpotifyTokenBundle(
            accessToken: response.accessToken,
            refreshToken: response.refreshToken ?? refreshToken,
            clientID: clientID,
            scopes: response.scopeSet.isEmpty ? currentScopes : response.scopeSet,
            expiresAt: Date().addingTimeInterval(TimeInterval(response.expiresIn)),
            issuedAt: issuedAt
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

    static func fetchRelatedArtists(id: String, accessToken: String) async throws -> [SpotifyRelatedArtist] {
        let url = apiBaseURL
            .appendingPathComponent("artists")
            .appendingPathComponent(id)
            .appendingPathComponent("related-artists")
        let request = authorizedRequest(url: url, accessToken: accessToken)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
              (200..<300).contains(httpResponse.statusCode)
        else {
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw HTTPError(statusCode: statusCode, message: responseMessage(from: data))
        }

        let responseObject = try JSONDecoder.spotify.decode(SpotifyRelatedArtistsResponse.self, from: data)
        return responseObject.artists.map(SpotifyRelatedArtist.init(response:))
    }

    static func checkTrackSaved(trackID: String, accessToken: String) async throws -> Bool {
        var components = URLComponents(url: apiBaseURL.appendingPathComponent("me/library/contains"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "uris", value: spotifyTrackURI(for: trackID))]

        guard let url = components.url else { throw URLError(.badURL) }
        let request = authorizedRequest(url: url, accessToken: accessToken)
        return try await fetchBooleanFlag(request: request)
    }

    static func setTrackSaved(trackID: String, saved: Bool, accessToken: String) async throws {
        var components = URLComponents(url: apiBaseURL.appendingPathComponent("me/library"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "uris", value: spotifyTrackURI(for: trackID))]

        guard let url = components.url else { throw URLError(.badURL) }
        var request = authorizedRequest(url: url, accessToken: accessToken)
        request.httpMethod = saved ? "PUT" : "DELETE"
        try await performEmptyRequest(request)
    }

    private static func spotifyTrackURI(for trackID: String) -> String {
        "spotify:track:\(trackID)"
    }

    static func checkArtistFollowed(artistID: String, accessToken: String) async throws -> Bool {
        var components = URLComponents(url: apiBaseURL.appendingPathComponent("me/library/contains"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "uris", value: spotifyArtistURI(for: artistID))]

        guard let url = components.url else { throw URLError(.badURL) }
        let request = authorizedRequest(url: url, accessToken: accessToken)
        return try await fetchBooleanFlag(request: request)
    }

    static func setArtistFollowed(artistID: String, followed: Bool, accessToken: String) async throws {
        do {
            try await setLibraryItem(uri: spotifyArtistURI(for: artistID), saved: followed, accessToken: accessToken)
        } catch {
            try await setArtistFollowedWithLegacyEndpoint(artistID: artistID, followed: followed, accessToken: accessToken)
        }
    }

    private static func spotifyArtistURI(for artistID: String) -> String {
        "spotify:artist:\(artistID)"
    }

    private static func setLibraryItem(uri: String, saved: Bool, accessToken: String) async throws {
        var components = URLComponents(url: apiBaseURL.appendingPathComponent("me/library"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "uris", value: uri)]

        guard let url = components.url else { throw URLError(.badURL) }
        var request = authorizedRequest(url: url, accessToken: accessToken)
        request.httpMethod = saved ? "PUT" : "DELETE"
        try await performEmptyRequest(request)
    }

    private static func setArtistFollowedWithLegacyEndpoint(artistID: String, followed: Bool, accessToken: String) async throws {
        var components = URLComponents(url: apiBaseURL.appendingPathComponent("me/following"), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "type", value: "artist"),
            URLQueryItem(name: "ids", value: artistID)
        ]

        guard let url = components.url else { throw URLError(.badURL) }
        var request = authorizedRequest(url: url, accessToken: accessToken)
        request.httpMethod = followed ? "PUT" : "DELETE"
        try await performEmptyRequest(request)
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

    private static func fetchBooleanFlag(request: URLRequest) async throws -> Bool {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
              (200..<300).contains(httpResponse.statusCode)
        else {
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw HTTPError(statusCode: statusCode, message: responseMessage(from: data))
        }

        return (try JSONDecoder.spotify.decode([Bool].self, from: data)).first ?? false
    }

    private static func performEmptyRequest(_ request: URLRequest) async throws {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
              (200..<300).contains(httpResponse.statusCode)
        else {
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw HTTPError(statusCode: statusCode, message: responseMessage(from: data))
        }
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
    let scope: String?

    var scopeSet: Set<String> {
        Set((scope ?? "")
            .split(separator: " ")
            .map(String.init))
    }

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
        case scope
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
    let id: String
    let name: String
    let genres: [String]
    let followers: SpotifyFollowers?
    let popularity: Int?
    let images: [SpotifyImage]
    let externalURLs: SpotifyExternalURLs

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case genres
        case followers
        case popularity
        case images
        case externalURLs = "external_urls"
    }
}

struct SpotifyRelatedArtistsResponse: Codable {
    let artists: [SpotifyArtistResponse]
}

struct SpotifyRelatedArtist: Identifiable, Equatable {
    let id: String
    let name: String
    let imageURL: URL?
    let spotifyURL: URL?
    let genres: [String]

    init(response: SpotifyArtistResponse) {
        id = response.id
        name = response.name
        imageURL = response.images.smallestURL
        spotifyURL = response.externalURLs.spotifyURL
        genres = response.genres
    }
}

struct SpotifyIDsBody: Encodable {
    let ids: [String]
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

    var smallestURL: URL? {
        sorted { ($0.width ?? Int.max) < ($1.width ?? Int.max) }.first?.url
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
