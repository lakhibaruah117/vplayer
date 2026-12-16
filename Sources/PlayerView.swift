import SwiftUI
import AVKit
import MediaPlayer
import UniformTypeIdentifiers

/// Hosts the controller's single video view. Each SwiftUI layout (portrait, fullscreen, mini) gets its own
/// holder. Only ONE holder owns the shared container at a time, decided by `VideoHolderArbiter`: the holder that
/// most recently came on screen wins, and when the owner leaves the screen the container moves to the newest
/// holder still on screen.
///
/// Holders must never "claim" the container from layoutSubviews: during an animated layout switch (fullscreen
/// button, minimise chevron) SwiftUI keeps the outgoing layout in the window while the new one fades in, and two
/// holders stealing the container back and forth from layoutSubviews invalidated each other's layout forever.
/// That infinite layout loop froze the main thread (no button worked, no PiP on Home, black screen on return).
final class VideoHolderView: UIView {
    weak var controller: PlayerController?
    private var lastSize: CGSize = .zero
    override init(frame: CGRect) { super.init(frame: frame); backgroundColor = .black; clipsToBounds = true }
    required init?(coder: NSCoder) { fatalError() }
    var ownsContainer: Bool { controller.map { $0.container.superview === self } ?? false }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard let c = controller else { return }
        if window != nil { c.holders.holderAppeared(self) } else { c.holders.holderDisappeared(self) }
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        // Only the owner touches the container, and only its frame (never re-parents it here).
        guard let c = controller, c.container.superview === self else { return }
        if c.container.frame != bounds { c.container.frame = bounds }
        if bounds.size != lastSize, bounds.width > 0 {
            lastSize = bounds.size
            c.containerResized()
        }
    }
}

/// Decides which on-screen holder shows the single video container (unit-tested).
final class VideoHolderArbiter {
    let content: UIView
    private var holders: [WeakHolder] = []   // in order of appearance, newest last
    /// How many times the container changed holder (diagnostics / regression test for the layout loop).
    private(set) var moves = 0
    private struct WeakHolder { weak var view: UIView? }
    init(content: UIView) { self.content = content }

    var owner: UIView? { content.superview }
    func holderAppeared(_ h: UIView) {
        holders.removeAll { $0.view == nil || $0.view === h }
        holders.append(WeakHolder(view: h))
        attach(to: h)
    }
    func holderDisappeared(_ h: UIView) {
        holders.removeAll { $0.view == nil || $0.view === h }
        guard content.superview === h || content.superview == nil else { return }
        if let next = holders.last(where: { $0.view?.window != nil })?.view { attach(to: next) }
    }
    private func attach(to h: UIView) {
        if content.superview !== h { h.addSubview(content); moves += 1 }
        if content.frame != h.bounds { content.frame = h.bounds }
    }
}

struct VideoSurface: UIViewRepresentable {
    let controller: PlayerController
    func makeUIView(context: Context) -> VideoHolderView {
        let h = VideoHolderView()
        h.controller = controller
        return h
    }
    func updateUIView(_ uiView: VideoHolderView, context: Context) {
        if uiView.controller !== controller { uiView.controller = controller }
    }
}

struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = .white
        v.activeTintColor = UIColor(Color.accentVP)
        v.prioritizesVideoDevices = true
        return v
    }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

/// Hidden system volume view used to change volume by gesture.
final class VolumeHelper {
    static let shared = VolumeHelper()
    let view: MPVolumeView = {
        let v = MPVolumeView(frame: CGRect(x: -2000, y: -2000, width: 10, height: 10))
        v.alpha = 0.01
        return v
    }()
    var slider: UISlider? { view.subviews.compactMap { $0 as? UISlider }.first }
    var volume: Float {
        get { slider?.value ?? AVAudioSession.sharedInstance().outputVolume }
        set { let v = min(1, max(0, newValue)); slider?.value = v; slider?.sendActions(for: .valueChanged) }
    }
}
struct HiddenVolumeView: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView { VolumeHelper.shared.view }
    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}

/// UIKit gesture layer: taps, double taps, long press (2x), pans (volume/brightness/seek/swipe), pinch.
struct GestureLayer: UIViewRepresentable {
    var embedded: Bool
    var enabled: Bool
    var onTap: () -> Void
    var onDoubleTap: (_ leftHalf: Bool) -> Void
    var onLongPress: (_ began: Bool) -> Void
    var onPanBegan: (_ kind: PanKind) -> Void
    var onPanChanged: (_ kind: PanKind, _ translation: CGPoint, _ size: CGSize) -> Void
    var onPanEnded: (_ kind: PanKind, _ translation: CGPoint) -> Void
    var onPinch: (_ scale: CGFloat, _ ended: Bool) -> Void

    enum PanKind { case leftVertical, rightVertical, horizontal, swipe, none }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.backgroundColor = .clear
        v.accessibilityIdentifier = "playerGestureLayer"
        let c = context.coordinator
        let dbl = UITapGestureRecognizer(target: c, action: #selector(Coordinator.double(_:)))
        dbl.numberOfTapsRequired = 2
        let single = UITapGestureRecognizer(target: c, action: #selector(Coordinator.single(_:)))
        single.require(toFail: dbl)
        // Only touches that land on the bare video reach these recognizers (see shouldReceive), and they never
        // hold back touches, so the play / skip buttons react on the first tap without waiting for a double tap.
        for g in [dbl, single] { g.delaysTouchesEnded = false; g.delaysTouchesBegan = false; g.cancelsTouchesInView = false }
        let long = UILongPressGestureRecognizer(target: c, action: #selector(Coordinator.long(_:)))
        long.minimumPressDuration = 0.45
        long.allowableMovement = 12
        let pan = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.pan(_:)))
        pan.maximumNumberOfTouches = 1
        let pinch = UIPinchGestureRecognizer(target: c, action: #selector(Coordinator.pinch(_:)))
        [dbl, single, long, pan, pinch].forEach { $0.delegate = c; v.addGestureRecognizer($0) }
        c.lockable = [dbl, long, pan, pinch]
        return v
    }
    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.lockable.forEach { $0.isEnabled = enabled }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: GestureLayer
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let v = touch.view else { return true }
            return v === g.view || !(v is UIControl)
        }
        var kind: PanKind = .none
        var lockable: [UIGestureRecognizer] = []
        init(_ p: GestureLayer) { parent = p }
        @objc func single(_ g: UITapGestureRecognizer) { parent.onTap() }
        @objc func double(_ g: UITapGestureRecognizer) {
            guard let v = g.view else { return }
            parent.onDoubleTap(g.location(in: v).x < v.bounds.width / 2)
        }
        @objc func long(_ g: UILongPressGestureRecognizer) {
            if g.state == .began { parent.onLongPress(true) }
            else if g.state == .ended || g.state == .cancelled || g.state == .failed { parent.onLongPress(false) }
        }
        @objc func pan(_ g: UIPanGestureRecognizer) {
            guard let v = g.view else { return }
            switch g.state {
            case .began:
                let vel = g.velocity(in: v)
                let x = g.location(in: v).x / max(v.bounds.width, 1)
                if abs(vel.x) > abs(vel.y) { kind = .horizontal }
                else if parent.embedded || (x > 0.38 && x < 0.62) { kind = .swipe }
                else { kind = x < 0.5 ? .leftVertical : .rightVertical }
                parent.onPanBegan(kind)
            case .changed: parent.onPanChanged(kind, g.translation(in: v), v.bounds.size)
            default: parent.onPanEnded(kind, g.translation(in: v)); kind = .none
            }
        }
        @objc func pinch(_ g: UIPinchGestureRecognizer) {
            parent.onPinch(g.scale, g.state == .ended || g.state == .cancelled)
        }
    }
}

/// Scrub thumbnail preview for AVFoundation-readable local files.
final class ScrubPreviewer: ObservableObject {
    @Published var image: UIImage?
    private var gen: AVAssetImageGenerator?
    private var lastRequest: Double = -100
    func setURL(_ url: URL?) {
        image = nil
        guard let url, url.isFileURL, MediaFormats.avNative.contains(url.pathExtension.lowercased()) else { gen = nil; return }
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        g.appliesPreferredTrackTransform = true
        g.maximumSize = CGSize(width: 320, height: 320)
        g.requestedTimeToleranceBefore = CMTime(seconds: 2, preferredTimescale: 600)
        g.requestedTimeToleranceAfter = CMTime(seconds: 2, preferredTimescale: 600)
        gen = g
    }
    func request(_ t: Double) {
        guard let g = gen, abs(t - lastRequest) > 0.7 else { return }
        lastRequest = t
        g.cancelAllCGImageGeneration()
        g.generateCGImagesAsynchronously(forTimes: [NSValue(time: CMTime(seconds: t, preferredTimescale: 600))]) { [weak self] _, cg, _, _, _ in
            guard let cg else { return }
            DispatchQueue.main.async { self?.image = UIImage(cgImage: cg) }
        }
    }
    func reset() { lastRequest = -100; image = nil }
}

enum Orientation {
    /// What the app delegate allows right now. A forced fullscreen locks to landscape until the phone is
    /// physically turned sideways (then rotating back to portrait exits fullscreen, like YouTube); leaving
    /// fullscreen locks to portrait until the phone is held upright again.
    static var lock: UIInterfaceOrientationMask = .allButUpsideDown
    private static var observer: NSObjectProtocol?

    static var scene: UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    }

    static func set(landscape: Bool, completion: ((Bool) -> Void)? = nil) {
        lock = landscape ? .landscape : .portrait
        guard let scene else { completion?(false); return }
        for w in scene.windows { w.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations() }
        var failed = false
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: landscape ? .landscapeRight : .portrait)) { error in
            failed = true
            print("orientation request failed:", error)
            DispatchQueue.main.async { completion?(false) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            if !failed { completion?(scene.interfaceOrientation.isLandscape == landscape) }
        }
    }

    /// Releases the lock once the device's physical orientation matches what we forced.
    static func startObserving() {
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        observer = NotificationCenter.default.addObserver(forName: UIDevice.orientationDidChangeNotification, object: nil, queue: .main) { _ in
            let d = UIDevice.current.orientation
            if lock == .landscape && d.isLandscape { unlock() }
            else if lock == .portrait && d == .portrait { unlock() }
        }
    }
    static func unlock() {
        guard lock != .allButUpsideDown else { return }
        lock = .allButUpsideDown
        scene?.windows.forEach { $0.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations() }
    }

    static var isLandscape: Bool { scene?.interfaceOrientation.isLandscape ?? false }
}

struct PlayerView: View {
    @StateObject private var c: PlayerController
    @StateObject private var scrub = ScrubPreviewer()
    @ObservedObject private var settings = AppSettings.shared
    @Binding var minimized: Bool
    var onClose: () -> Void

    /// Controls visibility: fades out 3 s after the last interaction (playing or paused), tap toggles.
    @StateObject private var overlay: OverlayAutoHide
    @State private var locked = false
    @State private var hud: String?
    @State private var hudIcon = "sun.max.fill"
    @State private var hudLevel: Double?
    @State private var panStartValue: Double = 0
    @State private var seekPreview: Double?
    @State private var scrubbing = false
    @State private var scrubValue: Double = 0
    @State private var pinchBase: CGFloat = 1
    @State private var tapFlash: String?
    @State private var showTracks = false
    @State private var showSubImporter = false
    @State private var showQueue = false
    @State private var showSettings = false
    @State private var showRemaining = true
    @State private var holding2x = false
    @State private var rateBeforeHold: Float = 1
    @State private var miniDrag: CGFloat = 0
    @State private var addRequest: PlaylistAddRequest?
    /// Fullscreen without rotating (portrait videos, or if the system refuses to rotate).
    @State private var portraitFullscreen = false

    init(request: PlaybackRequest, minimized: Binding<Bool>, onClose: @escaping () -> Void) {
        _c = StateObject(wrappedValue: PlayerController(request: request))
        // UI tests keep the controls up (they tap them) unless a test checks the auto-hide itself.
        let autoHide = !TestSupport.isUITest || ProcessInfo.processInfo.arguments.contains("-autohide")
        // (UI tests on slow CI simulators use a longer delay so they can tap a control before it fades.)
        let delay: TimeInterval = ProcessInfo.processInfo.arguments.contains("-autohideSlow") ? 8 : 3
        _overlay = StateObject(wrappedValue: OverlayAutoHide(visible: true, delay: delay, autoHideEnabled: autoHide))
        _minimized = minimized
        self.onClose = onClose
    }

    var step: Double { Double(settings.seekStep) }
    private var anySheetOpen: Bool { showTracks || showQueue || showSettings || showSubImporter || addRequest != nil }

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            let fullscreen = !minimized && (landscape || portraitFullscreen)
            Group {
                if minimized { miniBar }
                // Portrait fullscreen (portrait videos) is only ~400 pt wide: compact controls so nothing is pushed
                // off screen (the 478 pt control row used to widen the whole overlay past the screen edge,
                // leaving close / exit-fullscreen unreachable).
                else if fullscreen { videoBox(embedded: false, compact: geo.size.width < 600, safe: geo.safeAreaInsets).ignoresSafeArea().background(Color.black.ignoresSafeArea()) }
                else { portraitLayout(geo) }
            }
            // Fullscreen with the controls faded out: no status bar, home indicator auto-hides (YouTube-style).
            .statusBarHidden(fullscreen && (!overlay.visible || landscape))
            .persistentSystemOverlays(fullscreen && !overlay.visible ? .hidden : .automatic)
        }
        .preferredColorScheme(.dark)
        .onChange(of: anySheetOpen) { _, open in overlay.setHold("sheet", open) }
        .onAppear { c.start(); scrub.setURL(c.currentURL); overlay.show(); UIApplication.shared.isIdleTimerDisabled = true }
        .onChange(of: c.currentDeleted) { _, gone in if gone { onClose() } }
        .onDisappear { c.close(); UIApplication.shared.isIdleTimerDisabled = false; if Orientation.isLandscape { Orientation.set(landscape: false) } else { Orientation.unlock() } }
        .onChange(of: c.index) { _, _ in scrub.setURL(c.currentURL) }
        .onChange(of: minimized) { _, m in if m { portraitFullscreen = false; if Orientation.isLandscape { Orientation.set(landscape: false) } } }
        // Each presentation lives on its own host view. Stacked on one view, the trailing .fileImporter
        // kept the settings / tracks sheets from ever appearing (the gear button did nothing).
        .background { Color.clear.sheet(isPresented: $showTracks) { TracksSheet(c: c, showSubImporter: $showSubImporter).presentationDetents([.medium, .large]) } }
        .background { Color.clear.sheet(isPresented: $showQueue) { NavigationStack { UpNextList(c: c).navigationTitle("Up next").navigationBarTitleDisplayMode(.inline) }.presentationDetents([.medium, .large]) } }
        .background {
            Color.clear.sheet(isPresented: $showSettings) {
                PlayerSettingsSheet(c: c, showTracks: $showTracks, onAddToPlaylist: { addCurrentToPlaylist() }).presentationDetents([.medium, .large])
            }
        }
        .background { Color.clear.playlistPicker($addRequest) }
        .background {
            Color.clear.fileImporter(isPresented: $showSubImporter, allowedContentTypes: [.item]) { r in
                if case .success(let u) = r { c.addExternalSubtitle(u) }
            }
        }
    }

    /// Fullscreen button: landscape videos rotate the phone to landscape; portrait videos fill the screen upright.
    private func enterFullscreen() {
        let s = c.container.videoSize
        if s.height > s.width * 1.05 { withAnimation(.easeInOut(duration: 0.2)) { portraitFullscreen = true }; return }
        Orientation.set(landscape: true) { ok in
            if !ok { withAnimation(.easeInOut(duration: 0.2)) { portraitFullscreen = true } }
        }
        kick()
    }
    private func exitFullscreen() {
        if portraitFullscreen { withAnimation(.easeInOut(duration: 0.2)) { portraitFullscreen = false } }
        if Orientation.isLandscape { Orientation.set(landscape: false) } else { Orientation.unlock() }
    }

    private func addCurrentToPlaylist() {
        if let u = c.currentURL { addRequest = PlaylistAddRequest(urls: [u]) }
    }

    // MARK: Layouts
    private func portraitLayout(_ geo: GeometryProxy) -> some View {
        let w = geo.size.width
        return VStack(spacing: 0) {
            ZStack {
                videoBox(embedded: true).frame(width: w, height: w * 9 / 16)
            }
            .frame(width: w, height: w * 9 / 16)
            .clipped()
            VStack(spacing: 10) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(c.title).font(.headline).lineLimit(2)
                        Text("\(c.engine.rawValue) · \(Fmt.time(c.duration))\(c.playlist.count > 1 ? " · \(c.index + 1) of \(c.playlist.count)" : "")")
                            .font(.caption).foregroundColor(.secondary)
                    }
                    Spacer()
                    Menu {
                        Button { addCurrentToPlaylist() } label: { Label("Add to playlist…", systemImage: "text.badge.plus") }
                            .accessibilityIdentifier("playerAddToPlaylist")
                        if c.playlist.count > 1 {
                            Button { addRequest = PlaylistAddRequest(urls: c.playlist) } label: { Label("Add whole queue to playlist…", systemImage: "list.bullet.rectangle") }
                        }
                        Button { showSettings = true } label: { Label("Playback settings", systemImage: "gearshape") }
                        Button { showTracks = true } label: { Label("Audio & subtitles", systemImage: "captions.bubble") }
                        if let u = c.currentURL, u.isFileURL { ShareLink(item: u) { Label("Share", systemImage: "square.and.arrow.up") } }
                    } label: { Image(systemName: "ellipsis").font(.title3).frame(width: 32, height: 32) }
                        .accessibilityIdentifier("playerMoreMenu")
                        .padding(.trailing, 6)
                    Button { withAnimation(.spring) { minimized = true } } label: { Image(systemName: "chevron.down").font(.title3) }
                        .accessibilityIdentifier("minimizeButton")
                    Button { onClose() } label: { Image(systemName: "xmark").font(.title3) }.padding(.leading, 10)
                        .accessibilityIdentifier("playerCloseBottom")
                }
                controlRow
            }
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 8)
            Divider().overlay(Color.white.opacity(0.08))
            HStack { Text("Up next").font(.headline); if c.playlist.count > 1 { Text("\(c.index + 1)/\(c.playlist.count)").font(.subheadline).foregroundColor(.secondary) }; Spacer()
                if c.shuffle { Image(systemName: "shuffle").foregroundColor(.accentVP) }
                if c.repeatAll { Image(systemName: "repeat").foregroundColor(.accentVP) }
            }.padding(.horizontal, 16).padding(.vertical, 8)
            UpNextList(c: c)
        }
        .background(alignment: .top) {
            ZStack(alignment: .top) {
                Color.bgVP.ignoresSafeArea()
                // video area (and the status bar above it) stays pure black
                Color.black.frame(height: w * 9 / 16).ignoresSafeArea(edges: .top)
            }
        }
    }

    @ViewBuilder private var ambientGlow: some View {
        if let u = c.currentURL, let img = Thumbnails.shared.cached(u) {
            Image(uiImage: img).resizable().scaledToFill().blur(radius: 50).opacity(0.55).clipped().allowsHitTesting(false)
        } else {
            LinearGradient(colors: [Color.accentVP.opacity(0.18), .clear], startPoint: .top, endPoint: .bottom).allowsHitTesting(false)
        }
    }

    private var miniBar: some View {
        HStack(spacing: 12) {
            VideoSurface(controller: c).frame(width: 112, height: 63).clipShape(RoundedRectangle(cornerRadius: 6)).allowsHitTesting(false)
            VStack(alignment: .leading, spacing: 2) {
                Text(c.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text("\(Fmt.time(c.position)) / \(Fmt.time(c.duration))").font(.caption2.monospacedDigit()).foregroundColor(.secondary)
            }
            Spacer(minLength: 4)
            Button { withAnimation(.spring) { minimized = false } } label: { Image(systemName: "chevron.up").font(.body).frame(width: 30, height: 40) }
                .accessibilityIdentifier("miniExpand")
            Button { c.togglePlay() } label: { Image(systemName: c.isPlaying ? "pause.fill" : "play.fill").font(.title3).frame(width: 40, height: 40) }
                .accessibilityIdentifier("miniPlayPause").accessibilityLabel(c.isPlaying ? "Pause" : "Play")
            Button { c.next() } label: { Image(systemName: "forward.end.fill").font(.body).frame(width: 34, height: 40) }.disabled(!c.hasNext)
            Button { onClose() } label: { Image(systemName: "xmark").font(.body).frame(width: 34, height: 40) }
                .accessibilityIdentifier("miniClose")
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(.ultraThickMaterial)
        .overlay(alignment: .bottom) {
            GeometryReader { g in Rectangle().fill(Color.accentVP).frame(width: g.size.width * (c.duration > 0 ? c.position / c.duration : 0), height: 2) }.frame(height: 2)
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 8)
        .offset(y: min(0, miniDrag) / 3)
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.spring) { minimized = false } }
        .gesture(DragGesture(minimumDistance: 10).onChanged { miniDrag = $0.translation.height }.onEnded { v in
            miniDrag = 0
            if v.translation.height < -30 { withAnimation(.spring) { minimized = false } }
            else if v.translation.height > 40 { onClose() }
        })
        // .contain keeps each button's own identifier (miniPlayPause, miniExpand, miniClose); without it the
        // container id replaced them all with "miniPlayer".
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("miniPlayer")
    }

    /// The video with all overlays. `embedded` = portrait top area.
    private func videoBox(embedded: Bool, compact: Bool = false, safe: EdgeInsets = EdgeInsets()) -> some View {
        ZStack {
            Color.black
            VideoSurface(controller: c).accessibilityIdentifier("playerSurface")
            if TestSupport.isUITest {
                // Test-only readout: is the picture really rendering (used by the background/foreground UI test).
                Text(c.videoDiag).font(.system(size: 7)).foregroundColor(.white.opacity(0.5))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .allowsHitTesting(false).accessibilityIdentifier("videoDiag")
            }
            if let t = c.externalCueText {
                VStack { Spacer()
                    Text(t)
                        .font(.system(size: (embedded ? 14 : 19) * CGFloat(settings.subtitleScale) / 100, weight: .semibold))
                        .foregroundColor(Color(hex: settings.subtitleColorHex))
                        .multilineTextAlignment(.center)
                        .shadow(color: .black, radius: 2).shadow(color: .black, radius: 2)
                        .padding(.horizontal, 24).padding(.bottom, overlay.visible ? (embedded ? 40 : 130) : 20)
                }.allowsHitTesting(false)
            }
            GestureLayer(embedded: embedded, enabled: !locked, onTap: toggleControls, onDoubleTap: doubleTap, onLongPress: longPress,
                         onPanBegan: panBegan, onPanChanged: panChanged, onPanEnded: { k, t in panEnded(k, t, embedded: embedded) }, onPinch: pinch)
            HiddenVolumeView().frame(width: 1, height: 1).opacity(0.01).allowsHitTesting(false)

            if c.isBuffering && c.errorMessage == nil { ProgressView().tint(.white).scaleEffect(1.5).allowsHitTesting(false) }
            if let e = c.errorMessage { errorView(e) }
            hudView
            if let f = tapFlash { flashView(f) }
            if holding2x {
                VStack { Label("2x  ▸▸", systemImage: "forward.fill").font(.caption.weight(.bold)).padding(.horizontal, 12).padding(.vertical, 6)
                        .background(.black.opacity(0.6), in: Capsule()).padding(.top, 14); Spacer() }.allowsHitTesting(false)
            }
            if locked { lockedOverlay }
            else if overlay.visible { controlsOverlay(embedded: embedded, compact: compact, safe: safe).transition(.opacity) }

            if let t = c.toast {
                VStack { Text(t).font(.subheadline.weight(.medium)).padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule()).padding(.top, embedded ? 40 : 60); Spacer() }
                    .allowsHitTesting(false).accessibilityIdentifier("playerToast")
            }
        }
        .animation(.easeInOut(duration: 0.25), value: overlay.visible)
        .clipped()
    }

    private func controlsOverlay(embedded: Bool, compact: Bool = false, safe: EdgeInsets = EdgeInsets()) -> some View {
        ZStack {
            Color.black.opacity(embedded ? 0.35 : 0.25).allowsHitTesting(false)
            LinearGradient(colors: [.black.opacity(0.6), .clear, .clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
            VStack(spacing: 0) {
                topBar(embedded: embedded, compact: compact)
                Spacer()
                if let p = scrub.image, scrubbing || seekPreview != nil {
                    Image(uiImage: p).resizable().scaledToFit().frame(height: embedded ? 60 : 100).clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(.white, lineWidth: 1.5)).padding(.bottom, 6)
                }
                seekRow(embedded: embedded)
            }
            // Fullscreen draws edge to edge, but its buttons stay out of the notch / Dynamic Island / home indicator.
            .padding(embedded ? EdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10)
                              : EdgeInsets(top: max(10, safe.top), leading: max(20, safe.leading), bottom: max(10, safe.bottom), trailing: max(20, safe.trailing)))
            // Sizes: embedded (portrait top area) / compact fullscreen (portrait videos, ~400 pt) / landscape.
            let skipDim: CGFloat = embedded ? 46 : (compact ? 54 : 62), skipFont: CGFloat = embedded ? 22 : (compact ? 26 : 30)
            let playDim: CGFloat = embedded ? 64 : (compact ? 74 : 86), playFont: CGFloat = embedded ? 30 : (compact ? 34 : 40)
            let edgeDim: CGFloat = compact ? 46 : 54, edgeFont: CGFloat = compact ? 20 : 24
            HStack(spacing: embedded ? 36 : (compact ? 14 : 40)) {
                if !embedded {
                    circleButton("backward.end.fill", size: edgeFont, dim: edgeDim, id: "centerPrev") { c.previous(); kick() }
                        .disabled(!c.hasPrevious && c.position < 5).opacity(!c.hasPrevious && c.position < 5 ? 0.35 : 1)
                }
                circleButton("gobackward.\(Int(step))", size: skipFont, dim: skipDim, id: "centerBack") { c.skip(-step); flash(left: true); kick() }
                Button { c.togglePlay(); kick() } label: {
                    Image(systemName: c.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: playFont, weight: .bold)).foregroundColor(.white)
                        .frame(width: playDim, height: playDim).background(.black.opacity(0.45), in: Circle())
                }.accessibilityIdentifier("playerPlayPause").accessibilityLabel(c.isPlaying ? "Pause" : "Play")
                circleButton("goforward.\(Int(step))", size: skipFont, dim: skipDim, id: "centerForward") { c.skip(step); flash(left: false); kick() }
                if !embedded {
                    circleButton("forward.end.fill", size: edgeFont, dim: edgeDim, id: "centerNext") { c.next(); kick() }
                        .disabled(!c.hasNext).opacity(c.hasNext ? 1 : 0.35)
                }
            }
            if !embedded {
                HStack {
                    VStack(spacing: 16) {
                        sideButton("lock.open.fill", id: "lockButton") { locked = true; overlay.hide() }
                    }.padding(.leading, max(14, safe.leading))
                    Spacer()
                    VStack(spacing: 16) {
                        sideButton("camera.fill", id: "screenshotButton") { c.screenshot(); kick() }
                        sideButton("list.bullet", id: "queueButton") { showQueue = true }
                    }.padding(.trailing, max(14, safe.trailing))
                }
                // Narrow (portrait) fullscreen: keep the side buttons clear of the centre row.
                .offset(y: compact ? 130 : 0)
            }
        }
    }

    private func topBar(embedded: Bool, compact: Bool = false) -> some View {
        HStack(spacing: embedded ? 14 : (compact ? 11 : 18)) {
            if embedded {
                Button { withAnimation(.spring) { minimized = true } } label: { Image(systemName: "chevron.down").frame(width: 32, height: 32) }
                    .accessibilityIdentifier("playerMinimizeTop")
            } else {
                Button { exitFullscreen() } label: { Image(systemName: "chevron.down").frame(width: 32, height: 32) }
                    .accessibilityIdentifier("exitFullscreen")
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.title).font(.headline).lineLimit(1)
                    Text("\(c.engine.rawValue)\(c.playlist.count > 1 ? " · \(c.index + 1)/\(c.playlist.count)" : "")").font(.caption2).foregroundColor(.secondary)
                }
                .layoutPriority(-1)   // the title gives way (truncates) before any button is pushed off screen
            }
            Spacer()
            Button { showTracks = true; kick() } label: { Image(systemName: "captions.bubble") }.accessibilityIdentifier("tracksButton")
            Menu {
                ForEach([0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0], id: \.self) { r in
                    Button { c.setRate(Float(r)); menuClosed() } label: { Label(rateText(r), systemImage: abs(Double(c.rate) - r) < 0.01 ? "checkmark" : "") }
                }
            } label: { Text(rateText(Double(c.rate))).font(.subheadline.weight(.bold)).frame(minWidth: 34) }
                .simultaneousGesture(TapGesture().onEnded { menuOpened() })
                .accessibilityIdentifier("speedMenu")
            AirPlayButton().frame(width: 28, height: 28)
                .simultaneousGesture(TapGesture().onEnded { menuOpened() })
            if !embedded {
                Menu {
                    ForEach(AspectMode.allCases) { m in
                        Button { c.aspect = m; c.zoom = 1; pinchBase = 1; menuClosed() } label: { Label(m.rawValue, systemImage: c.aspect == m ? "checkmark" : "") }
                    }
                } label: { Image(systemName: "aspectratio") }
                    .simultaneousGesture(TapGesture().onEnded { menuOpened() })
                    .accessibilityIdentifier("aspectMenu")
            }
            Button { c.togglePiP(); kick() } label: { Image(systemName: c.pipActive ? "pip.exit" : "pip.enter") }.accessibilityIdentifier("pipButton")
            Button { showSettings = true } label: { Image(systemName: "gearshape") }.accessibilityIdentifier("playerSettingsButton")
            if !embedded {
                Button { onClose() } label: { Image(systemName: "xmark") }.accessibilityIdentifier("playerClose")
            }
        }
        .font(embedded ? .body : .title3).foregroundColor(.white)
    }

    private func rateText(_ r: Double) -> String { r == 1 ? "1x" : String(format: "%gx", r) }

    private func seekRow(embedded: Bool) -> some View {
        VStack(spacing: 2) {
            if let a = c.abA, !embedded { HStack { Text("A \(Fmt.time(a))" + (c.abB.map { "  ·  B \(Fmt.time($0))" } ?? "")).font(.caption).foregroundColor(.accentVP); Spacer() } }
            HStack(spacing: 8) {
                Text(Fmt.time(scrubbing ? scrubValue : (seekPreview ?? c.position))).font(.caption.monospacedDigit())
                Slider(value: Binding(get: { scrubbing ? scrubValue : (seekPreview ?? c.position) }, set: { scrubValue = $0; scrub.request($0) }),
                       in: 0...max(c.duration, 1),
                       onEditingChanged: { editing in
                           if editing { scrubbing = true; scrubValue = c.position; overlay.setHold("scrub", true) }
                           else { c.seek(to: scrubValue); scrubbing = false; scrub.reset(); overlay.setHold("scrub", false) }
                       })
                    .tint(.accentVP)
                    .accessibilityIdentifier("seekBar")
                Button { showRemaining.toggle() } label: {
                    Text(showRemaining ? "-" + Fmt.time(max(0, c.duration - (scrubbing ? scrubValue : c.position))) : Fmt.time(c.duration)).font(.caption.monospacedDigit())
                }
                if embedded {
                    Button { enterFullscreen() } label: { Image(systemName: "arrow.up.left.and.arrow.down.right").font(.subheadline.weight(.semibold)).frame(width: 36, height: 36).contentShape(Rectangle()) }
                        .accessibilityIdentifier("fullscreenButton")
                } else {
                    Button { exitFullscreen() } label: { Image(systemName: "arrow.down.right.and.arrow.up.left").font(.subheadline.weight(.semibold)).frame(width: 36, height: 36).contentShape(Rectangle()) }
                        .accessibilityIdentifier("exitFullscreenButton")
                }
            }
        }
        .foregroundColor(.white)
    }

    /// ⏮  ⟲10  ▶︎/❚❚  10⟳  ⏭  — below the seek bar.
    private var controlRow: some View {
        HStack(spacing: 0) {
            Spacer()
            bottomButton("backward.end.fill", id: "prevButton", disabled: !c.hasPrevious && c.position < 5, label: "Previous") { c.previous(); kick() }
            Spacer()
            bottomButton("gobackward.\(Int(step))", id: "backButton", label: "Back \(Int(step)) seconds") { c.skip(-step); kick() }
            Spacer()
            bottomButton(c.isPlaying ? "pause.fill" : "play.fill", id: "bottomPlayPause", big: true, label: c.isPlaying ? "Pause" : "Play") { c.togglePlay(); kick() }
            Spacer()
            bottomButton("goforward.\(Int(step))", id: "forwardButton", label: "Forward \(Int(step)) seconds") { c.skip(step); kick() }
            Spacer()
            bottomButton("forward.end.fill", id: "nextButton", disabled: !c.hasNext, label: "Next") { c.next(); kick() }
            Spacer()
        }
        .foregroundColor(.white)
    }

    private var lockedOverlay: some View {
        VStack {
            Spacer()
            Button { locked = false; overlay.show() } label: {
                Label("Tap to unlock", systemImage: "lock.fill").font(.subheadline.weight(.semibold)).padding(12).background(.ultraThinMaterial, in: Capsule())
            }.accessibilityIdentifier("unlockButton")
            .padding(.bottom, 30)
        }
    }

    @ViewBuilder private var hudView: some View {
        if let h = hud {
            VStack(spacing: 8) {
                Image(systemName: hudIcon).font(.system(size: 24))
                Text(h).font(.subheadline.monospacedDigit().weight(.semibold))
                if let l = hudLevel { ProgressView(value: l).tint(.white).frame(width: 110) }
            }
            .padding(16).background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 14))
            .allowsHitTesting(false)
        }
    }

    private func flashView(_ f: String) -> some View {
        GeometryReader { g in
            ZStack {
                Ellipse().fill(Color.white.opacity(0.13))
                    .frame(width: g.size.width * 0.75, height: g.size.height * 1.6)
                    .offset(x: f == "back" ? -g.size.width * 0.5 : g.size.width * 0.5)
                VStack(spacing: 4) {
                    Image(systemName: f == "back" ? "backward.fill" : "forward.fill").font(.system(size: 22))
                    Text("\(Int(step)) seconds").font(.caption.weight(.semibold))
                }
                .offset(x: f == "back" ? -g.size.width * 0.3 : g.size.width * 0.3)
            }
            .frame(width: g.size.width, height: g.size.height)
        }
        .clipped().allowsHitTesting(false).transition(.opacity)
    }

    private func errorView(_ e: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").font(.title).foregroundColor(.yellow)
            Text(e).multilineTextAlignment(.center).font(.subheadline)
            HStack {
                Button("Try other engine") { c.switchEngine() }.buttonStyle(.borderedProminent).tint(.accentVP)
                if c.hasNext { Button("Next video") { c.next() }.buttonStyle(.bordered) }
            }
        }.padding(20).background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 16))
    }

    private func circleButton(_ icon: String, size: CGFloat, dim: CGFloat, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: size, weight: .semibold)).foregroundColor(.white)
                .frame(width: dim, height: dim).background(.black.opacity(0.3), in: Circle())
        }.accessibilityIdentifier(id)
    }
    private func sideButton(_ icon: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).font(.system(size: 17)).foregroundColor(.white).frame(width: 40, height: 40).background(.black.opacity(0.35), in: Circle()) }
            .accessibilityIdentifier(id)
    }
    private func bottomButton(_ icon: String, id: String, big: Bool = false, disabled: Bool = false, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).font(.system(size: big ? 30 : 21, weight: .semibold)).frame(width: 46, height: 44) }
            .disabled(disabled).opacity(disabled ? 0.35 : 1)
            .accessibilityIdentifier(id)
            .accessibilityLabel(label)
    }

    // MARK: Gesture handlers
    private func toggleControls() { overlay.toggle() }
    /// Any button press: keep the controls up for another 3 s.
    private func kick() { overlay.poke() }
    /// SwiftUI can't tell us reliably when a Menu closes without a choice, so the hold also expires on its own.
    private func menuOpened() { overlay.setHold("menu", true, expiresAfter: 8) }
    private func menuClosed() { overlay.setHold("menu", false) }
    private func flash(left: Bool) {
        withAnimation(.easeOut(duration: 0.15)) { tapFlash = left ? "back" : "fwd" }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) { withAnimation { tapFlash = nil } }
    }
    private func doubleTap(_ left: Bool) {
        c.skip(left ? -step : step)
        flash(left: left)
    }
    private func longPress(_ began: Bool) {
        if began { rateBeforeHold = c.rate; c.setRate(2); holding2x = true; if !c.isPlaying { c.play() } }
        else if holding2x { c.setRate(rateBeforeHold); holding2x = false }
    }
    /// Default: LEFT = volume, RIGHT = brightness. Swappable in Settings.
    private func isVolume(_ k: GestureLayer.PanKind) -> Bool {
        let leftIsVolume = !settings.swapGestureSides
        return k == .leftVertical ? leftIsVolume : !leftIsVolume
    }
    private func panBegan(_ k: GestureLayer.PanKind) {
        if overlay.visible { overlay.setHold("pan", true) }
        switch k {
        case .horizontal: panStartValue = c.position; scrub.reset()
        case .leftVertical, .rightVertical:
            panStartValue = isVolume(k) ? Double(VolumeHelper.shared.volume) : Double(UIScreen.main.brightness)
        default: break
        }
    }
    private func panChanged(_ k: GestureLayer.PanKind, _ t: CGPoint, _ size: CGSize) {
        switch k {
        case .horizontal:
            let span = max(60, min(c.duration * 0.5, 300))
            let target = min(max(0, panStartValue + Double(t.x / max(size.width, 1)) * span), max(c.duration, 0))
            seekPreview = target
            scrub.request(target)
            let diff = target - panStartValue
            hudIcon = diff >= 0 ? "forward.fill" : "backward.fill"
            hud = "\(Fmt.time(target))  (\(diff >= 0 ? "+" : "-")\(Fmt.time(abs(diff))))"
            hudLevel = nil
        case .leftVertical, .rightVertical:
            let v = min(1, max(0, panStartValue - Double(t.y / max(size.height * 0.7, 1))))
            hudLevel = v
            if isVolume(k) { VolumeHelper.shared.volume = Float(v); hudIcon = v == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill"; hud = "Volume \(Int(v * 100))%" }
            else { UIScreen.main.brightness = CGFloat(v); hudIcon = "sun.max.fill"; hud = "Brightness \(Int(v * 100))%" }
        default: break
        }
    }
    private func panEnded(_ k: GestureLayer.PanKind, _ t: CGPoint, embedded: Bool) {
        if k == .horizontal, let target = seekPreview { c.seek(to: target) }
        if k == .swipe {
            if embedded {
                if t.y > 50 { withAnimation(.spring) { minimized = true } }       // swipe down: minimize
                else if t.y < -50 { enterFullscreen() }                           // swipe up: fullscreen
            } else {
                if t.y < -50 { showQueue = true }                                 // swipe up: up next
                else if t.y > 50 { exitFullscreen() }                             // swipe down: exit fullscreen
            }
        }
        seekPreview = nil
        scrub.reset()
        overlay.setHold("pan", false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { hud = nil; hudLevel = nil }
    }
    private func pinch(_ scale: CGFloat, _ ended: Bool) {
        let z = min(4, max(1, pinchBase * scale))
        c.zoom = z
        hud = String(format: "Zoom %.1fx", z); hudIcon = "plus.magnifyingglass"; hudLevel = nil
        if ended {
            pinchBase = z
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { hud = nil }
        }
    }
}

/// YouTube-like settings sheet.
struct PlayerSettingsSheet: View {
    @ObservedObject var c: PlayerController
    @Binding var showTracks: Bool
    var onAddToPlaylist: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                if let onAddToPlaylist {
                    Section {
                        Button { dismiss(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { onAddToPlaylist() } } label: { Label("Add to playlist…", systemImage: "text.badge.plus") }
                            .accessibilityIdentifier("settingsAddToPlaylist")
                    }
                }
                Section {
                    Picker(selection: Binding(get: { Double(c.rate) }, set: { c.setRate(Float($0)) })) {
                        ForEach([0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0], id: \.self) { r in Text(r == 1 ? "Normal" : String(format: "%gx", r)).tag(r) }
                    } label: { Label("Playback speed", systemImage: "speedometer") }
                    Button { dismiss(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { showTracks = true } } label: { Label("Audio & subtitles", systemImage: "captions.bubble") }
                    Picker(selection: $c.aspect) { ForEach(AspectMode.allCases) { Text($0.rawValue).tag($0) } } label: { Label("Aspect ratio", systemImage: "aspectratio") }
                }
                Section {
                    Toggle(isOn: $c.loopOne) { Label("Loop video", systemImage: "repeat.1") }
                    Toggle(isOn: $c.repeatAll) { Label("Repeat all", systemImage: "repeat") }
                    Toggle(isOn: $c.shuffle) { Label("Shuffle", systemImage: "shuffle") }
                    Button { c.markAB() } label: { Label(c.abA == nil ? "A–B repeat: set A" : (c.abB == nil ? "A–B repeat: set B" : "A–B repeat: clear"), systemImage: "point.topleft.down.to.point.bottomright.curvepath") }
                }
                Section("Sleep timer") {
                    Picker(selection: Binding(get: { sleepTag }, set: { setSleepTag($0) })) {
                        Text("Off").tag(0)
                        ForEach([5, 15, 30, 45, 60, 90], id: \.self) { Text("\($0) minutes").tag($0) }
                        Text("End of video").tag(-1)
                    } label: { Label("Sleep timer", systemImage: "moon.zzz") }
                }
                Section {
                    Button { c.screenshot(); dismiss() } label: { Label("Screenshot to Photos", systemImage: "camera") }
                    Button { c.togglePiP(); dismiss() } label: { Label("Picture in Picture", systemImage: "pip.enter") }
                    Button { c.switchEngine(); dismiss() } label: { Label("Switch engine (now \(c.engine.rawValue))", systemImage: "gearshape.2") }
                }
            }
            .navigationTitle("Playback settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
    }
    private var sleepTag: Int {
        switch c.sleep { case .off: return 0; case .endOfVideo: return -1; case .minutes(let m): return m }
    }
    private func setSleepTag(_ t: Int) { c.setSleep(t == 0 ? .off : (t == -1 ? .endOfVideo : .minutes(t))) }
}

struct UpNextList: View {
    @ObservedObject var c: PlayerController
    @State private var addRequest: PlaylistAddRequest?
    var body: some View {
        ScrollViewReader { proxy in
            List {
                ForEach(Array(c.playlist.enumerated()), id: \.offset) { i, u in
                    Button { c.load(index: i) } label: {
                        HStack(alignment: .center, spacing: 12) {
                            ThumbBox(url: u, cornerRadius: 6).frame(width: 120, height: 68)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(LibraryStore.shared.displayName(for: u))
                                    .font(.subheadline.weight(i == c.index ? .bold : .regular)).lineLimit(2)
                                    .foregroundColor(i == c.index ? .accentVP : .primary)
                                if i == c.index { Label("Now playing", systemImage: "speaker.wave.2.fill").font(.caption2).foregroundColor(.accentVP) }
                                else if let d = PlaybackStore.shared.duration(u) { Text(Fmt.time(d)).font(.caption).foregroundColor(.secondary) }
                            }
                            Spacer(minLength: 0)
                        }
                        .frame(height: 68)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                    .contextMenu {
                        Button { c.load(index: i) } label: { Label("Play", systemImage: "play.fill") }
                        AddToPlaylistButton(urls: [u], request: $addRequest)
                    }
                    .listRowBackground(i == c.index ? Color.accentVP.opacity(0.12) : Color.clear)
                    .id(i)
                    .accessibilityIdentifier("upNext_\(i)")
                }
            }
            .listStyle(.plain)
            .onAppear { proxy.scrollTo(c.index, anchor: .center) }
            .playlistPicker($addRequest)
        }
    }
}

struct TracksSheet: View {
    @ObservedObject var c: PlayerController
    @Binding var showSubImporter: Bool
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section("Audio track") {
                    if c.audioTracks.isEmpty { Text("Default").foregroundColor(.secondary) }
                    ForEach(c.audioTracks) { t in
                        Button { c.selectAudio(t.id) } label: { HStack { Text(t.name); Spacer(); if t.id == c.currentAudio { Image(systemName: "checkmark").foregroundColor(.accentVP) } } }
                    }
                }
                Section("Subtitles") {
                    if c.subtitleTracks.isEmpty { Text("No embedded subtitles").foregroundColor(.secondary) }
                    ForEach(c.subtitleTracks) { t in
                        Button { c.selectSubtitle(t.id) } label: { HStack { Text(t.name); Spacer(); if t.id == c.currentSubtitle { Image(systemName: "checkmark").foregroundColor(.accentVP) } } }
                    }
                    Button { dismiss(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { showSubImporter = true } } label: { Label("Load subtitle file (.srt / .ass / .vtt)", systemImage: "doc.badge.plus") }
                }
                Section("Sync") {
                    Stepper(value: $c.subtitleDelay, in: -30...30, step: 0.1) { Text("Subtitle delay: \(String(format: "%+.1f", c.subtitleDelay))s") }
                    Stepper(value: $c.audioDelay, in: -10...10, step: 0.05) { Text("Audio delay: \(String(format: "%+.2f", c.audioDelay))s") }
                        .disabled(c.engine == .av)
                    if c.engine == .av { Text("Audio delay needs the VLC engine (More ▸ Switch engine).").font(.caption).foregroundColor(.secondary) }
                }
                Section("Subtitle style") {
                    Stepper(value: $settings.subtitleScale, in: 50...300, step: 10) { Text("Size: \(settings.subtitleScale)%") }
                    Picker("Color", selection: $settings.subtitleColorHex) {
                        Text("White").tag("FFFFFF"); Text("Yellow").tag("FFE600"); Text("Cyan").tag("00E5FF"); Text("Green").tag("7CFF4F")
                    }
                    Button("Apply style now (reloads video at same spot)") { c.load(index: c.index, engineOverride: c.engine, keepPosition: true); dismiss() }
                }
            }
            .navigationTitle("Audio & Subtitles").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}

