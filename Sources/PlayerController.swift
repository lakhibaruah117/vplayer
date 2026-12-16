import Foundation
import UIKit
import AVFoundation
import AVKit
import MediaPlayer
import Photos
import MobileVLCKit

enum EngineKind: String { case vlc = "VLC", av = "AVPlayer" }
enum AspectMode: String, CaseIterable, Identifiable {
    case fit = "Fit", fill = "Fill", stretch = "Stretch", r169 = "16:9", r43 = "4:3"
    var id: String { rawValue }
}
enum SleepMode: Equatable { case off, minutes(Int), endOfVideo }

struct TrackOption: Identifiable, Hashable { let id: Int32; let name: String }

struct PlaybackRequest: Identifiable {
    let id = UUID()
    var urls: [URL]
    var index: Int
    var title: String? = nil
    var httpHeaders: [String: String] = [:]
    var cookies: [HTTPCookie] = []
    var forceEngine: EngineKind? = nil
    var shuffle = false
    var repeatAll = false
}

/// Hosts the engine's rendering view and applies aspect + zoom.
final class PlayerContainerView: UIView {
    let vlcView = UIView()
    let avLayer = AVPlayerLayer()
    /// VLC frames handed over by the frame sink (inline video + the Picture in Picture source for VLC).
    let sbLayer = AVSampleBufferDisplayLayer()
    var videoSize: CGSize = .zero { didSet { setNeedsLayout() } }
    var aspect: AspectMode = .fit { didSet { setNeedsLayout() } }
    var zoom: CGFloat = 1 { didSet { setNeedsLayout() } }
    var usingAV = false { didSet { updateVisibility() } }
    /// VLC renders through `sbLayer` instead of its own view.
    var usingSampleBuffer = false { didSet { updateVisibility() } }
    private func updateVisibility() {
        avLayer.isHidden = !usingAV
        sbLayer.isHidden = usingAV || !usingSampleBuffer
        vlcView.isHidden = usingAV || usingSampleBuffer
        setNeedsLayout()
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        vlcView.backgroundColor = .black
        vlcView.isUserInteractionEnabled = false
        addSubview(vlcView)
        layer.addSublayer(avLayer)
        avLayer.videoGravity = .resizeAspect
        layer.addSublayer(sbLayer)
        sbLayer.videoGravity = .resizeAspect
        sbLayer.backgroundColor = UIColor.black.cgColor
        sbLayer.isHidden = true
    }
    required init?(coder: NSCoder) { fatalError() }

    private func fitted(_ ratio: CGFloat, in b: CGRect, fill: Bool) -> CGRect {
        guard ratio > 0, b.width > 0, b.height > 0 else { return b }
        let br = b.width / b.height
        var w = b.width, h = b.height
        if (ratio > br) != fill { h = w / ratio } else { w = h * ratio }
        return CGRect(x: b.midX - w / 2, y: b.midY - h / 2, width: w, height: h)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let b = bounds
        let vr = videoSize.height > 0 ? videoSize.width / videoSize.height : 16.0 / 9.0
        var rect: CGRect
        switch aspect {
        case .fit: rect = fitted(vr, in: b, fill: false)
        case .fill: rect = fitted(vr, in: b, fill: true)
        case .stretch: rect = b
        case .r169: rect = fitted(16.0 / 9.0, in: b, fill: false)
        case .r43: rect = fitted(4.0 / 3.0, in: b, fill: false)
        }
        if videoSize == .zero && aspect != .stretch { rect = b }
        let z = max(1, zoom)
        let zr = CGRect(x: rect.midX - rect.width * z / 2, y: rect.midY - rect.height * z / 2, width: rect.width * z, height: rect.height * z)
        avLayer.videoGravity = videoSize == .zero ? .resizeAspect : .resize
        avLayer.frame = zr
        sbLayer.videoGravity = videoSize == .zero ? .resizeAspect : .resize
        sbLayer.frame = zr
        // VLC keeps aspect inside its drawable; the controller sets videoAspectRatio for forced modes.
        vlcView.frame = zr
        // VLC's own render view lives inside the drawable; keep it matching after every layout change
        for sub in vlcView.subviews where sub.frame != vlcView.bounds { sub.frame = vlcView.bounds }
        CATransaction.commit()
    }
}

final class PlayerController: NSObject, ObservableObject {
    // Published state
    @Published var isPlaying = false { didSet { if oldValue != isPlaying { pipPlaybackStateChanged() } } }
    @Published var isBuffering = true
    @Published var position: Double = 0
    @Published var duration: Double = 0 { didSet { if oldValue != duration { pipPlaybackStateChanged() } } }
    @Published var rate: Float = 1
    @Published var title: String = ""
    @Published var engine: EngineKind = .vlc
    @Published var aspect: AspectMode = .fit { didSet { container.aspect = aspect; applyVLCAspect() } }
    @Published var zoom: CGFloat = 1 { didSet { container.zoom = zoom } }
    @Published var audioTracks: [TrackOption] = []
    @Published var subtitleTracks: [TrackOption] = []
    @Published var currentAudio: Int32 = -1
    @Published var currentSubtitle: Int32 = -1
    @Published var subtitleDelay: Double = 0 { didSet { applyDelays() } }
    @Published var audioDelay: Double = 0 { didSet { applyDelays() } }
    @Published var externalCueText: String?
    @Published var abA: Double?
    @Published var abB: Double?
    @Published var loopOne = false
    @Published var repeatAll = false
    @Published var shuffle = false
    @Published var sleep: SleepMode = .off
    @Published var sleepFireDate: Date?
    @Published var errorMessage: String?
    @Published var pipActive = false
    @Published var pipPossible = false
    /// HDR state of the current AVPlayer item for diagnostics: none / hdr / sdr (tone-mapped).
    private(set) var hdrDiag = "none"
    /// The video on screen was permanently deleted: the player screen closes.
    @Published var currentDeleted = false
    @Published var index = 0
    @Published var playlist: [URL] = []
    @Published var toast: String?

    let container = PlayerContainerView()
    /// Which on-screen video holder (portrait / fullscreen / mini) shows `container`; see VideoHolderView.
    lazy var holders = VideoHolderArbiter(content: container)
    private(set) var vlc: VLCMediaPlayer?
    private(set) var av: AVPlayer?
    private var avTimeObs: Any?
    private var avKVO: [NSKeyValueObservation] = []
    private var avOutput: AVPlayerItemVideoOutput?
    /// AVPlayer Picture in Picture (built from the on-screen AVPlayerLayer, kept alive here).
    private(set) var pip: AVPictureInPictureController?
    /// VLC Picture in Picture: sample-buffer content source fed by `frameSink`. Lives as long as the player screen.
    private(set) var vlcPiP: AVPictureInPictureController?
    private var vlcPiPObs: NSKeyValueObservation?
    private(set) var frameSink: VLCFrameSink?
    /// The current VLC player renders through the sample-buffer layer (PiP capable) instead of its own view.
    private(set) var vlcUsesSampleBuffer = false
    /// Files whose VLC frames never reached the sample-buffer layer: played with VLC's own view instead.
    private static var sampleBufferFailed = Set<URL>()
    /// The PiP controller for the engine in use.
    var activePiP: AVPictureInPictureController? { engine == .av ? pip : (vlcUsesSampleBuffer ? vlcPiP : nil) }
    private var externalCues: [SubtitleCue] = []
    private var externalSubURLForVLC: URL?
    private var request: PlaybackRequest
    private var pendingResume: Double = 0
    private var didResume = false
    private var lastSave = Date.distantPast
    private var sleepTimer: Timer?
    private var aspectPtr: UnsafeMutablePointer<CChar>?
    private var cropPtr: UnsafeMutablePointer<CChar>?
    // Background video handling (see "Background / foreground" below)
    /// VLC video track switched off while the app is in the background (nil = untouched). Track ids can be 0.
    private var vlcHiddenTrack: Int32?
    private var avDetachedForBackground = false
    private var inBackground = false
    private var pipStarting = false
    private var restoreToken = UUID()
    /// UI-test diagnostics ("videoDiag"): engine, whether video is really rendering, frames shown.
    @Published var videoDiag = ""
    private var diagTimer: Timer?
    private var avFramesSeen = 0
    private var shuffleOrder: [Int] = []
    private var closed = false
    private var photoRequest: PHImageRequestID?
    private var loadToken = UUID()
    /// File URL PhotoKit handed back for a Photos asset (lets VLC take over if AVPlayer fails).
    private var photoFileURL: [URL: URL] = [:]
    let settings = AppSettings.shared
    /// After a play/pause tap, engine callbacks that disagree are ignored briefly so the icon never flickers back.
    private var intentUntil = Date.distantPast
    private var intentPlaying = false
    private func engineReports(playing: Bool) {
        if Date() < intentUntil && playing != intentPlaying { return }
        if isPlaying != playing { isPlaying = playing }
    }

    var currentURL: URL? { playlist.indices.contains(index) ? playlist[index] : nil }

    init(request: PlaybackRequest) {
        self.request = request
        super.init()
        if TestSupport.isUITest { TestProbe.playerCreated() }
        playlist = request.urls
        index = min(max(0, request.index), max(0, request.urls.count - 1))
        shuffle = request.shuffle
        repeatAll = request.repeatAll
        rate = Float(settings.defaultSpeed)
        container.aspect = .fit
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: [])
        try? AVAudioSession.sharedInstance().setActive(true)
        setupRemoteCommands()
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(didEnterBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        nc.addObserver(self, selector: #selector(willEnterForeground), name: UIApplication.willEnterForegroundNotification, object: nil)
        nc.addObserver(self, selector: #selector(willEnterForeground), name: UIScene.willEnterForegroundNotification, object: nil)
        nc.addObserver(self, selector: #selector(didBecomeActive), name: UIApplication.didBecomeActiveNotification, object: nil)
        nc.addObserver(self, selector: #selector(didBecomeActive), name: UIScene.didActivateNotification, object: nil)
        if TestSupport.isUITest {
            diagTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.updateDiag() }
        }
        nc.addObserver(self, selector: #selector(audioInterrupted(_:)), name: AVAudioSession.interruptionNotification, object: nil)
        nc.addObserver(self, selector: #selector(mediaDeleted(_:)), name: .vpMediaDeleted, object: nil)
    }

    /// Deleted videos leave Up Next; if the one playing was deleted, playback stops and the player closes.
    @objc private func mediaDeleted(_ n: Notification) {
        guard let urls = n.userInfo?["urls"] as? [URL], !closed else { return }
        let run = { [weak self] in
            guard let self else { return }
            let r = PlayerQueue.removing(urls, from: self.playlist, current: self.index)
            if r.currentRemoved {
                self.close()
                self.currentDeleted = true
                return
            }
            guard r.playlist.count != self.playlist.count else { return }
            self.playlist = r.playlist
            self.index = r.index
        }
        if Thread.isMainThread { run() } else { DispatchQueue.main.async(execute: run) }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        diagTimer?.invalidate()
        removeRemoteTargets()
        if TestSupport.isUITest { TestProbe.playerDestroyed() }
    }

    // MARK: Loading
    func start() { load(index: index) }

    private func chooseEngine(for url: URL) -> EngineKind {
        if let f = request.forceEngine { return f }
        let ext = url.pathExtension.lowercased()
        if !request.cookies.isEmpty || !request.httpHeaders.isEmpty { return .av }
        if ext == "m3u8" { return .av }
        if settings.preferAVForNative && MediaFormats.avNative.contains(ext) { return .av }
        if !url.isFileURL && ext.isEmpty { return .vlc }
        return .vlc
    }

    func load(index i: Int, engineOverride: EngineKind? = nil, keepPosition: Bool = false) {
        guard playlist.indices.contains(i) else { return }
        let keep = keepPosition ? position : 0
        saveProgress()
        teardownEngines()
        index = i
        let url = playlist[i]
        title = request.title ?? LibraryStore.shared.displayName(for: url)
        if request.title != nil && playlist.count > 1 { title = LibraryStore.shared.displayName(for: url) }
        position = 0; duration = PlaybackStore.shared.duration(url) ?? 0
        audioTracks = []; subtitleTracks = []; externalCues = []; externalCueText = nil; externalSubURLForVLC = nil
        abA = nil; abB = nil; errorMessage = nil; isBuffering = true; didResume = false
        container.videoSize = .zero; zoom = 1
        pendingResume = keepPosition ? keep : (settings.resume ? PlaybackStore.shared.position(url) : 0)
        if pendingResume < 3 { pendingResume = 0 }
        loadToken = UUID()
        if url.isPhotoAsset {
            loadPhotoAsset(url, engineOverride: engineOverride)
            updateNowPlaying()
            return
        }
        engine = engineOverride ?? chooseEngine(for: url)
        // auto-load sidecar subtitle with same name
        let sidecar = sidecarSubtitle(for: url)
        if engine == .av { loadAV(url) } else { loadVLC(url) }
        if let s = sidecar { addExternalSubtitle(s, announce: false) }
        updateNowPlaying()
    }

    private func sidecarSubtitle(for url: URL) -> URL? {
        guard url.isFileURL else { return nil }
        let base = url.deletingPathExtension()
        for e in ["srt", "ass", "ssa", "vtt"] {
            let c = base.appendingPathExtension(e)
            if FileManager.default.fileExists(atPath: c.path) { return c }
        }
        return nil
    }

    private func loadVLC(_ url: URL, allowSampleBuffer: Bool = true) {
        container.usingAV = false
        let colorInt = Int(UInt32(settings.subtitleColorHex, radix: 16) ?? 0xFFFFFF)
        let opts = ["--sub-text-scale=\(settings.subtitleScale)", "--freetype-color=\(colorInt)", "--freetype-outline-thickness=4"]
        let p = VLCMediaPlayer(options: opts)
        p.delegate = self
        // Picture in Picture for VLC: route decoded frames into the sample-buffer layer (see VLCPiP.swift).
        var sb = false
        if allowSampleBuffer && settings.vlcPiP && VLCVideoCallbacks.available && !Self.sampleBufferFailed.contains(url) {
            sb = VLCVideoCallbacks.attach(p, to: ensureFrameSink())
        }
        vlcUsesSampleBuffer = sb
        container.usingSampleBuffer = sb
        if sb {
            frameSink?.beginNewPlayer()
            ensureVLCPiP()
        } else {
            p.drawable = container.vlcView
        }
        vlcPiP?.canStartPictureInPictureAutomaticallyFromInline = sb && settings.autoPiP
        pipPossible = sb && (vlcPiP?.isPictureInPicturePossible ?? false)
        let media = VLCMedia(url: url)
        media.addOption(":network-caching=1500")
        p.media = media
        vlc = p
        p.play()
        p.rate = rate
        if sb { watchSampleBufferFrames(p, url: url) }
    }

    private func ensureFrameSink() -> VLCFrameSink {
        if let s = frameSink { return s }
        let s = VLCFrameSink(layer: container.sbLayer)
        s.onFormat = { [weak self] size in
            guard let self, self.vlcUsesSampleBuffer, size.width > 0 else { return }
            self.container.videoSize = size
        }
        frameSink = s
        return s
    }

    private func ensureVLCPiP() {
        guard vlcPiP == nil, AVPictureInPictureController.isPictureInPictureSupported() else { return }
        let src = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: container.sbLayer, playbackDelegate: self)
        let c = AVPictureInPictureController(contentSource: src)
        c.delegate = self
        c.requiresLinearPlayback = false
        vlcPiP = c
        vlcPiPObs = c.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] c, _ in
            DispatchQueue.main.async {
                guard let self, self.engine == .vlc, self.vlcUsesSampleBuffer else { return }
                self.pipPossible = c.isPictureInPicturePossible
            }
        }
    }

    /// If VLC is playing a video track but no frame reached the sample-buffer layer, fall back to VLC's own view
    /// (normal playback, no PiP) for this file instead of leaving a black picture.
    private func watchSampleBufferFrames(_ p: VLCMediaPlayer, url: URL) {
        let token = loadToken
        let start = frameSink?.framesDisplayed ?? 0
        DispatchQueue.main.asyncAfter(deadline: .now() + 7) { [weak self] in
            guard let self, self.loadToken == token, self.vlc === p, !self.closed, !self.inBackground, self.vlcUsesSampleBuffer else { return }
            guard p.isPlaying, p.currentVideoTrackIndex != -1, p.hasVideoOut, (self.frameSink?.framesDisplayed ?? 0) == start else { return }
            Self.sampleBufferFailed.insert(url)
            self.showToast("Picture in Picture isn't available for this video")
            self.load(index: self.index, engineOverride: .vlc, keepPosition: true)
        }
    }

    private func pipPlaybackStateChanged() {
        guard engine == .vlc, vlcUsesSampleBuffer, let c = vlcPiP else { return }
        if Thread.isMainThread { c.invalidatePlaybackState() } else { DispatchQueue.main.async { c.invalidatePlaybackState() } }
    }

    /// Photos library video: played straight from PhotoKit (no copy). iCloud-only videos are
    /// downloaded/streamed by Photos with a progress toast.
    private func loadPhotoAsset(_ url: URL, engineOverride: EngineKind?) {
        if engineOverride == .vlc, let file = photoFileURL[url] { engine = .vlc; loadVLC(file, allowSampleBuffer: false); return }
        engine = .av
        container.usingAV = true
        isBuffering = true
        let token = loadToken
        var lastPct = -1
        photoRequest = PhotosLibrary.shared.requestAVAsset(for: url, progress: { [weak self] p in
            let pct = Int(p * 100)
            guard pct != lastPct else { return }
            lastPct = pct
            DispatchQueue.main.async {
                guard let self, self.loadToken == token, pct < 100 else { return }
                self.toast = "Getting video from iCloud… \(pct)%"
            }
        }, completion: { [weak self] asset, err in
            DispatchQueue.main.async {
                guard let self, self.loadToken == token, !self.closed else { return }
                self.photoRequest = nil
                if self.toast?.hasPrefix("Getting video from iCloud") == true { self.toast = nil }
                guard let asset else {
                    self.isBuffering = false
                    if let err { self.errorMessage = err }
                    return
                }
                if let u = (asset as? AVURLAsset)?.url, u.isFileURL { self.photoFileURL[url] = u }
                self.loadAV(asset: asset)
            }
        })
    }

    private func loadAV(_ url: URL) {
        var options: [String: Any] = [:]
        if !request.cookies.isEmpty { options[AVURLAssetHTTPCookiesKey] = request.cookies }
        if !request.httpHeaders.isEmpty { options["AVURLAssetHTTPHeaderFieldsKey"] = request.httpHeaders }
        loadAV(asset: AVURLAsset(url: url, options: options))
    }

    private func loadAV(asset: AVAsset) {
        container.usingAV = true
        vlcUsesSampleBuffer = false
        vlcPiP?.canStartPictureInPictureAutomaticallyFromInline = false
        if let v = vlcPiP, v.isPictureInPictureActive { v.stopPictureInPicture() }
        // HDR (iPhone HLG / Dolby Vision): AVPlayerLayer shows it natively. With "HDR video" off, a BT.709
        // video composition makes AVFoundation tone-map it to SDR. Decided before the item starts playing.
        let token = loadToken
        let wantHDR = settings.hdrVideo
        Task { [weak self] in
            let isHDR = await HDRVideo.isHDR(asset)
            let comp = (isHDR && !wantHDR) ? await HDRVideo.sdrComposition(for: asset) : nil
            await MainActor.run {
                guard let self, self.loadToken == token, !self.closed else { return }
                self.hdrDiag = isHDR ? (comp != nil ? "sdr" : "hdr") : "none"
                self.startAV(asset: asset, composition: comp, hdrSource: isHDR)
            }
        }
    }

    private func startAV(asset: AVAsset, composition: AVVideoComposition?, hdrSource: Bool) {
        let item = AVPlayerItem(asset: asset)
        if let composition { item.videoComposition = composition }
        item.appliesPerFrameHDRDisplayMetadata = composition == nil
        // No AVPlayerItemVideoOutput in normal use: an attached 8-bit BGRA output made AVFoundation decode
        // iPhone HDR video into SDR BGRA buffers without tone mapping (washed-out, clipped whites). UI tests
        // attach a 10-bit 4:2:0 output (the decoder's own format, no colour conversion) to count frames.
        if TestSupport.isUITest {
            let out = AVPlayerItemVideoOutput(outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                AVVideoAllowWideColorKey: true,
            ])
            item.add(out)
            avOutput = out
        }
        let p = AVPlayer(playerItem: item)
        p.allowsExternalPlayback = true
        // Local files: start/resume instantly instead of waiting to buffer.
        p.automaticallyWaitsToMinimizeStalling = !((asset as? AVURLAsset)?.url.isFileURL ?? true)
        av = p
        // Next/previous from the lock screen while in background: keep it audio-only until the app returns.
        if inBackground && settings.backgroundAudio { avDetachedForBackground = true } else { container.avLayer.player = p }
        avTimeObs = p.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] t in
            self?.avTick(CMTimeGetSeconds(t))
        }
        avKVO.append(item.observe(\.status, options: [.new]) { [weak self] item, _ in
            DispatchQueue.main.async { self?.avStatusChanged(item) }
        })
        avKVO.append(item.observe(\.presentationSize, options: [.new]) { [weak self] item, _ in
            DispatchQueue.main.async { self?.container.videoSize = item.presentationSize }
        })
        avKVO.append(p.observe(\.timeControlStatus, options: [.new]) { [weak self] p, _ in
            DispatchQueue.main.async {
                // waiting-to-play still counts as "playing" for the button (the user asked to play)
                self?.engineReports(playing: p.timeControlStatus != .paused)
                self?.isBuffering = p.timeControlStatus == .waitingToPlayAtSpecifiedRate
                self?.updateNowPlaying()
            }
        })
        NotificationCenter.default.addObserver(self, selector: #selector(avEnded), name: .AVPlayerItemDidPlayToEndTime, object: item)
        setupPiP()
        p.playImmediately(atRate: rate)
    }

    private func avStatusChanged(_ item: AVPlayerItem) {
        switch item.status {
        case .readyToPlay:
            let d = CMTimeGetSeconds(item.duration)
            if d.isFinite && d > 0 { duration = d; if let u = currentURL { PlaybackStore.shared.setDuration(d, for: u) } }
            refreshAVTracks(item)
            if pendingResume > 0 && !didResume {
                didResume = true
                seek(to: pendingResume)
                showToast("Resumed at \(Fmt.time(pendingResume))")
            }
        case .failed:
            let msg = item.error?.localizedDescription ?? "Playback failed"
            // Fall back to VLC for local/remote files AVPlayer can't open
            if let u = currentURL, u.isPhotoAsset, photoFileURL[u] == nil {
                errorMessage = msg // edited/slo-mo compositions have no file VLC could open
            } else if request.cookies.isEmpty, let i = Optional(index) {
                showToast("AVPlayer failed, switching to VLC")
                load(index: i, engineOverride: .vlc)
            } else { errorMessage = msg }
        default: break
        }
    }

    private func refreshAVTracks(_ item: AVPlayerItem) {
        let asset = item.asset
        if let g = asset.mediaSelectionGroup(forMediaCharacteristic: .audible) {
            audioTracks = g.options.enumerated().map { TrackOption(id: Int32($0.offset), name: $0.element.displayName) }
            if let sel = item.currentMediaSelection.selectedMediaOption(in: g), let i = g.options.firstIndex(of: sel) { currentAudio = Int32(i) }
        }
        var subs: [TrackOption] = [TrackOption(id: -1, name: "Off")]
        if let g = asset.mediaSelectionGroup(forMediaCharacteristic: .legible) {
            subs += g.options.enumerated().map { TrackOption(id: Int32($0.offset), name: $0.element.displayName) }
            if let sel = item.currentMediaSelection.selectedMediaOption(in: g), let i = g.options.firstIndex(of: sel) { currentSubtitle = Int32(i) } else { currentSubtitle = -1 }
        }
        if !externalCues.isEmpty { subs.append(TrackOption(id: 9999, name: "External subtitle")) }
        subtitleTracks = subs
    }

    private func avTick(_ t: Double) {
        guard t.isFinite else { return }
        position = t
        if let item = av?.currentItem {
            let d = CMTimeGetSeconds(item.duration)
            if d.isFinite && d > 0 { duration = d }
        }
        tickCommon()
    }

    @objc private func avEnded() { DispatchQueue.main.async { self.handleEnded() } }

    private func tickCommon() {
        if !externalCues.isEmpty && (currentSubtitle == 9999 || engine == .av && currentSubtitle == 9999) {
            externalCueText = SubtitleParser.cue(at: position - subtitleDelay, in: externalCues)
        } else if externalCueText != nil { externalCueText = nil }
        if let a = abA, let b = abB, b > a, position >= b { seek(to: a) }
        if Date().timeIntervalSince(lastSave) > 5 { saveProgress() }
        if Int(position * 4) % 4 == 0 { updateNowPlaying() }
    }

    // MARK: Teardown
    private func teardownEngines() {
        if let r = photoRequest { PhotosLibrary.shared.cancel(r); photoRequest = nil }
        if vlcUsesSampleBuffer { frameSink?.beginNewPlayer() } // drop late frames of the outgoing player
        if let v = vlc { v.delegate = nil; v.stop(); if !vlcUsesSampleBuffer { v.drawable = nil } }
        vlc = nil
        if let o = avTimeObs { av?.removeTimeObserver(o) }
        avTimeObs = nil
        avKVO.forEach { $0.invalidate() }; avKVO = []
        if let item = av?.currentItem { NotificationCenter.default.removeObserver(self, name: .AVPlayerItemDidPlayToEndTime, object: item) }
        av?.pause(); av = nil
        container.avLayer.player = nil
        pip?.delegate = nil; pip = nil; pipPossible = false
        // The VLC PiP window (if open) stays up across playlist items; the AVPlayer one went with its player.
        pipActive = vlcPiP?.isPictureInPictureActive ?? false
        if !pipActive { pipStarting = false }
        avOutput = nil
        vlcHiddenTrack = nil; avDetachedForBackground = false; avFramesSeen = 0
    }

    func close() {
        guard !closed else { return }
        closed = true
        loadToken = UUID()
        saveProgress()
        sleepTimer?.invalidate()
        diagTimer?.invalidate(); diagTimer = nil
        teardownEngines()
        if let v = vlcPiP, v.isPictureInPictureActive { v.stopPictureInPicture() }
        vlcPiPObs?.invalidate(); vlcPiPObs = nil
        vlcPiP?.delegate = nil; vlcPiP = nil
        frameSink?.shutdown()
        if let p = aspectPtr { free(p); aspectPtr = nil }
        if let p = cropPtr { free(p); cropPtr = nil }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        removeRemoteTargets()
    }

    /// Lock-screen / Control Center targets added by THIS controller. Removing only our own matters: opening a
    /// new video creates the new controller before the old screen's close(), and the old `removeTarget(nil)`
    /// wiped the new player's targets too (lock-screen play/pause/next dead after switching videos).
    private var remoteTargets: [(MPRemoteCommand, Any)] = []
    private func removeRemoteTargets() {
        for (cmd, t) in remoteTargets { cmd.removeTarget(t) }
        remoteTargets.removeAll()
    }

    func saveProgress() {
        lastSave = Date()
        guard let u = currentURL, duration > 0 || position > 0 else { return }
        PlaybackStore.shared.save(position: position, duration: duration, for: u)
    }

    // MARK: Transport
    func togglePlay() { isPlaying ? pause() : play() }
    /// Instant: the icon flips first, then the engine is told directly on the main thread (no stop, no re-load).
    func play() {
        intentPlaying = true; intentUntil = Date().addingTimeInterval(0.8)
        isPlaying = true
        // Never resume into an audio-only state: rebind the picture first if it was parked for background.
        if !inBackground && (avDetachedForBackground || vlcHiddenTrack != nil || (engine == .av && av != nil && container.avLayer.player == nil && !pipActive)) {
            restoreVideoAfterBackground(force: true)
        }
        if engine == .av { av?.playImmediately(atRate: rate) }
        else if let v = vlc { v.play(); if v.rate != rate { v.rate = rate } }
        updateNowPlaying()
    }
    func pause() {
        intentPlaying = false; intentUntil = Date().addingTimeInterval(0.8)
        isPlaying = false
        if engine == .av { av?.pause() } else { vlc?.pause() }
        updateNowPlaying()
        // writing progress touches UserDefaults; do it after the tap is handled
        DispatchQueue.main.async { [weak self] in self?.saveProgress() }
    }
    func seek(to t: Double) {
        let target = max(0, duration > 0 ? min(t, duration - 0.5) : t)
        if engine == .av {
            av?.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        } else if let v = vlc {
            if duration > 0, v.isSeekable { v.position = Float(target / duration) } else { v.time = VLCTime(int: Int32(target * 1000)) }
        }
        position = target
        updateNowPlaying()
        pipPlaybackStateChanged()
    }
    func skip(_ s: Double) { seek(to: position + s) }
    func setRate(_ r: Float) {
        rate = r
        if engine == .av { if isPlaying { av?.rate = r } } else { vlc?.rate = r }
        updateNowPlaying()
    }

    func next() {
        guard !playlist.isEmpty else { return }
        if shuffle && playlist.count > 1 {
            var n = Int.random(in: 0..<playlist.count)
            while n == index { n = Int.random(in: 0..<playlist.count) }
            load(index: n)
        } else if index + 1 < playlist.count { load(index: index + 1) }
        else if repeatAll { load(index: 0) }
    }
    func previous() {
        if position > 5 { seek(to: 0); return }
        if index > 0 { load(index: index - 1) } else if repeatAll { load(index: playlist.count - 1) }
    }
    var hasNext: Bool { index + 1 < playlist.count || (repeatAll && playlist.count > 1) || (shuffle && playlist.count > 1) }
    var hasPrevious: Bool { index > 0 || repeatAll }

    private func handleEnded() {
        if sleep == .endOfVideo { pause(); sleep = .off; showToast("Sleep timer: stopped"); return }
        if loopOne { load(index: index); return }
        if let u = currentURL { PlaybackStore.shared.save(position: duration, duration: duration, for: u) }
        if settings.autoNext && hasNext { next() } else { isPlaying = false }
    }

    // MARK: A-B, sleep
    func markAB() {
        if abA == nil { abA = position; showToast("A set at \(Fmt.time(position))") }
        else if abB == nil { if position > (abA ?? 0) + 0.5 { abB = position; showToast("Repeating A–B") } }
        else { abA = nil; abB = nil; showToast("A–B repeat off") }
    }
    func setSleep(_ m: SleepMode) {
        sleep = m
        sleepTimer?.invalidate(); sleepFireDate = nil
        if case .minutes(let mins) = m {
            let fire = Date().addingTimeInterval(Double(mins * 60))
            sleepFireDate = fire
            sleepTimer = Timer.scheduledTimer(withTimeInterval: Double(mins * 60), repeats: false) { [weak self] _ in
                self?.pause(); self?.sleep = .off; self?.sleepFireDate = nil; self?.showToast("Sleep timer: paused")
            }
        }
        switch m {
        case .off: showToast("Sleep timer off")
        case .minutes(let x): showToast("Sleep in \(x) min")
        case .endOfVideo: showToast("Stop at end of video")
        }
    }

    // MARK: Tracks
    func selectAudio(_ id: Int32) {
        currentAudio = id
        if engine == .av, let item = av?.currentItem, let g = item.asset.mediaSelectionGroup(forMediaCharacteristic: .audible), g.options.indices.contains(Int(id)) {
            item.select(g.options[Int(id)], in: g)
        } else { vlc?.currentAudioTrackIndex = id }
    }
    func selectSubtitle(_ id: Int32) {
        currentSubtitle = id
        if engine == .av, let item = av?.currentItem, let g = item.asset.mediaSelectionGroup(forMediaCharacteristic: .legible) {
            if id >= 0 && id != 9999 && g.options.indices.contains(Int(id)) { item.select(g.options[Int(id)], in: g) } else { item.select(nil, in: g) }
        } else if engine == .vlc { vlc?.currentVideoSubTitleIndex = id }
        if id != 9999 { externalCueText = nil }
    }
    func addExternalSubtitle(_ url: URL, announce: Bool = true) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        // keep a local copy so VLC can read it
        var local = url
        if !url.path.hasPrefix(Paths.documents.path) {
            let dir = Paths.ensure(Paths.caches.deletingLastPathComponent().appendingPathComponent("subs", isDirectory: true))
            let dest = dir.appendingPathComponent(url.lastPathComponent)
            try? FileManager.default.removeItem(at: dest)
            if (try? FileManager.default.copyItem(at: url, to: dest)) != nil { local = dest }
        }
        if engine == .vlc, let v = vlc {
            v.addPlaybackSlave(local, type: .subtitle, enforce: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.refreshVLCTracks() }
        } else {
            externalCues = SubtitleParser.parse(url: local)
            if !subtitleTracks.contains(where: { $0.id == 9999 }) { subtitleTracks.append(TrackOption(id: 9999, name: "External: \(url.lastPathComponent)")) }
            currentSubtitle = 9999
            if let item = av?.currentItem, let g = item.asset.mediaSelectionGroup(forMediaCharacteristic: .legible) { item.select(nil, in: g) }
        }
        if announce { showToast("Subtitle loaded") }
    }
    private func refreshVLCTracks() {
        guard let v = vlc else { return }
        let an = (v.audioTrackNames as? [String]) ?? []
        let ai = (v.audioTrackIndexes as? [NSNumber]) ?? []
        audioTracks = zip(ai, an).map { TrackOption(id: $0.int32Value, name: $1) }
        currentAudio = v.currentAudioTrackIndex
        let sn = (v.videoSubTitlesNames as? [String]) ?? []
        let si = (v.videoSubTitlesIndexes as? [NSNumber]) ?? []
        subtitleTracks = zip(si, sn).map { TrackOption(id: $0.int32Value, name: $1) }
        currentSubtitle = v.currentVideoSubTitleIndex
    }
    private func applyDelays() {
        guard engine == .vlc, let v = vlc else { return }
        v.currentVideoSubTitleDelay = Int(subtitleDelay * 1_000_000)
        v.currentAudioPlaybackDelay = Int(audioDelay * 1_000_000)
    }

    private func applyVLCAspect() {
        guard let v = vlc else { return }
        if let p = aspectPtr { v.videoAspectRatio = nil; free(p); aspectPtr = nil }
        if let p = cropPtr { v.videoCropGeometry = nil; free(p); cropPtr = nil }
        // Sample-buffer rendering: the container sizes the layer for every aspect mode itself.
        if vlcUsesSampleBuffer { return }
        let b = container.bounds.size
        switch aspect {
        case .fit: break
        case .fill:
            if b.width > 0 && b.height > 0 { cropPtr = strdup("\(Int(b.width)):\(Int(b.height))"); v.videoCropGeometry = cropPtr }
        case .stretch:
            if b.width > 0 && b.height > 0 { aspectPtr = strdup("\(Int(b.width)):\(Int(b.height))"); v.videoAspectRatio = aspectPtr }
        case .r169: aspectPtr = strdup("16:9"); v.videoAspectRatio = aspectPtr
        case .r43: aspectPtr = strdup("4:3"); v.videoAspectRatio = aspectPtr
        }
    }
    func containerResized() {
        container.setNeedsLayout(); container.layoutIfNeeded()
        if aspect == .fill || aspect == .stretch { applyVLCAspect() }
        // VLC only redraws on a new frame: when paused, re-show the current frame at the new size.
        if engine == .vlc, !vlcUsesSampleBuffer, let v = vlc, !isPlaying, v.state == .paused, v.isSeekable {
            let t = v.time
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                guard let self, self.vlc === v, !self.isPlaying else { return }
                v.time = t
            }
        }
    }

    func switchEngine() {
        load(index: index, engineOverride: engine == .av ? .vlc : .av, keepPosition: true)
        showToast("Engine: \(engine.rawValue)")
    }

    // MARK: Screenshot
    func screenshot() {
        let save: (UIImage) -> Void = { img in
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                guard status == .authorized || status == .limited else {
                    DispatchQueue.main.async { self.showToast("Allow Photos access to save screenshots") }; return
                }
                PHPhotoLibrary.shared().performChanges({ PHAssetChangeRequest.creationRequestForAsset(from: img) }) { ok, _ in
                    DispatchQueue.main.async { self.showToast(ok ? "Screenshot saved to Photos" : "Could not save screenshot") }
                }
            }
        }
        if engine == .av {
            guard let out = avOutput, let item = av?.currentItem else { return }
            let t = item.currentTime()
            if let pb = out.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil) {
                let ci = CIImage(cvPixelBuffer: pb)
                if let cg = CIContext().createCGImage(ci, from: ci.extent) { save(UIImage(cgImage: cg)); return }
            }
            do {
                let gen = AVAssetImageGenerator(asset: item.asset)
                gen.appliesPreferredTrackTransform = true
                gen.requestedTimeToleranceBefore = .zero; gen.requestedTimeToleranceAfter = .zero
                if let cg = try? gen.copyCGImage(at: t, actualTime: nil) { save(UIImage(cgImage: cg)) }
            }
        } else if vlcUsesSampleBuffer, let img = frameSink?.snapshot() {
            save(img)
        } else if let v = vlc {
            let path = NSTemporaryDirectory() + "snap-\(UUID().uuidString).png"
            v.saveVideoSnapshot(at: path, withWidth: 0, andHeight: 0)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                if let img = UIImage(contentsOfFile: path) { save(img); try? FileManager.default.removeItem(atPath: path) }
                else { self.showToast("Screenshot failed") }
            }
        }
    }

    // MARK: PiP
    private func setupPiP() {
        guard AVPictureInPictureController.isPictureInPictureSupported() else { return }
        let c = AVPictureInPictureController(playerLayer: container.avLayer)
        c?.delegate = self
        c?.canStartPictureInPictureAutomaticallyFromInline = settings.autoPiP
        c?.requiresLinearPlayback = false
        pip = c
        if let c { avKVO.append(c.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] c, _ in
            DispatchQueue.main.async { self?.pipPossible = c.isPictureInPicturePossible }
        }) }
    }
    func togglePiP() {
        if engine == .vlc && !vlcUsesSampleBuffer {
            // VLC is drawing into its own view (PiP rendering off or not supported for this file).
            if let u = currentURL, MediaFormats.avNative.contains(u.pathExtension.lowercased()) {
                showToast("Switching to AVPlayer for Picture in Picture")
                load(index: index, engineOverride: .av, keepPosition: true)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.pip?.startPictureInPicture() }
            } else if !settings.vlcPiP {
                showToast("Turn on \"Picture in Picture for MKV (VLC)\" in Settings")
            } else {
                showToast("Picture in Picture isn't available for this video")
            }
            return
        }
        guard let p = activePiP else { showToast("Picture in Picture isn't supported here"); return }
        if p.isPictureInPictureActive { p.stopPictureInPicture(); return }
        guard p.isPictureInPicturePossible else { showToast("Picture in Picture isn't ready yet. Try again in a moment."); return }
        p.startPictureInPicture()
    }

    // MARK: Background / foreground
    // Going to the home screen with "Keep playing audio in background" on:
    //  - AVPlayer: the player is detached from its layer (Apple's way to keep audio going), unless PiP is
    //    starting/active. It is re-bound on return and the frame is refreshed so the picture is never frozen.
    //  - VLC: the video track is switched off (no rendering in background) and switched back on with the
    //    drawable re-assigned on return, which builds a fresh video output. A watchdog checks that VLC really
    //    has a video output again and, as a last resort, reloads the file at the same time.
    @objc private func didEnterBackground() {
        if Thread.isMainThread { enterBackground() } else { DispatchQueue.main.async { [weak self] in self?.enterBackground() } }
    }
    private var pipOn: Bool { pipActive || pipStarting || (activePiP?.isPictureInPictureActive ?? false) }

    private func enterBackground() {
        guard !closed, !inBackground else { return }
        inBackground = true
        let token = UUID()
        restoreToken = token
        saveProgress()
        if pipOn { return } // the floating window keeps the picture
        // Auto Picture in Picture may still be starting (iOS can report it just after the app went to the
        // background). Give it a moment before parking the video for audio-only background play.
        let wasPlaying = isPlaying
        if let p = activePiP, wasPlaying, p.canStartPictureInPictureAutomaticallyFromInline, p.isPictureInPicturePossible {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self, !self.closed, self.inBackground, self.restoreToken == token, !self.pipOn else { return }
                self.parkVideoForBackground(resume: wasPlaying)
            }
        } else {
            parkVideoForBackground(resume: false)
        }
    }

    /// No picture is visible (background without PiP): keep audio only, or pause if background audio is off.
    private func parkVideoForBackground(resume: Bool) {
        guard !closed else { return }
        if !settings.backgroundAudio { pause(); return }
        if engine == .av, let p = av {
            container.avLayer.player = nil; avDetachedForBackground = true
            // iOS pauses a player whose video was on screen when the app left; carry on as audio.
            if resume && p.timeControlStatus == .paused { p.playImmediately(atRate: rate) }
        }
        if engine == .vlc, let v = vlc, vlcHiddenTrack == nil {
            let cur = v.currentVideoTrackIndex
            if cur != -1 { vlcHiddenTrack = cur; v.currentVideoTrackIndex = -1 }
        }
    }
    @objc private func willEnterForeground() {
        DispatchQueue.main.async { [weak self] in self?.restoreVideoAfterBackground() }
    }
    @objc private func didBecomeActive() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.closed else { return }
            self.restoreVideoAfterBackground()
            // Back in the app: bring a floating PiP video back inline (like YouTube), otherwise the inline area stays black.
            if let p = self.activePiP, p.isPictureInPictureActive, UIApplication.shared.applicationState == .active {
                p.stopPictureInPicture()
            }
        }
    }

    /// Idempotent; safe to call from every foreground/active notification and from play().
    func restoreVideoAfterBackground(force: Bool = false) {
        guard !closed else { return }
        let wasBackground = inBackground
        inBackground = false
        guard wasBackground || force || avDetachedForBackground || vlcHiddenTrack != nil else { return }
        let token = UUID(); restoreToken = token
        if engine == .av { restoreAVVideo(token: token) } else { restoreVLCVideo(token: token) }
    }

    private func restoreAVVideo(token: UUID) {
        guard let p = av else { avDetachedForBackground = false; return }
        container.usingAV = true
        if container.avLayer.superlayer !== container.layer { container.layer.addSublayer(container.avLayer) }
        if let item = p.currentItem {
            for t in item.tracks where t.assetTrack?.mediaType == .video && !t.isEnabled { t.isEnabled = true }
        }
        if container.avLayer.player !== p && !pipActive { container.avLayer.player = p }
        avDetachedForBackground = false
        container.setNeedsLayout(); container.layoutIfNeeded()
        // Make sure a fresh frame reaches the layer: paused -> show the current frame now; playing -> if the
        // layer has not shown a frame shortly after re-binding (frozen/black), re-seek in place.
        let isLocal = ((p.currentItem?.asset as? AVURLAsset)?.url.isFileURL ?? true)
        if p.timeControlStatus == .paused { refreshAVFrame(p) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.restoreToken == token, self.av === p, !self.inBackground, !self.pipActive else { return }
            if self.container.avLayer.player !== p { self.container.avLayer.player = p }
            if !self.container.avLayer.isReadyForDisplay || (isLocal && p.timeControlStatus == .playing) { self.refreshAVFrame(p) }
        }
    }
    private func refreshAVFrame(_ p: AVPlayer) {
        guard let item = p.currentItem, item.status == .readyToPlay else { return }
        p.seek(to: item.currentTime(), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func restoreVLCVideo(token: UUID) {
        guard let v = vlc else { vlcHiddenTrack = nil; return }
        let sb = vlcUsesSampleBuffer
        container.usingAV = false
        container.usingSampleBuffer = sb
        container.setNeedsLayout(); container.layoutIfNeeded()
        if sb { frameSink?.recoverIfNeeded() }
        else if (v.drawable as? UIView) !== container.vlcView { v.drawable = container.vlcView }
        let tracks = ((v.videoTrackIndexes as? [NSNumber]) ?? []).map { $0.int32Value }.filter { $0 != -1 }
        let wanted: Int32? = vlcHiddenTrack ?? (v.currentVideoTrackIndex == -1 ? tracks.first : nil)
        vlcHiddenTrack = nil
        if let t = wanted { v.currentVideoTrackIndex = t }
        if v.state == .paused { nudgeVLCFrame(v) }
        // Watchdog: the video output must come back. Re-toggle the track once, then reload at the same time.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self, self.restoreToken == token, self.vlc === v, !self.inBackground else { return }
            guard !tracks.isEmpty, !v.hasVideoOut, v.state == .playing || v.state == .paused || v.state == .buffering else { return }
            let t = wanted ?? tracks[0]
            if !sb, (v.drawable as? UIView) !== self.container.vlcView { v.drawable = self.container.vlcView }
            v.currentVideoTrackIndex = -1
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                guard self.restoreToken == token, self.vlc === v else { return }
                v.currentVideoTrackIndex = t
                if v.state == .paused { self.nudgeVLCFrame(v) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                guard self.restoreToken == token, self.vlc === v, !self.inBackground, !v.hasVideoOut else { return }
                let wasPlaying = self.isPlaying
                self.load(index: self.index, engineOverride: .vlc, keepPosition: true)
                if !wasPlaying { DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { self.pause() } }
            }
        }
    }
    private func nudgeVLCFrame(_ v: VLCMediaPlayer) {
        guard v.isSeekable else { return }
        let t = v.time
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, self.vlc === v, v.state == .paused else { return }
            v.time = t
        }
    }

    /// Shared tail of the UI-test readout: auto-PiP armed, speed, playing, PiP active, queue position.
    private var extraDiag: String {
        let auto = activePiP?.canStartPictureInPictureAutomaticallyFromInline == true ? 1 : 0
        return ";pipsup=\(AVPictureInPictureController.isPictureInPictureSupported() ? 1 : 0);autopip=\(auto);rate=\(String(format: "%g", rate));playing=\(isPlaying ? 1 : 0);pipon=\(pipActive ? 1 : 0);idx=\(index);dur=\(Int(duration))"
    }
    private func updateDiag() {
        guard !closed else { return }
        let state = UIApplication.shared.applicationState == .active ? "active" : (UIApplication.shared.applicationState == .background ? "bg" : "inactive")
        if engine == .av {
            if let out = avOutput, let item = av?.currentItem {
                let t = item.currentTime()
                if out.hasNewPixelBuffer(forItemTime: t), out.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil) != nil { avFramesSeen += 1 }
            }
            let attached = av != nil && container.avLayer.player === av
            let ok = attached && container.avLayer.isReadyForDisplay && !container.avLayer.isHidden
            videoDiag = "engine=av;app=\(state);video=\(ok ? "ok" : "off");frames=\(avFramesSeen);pos=\(Int(position * 10));hdr=\(hdrDiag)" + extraDiag
        } else if let v = vlc {
            let sb = vlcUsesSampleBuffer
            let drawableOK = sb || (v.drawable as? UIView) === container.vlcView
            let frames = sb ? (frameSink?.framesDisplayed ?? 0) : Int(v.media?.statistics.displayedPictures ?? 0)
            let ok = v.hasVideoOut && drawableOK && v.currentVideoTrackIndex != -1 && (!sb || frames > 0)
            videoDiag = "engine=vlc;render=\(sb ? "sb" : "view");app=\(state);video=\(ok ? "ok" : "off");frames=\(frames);pos=\(Int(position * 10));pip=\(pipPossible ? 1 : 0)" + extraDiag
        } else { videoDiag = "engine=none" }
    }

    @objc private func audioInterrupted(_ n: Notification) {
        guard let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt, let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        if type == .began { DispatchQueue.main.async { self.pause() } }
    }

    // MARK: Now playing / remote
    private func setupRemoteCommands() {
        let cc = MPRemoteCommandCenter.shared()
        func add(_ cmd: MPRemoteCommand, _ h: @escaping (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus) {
            remoteTargets.append((cmd, cmd.addTarget(handler: h)))
        }
        add(cc.playCommand) { [weak self] _ in self?.play(); return .success }
        add(cc.pauseCommand) { [weak self] _ in self?.pause(); return .success }
        add(cc.togglePlayPauseCommand) { [weak self] _ in self?.togglePlay(); return .success }
        add(cc.nextTrackCommand) { [weak self] _ in self?.next(); return .success }
        add(cc.previousTrackCommand) { [weak self] _ in self?.previous(); return .success }
        // Next/previous track on lock screen & Control Center (skip buttons would replace them there).
        cc.nextTrackCommand.isEnabled = true
        cc.previousTrackCommand.isEnabled = true
        cc.skipForwardCommand.isEnabled = false
        cc.skipBackwardCommand.isEnabled = false
        cc.skipForwardCommand.preferredIntervals = [NSNumber(value: settings.seekStep)]
        cc.skipBackwardCommand.preferredIntervals = [NSNumber(value: settings.seekStep)]
        add(cc.skipForwardCommand) { [weak self] _ in self?.skip(Double(self?.settings.seekStep ?? 10)); return .success }
        add(cc.skipBackwardCommand) { [weak self] _ in self?.skip(-Double(self?.settings.seekStep ?? 10)); return .success }
        add(cc.changePlaybackPositionCommand) { [weak self] e in
            if let e = e as? MPChangePlaybackPositionCommandEvent { self?.seek(to: e.positionTime) }
            return .success
        }
    }
    func updateNowPlaying() {
        guard !closed else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(rate) : 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue
        ]
        if let u = currentURL, let img = Thumbnails.shared.cached(u) {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    func showToast(_ s: String) {
        toast = s
        // (UI tests on a slow simulator get longer to read it.)
        DispatchQueue.main.asyncAfter(deadline: .now() + (TestSupport.isUITest ? 8 : 2)) { [weak self] in if self?.toast == s { self?.toast = nil } }
    }
}

// MARK: VLC delegate
extension PlayerController: VLCMediaPlayerDelegate {
    func mediaPlayerStateChanged(_ aNotification: Notification) {
        guard let v = vlc else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.vlc === v else { return }
            switch v.state {
            case .playing:
                self.engineReports(playing: true); self.isBuffering = false
                self.refreshVLCTracks()
                let size = v.videoSize
                if size.width > 0 { self.container.videoSize = size }
                if let len = v.media?.length.intValue, len > 0 { self.duration = Double(len) / 1000 }
                if self.pendingResume > 0 && !self.didResume {
                    self.didResume = true
                    let t = self.pendingResume
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.seek(to: t); self.showToast("Resumed at \(Fmt.time(t))") }
                }
                self.applyDelays(); self.applyVLCAspect()
                if v.rate != self.rate { v.rate = self.rate }
            case .paused: self.engineReports(playing: false); self.isBuffering = false
            // VLCKit 3.x can report .buffering while it is actually playing: trust isPlaying.
            case .buffering: if v.isPlaying { self.engineReports(playing: true); self.isBuffering = false } else { self.isBuffering = true }
            case .opening: self.isBuffering = true
            case .esAdded: self.refreshVLCTracks()
            case .ended: self.isPlaying = false; self.handleEnded()
            case .stopped:
                self.isPlaying = false
                if self.duration > 0 && self.position >= self.duration - 2 { self.handleEnded() }
            case .error: self.isPlaying = false; self.errorMessage = "This file could not be played."
            @unknown default: break
            }
            self.updateNowPlaying()
        }
    }
    func mediaPlayerTimeChanged(_ aNotification: Notification) {
        guard let v = vlc else { return }
        let t = Double(v.time.intValue) / 1000
        DispatchQueue.main.async { [weak self] in
            guard let self, self.vlc === v else { return }
            self.position = t
            if self.isBuffering { self.isBuffering = false }
            // Time is moving: VLC is playing even if its .playing state event was missed (keeps the play icon
            // and the PiP window's play/pause in sync).
            if v.isPlaying && !self.isPlaying { self.engineReports(playing: true) }
            if self.pendingResume > 0 && !self.didResume && t > 0 {
                self.didResume = true
                let r = self.pendingResume
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.seek(to: r); self.showToast("Resumed at \(Fmt.time(r))") }
            }
            if self.duration <= 0, let len = v.media?.length.intValue, len > 0 { self.duration = Double(len) / 1000 }
            if self.container.videoSize == .zero { let s = v.videoSize; if s.width > 0 { self.container.videoSize = s } }
            self.tickCommon()
        }
    }
}

// MARK: PiP delegate
extension PlayerController: AVPictureInPictureControllerDelegate {
    func pictureInPictureControllerWillStartPictureInPicture(_ c: AVPictureInPictureController) {
        pipStarting = true
        // VLC: if the video was already parked for the background, switch it back on for the floating window.
        if c === vlcPiP, let v = vlc, let t = vlcHiddenTrack {
            vlcHiddenTrack = nil
            v.currentVideoTrackIndex = t
        }
        if c === pip, let p = av, container.avLayer.player !== p { container.avLayer.player = p; avDetachedForBackground = false }
    }
    func pictureInPictureControllerDidStartPictureInPicture(_ c: AVPictureInPictureController) { pipStarting = false; pipActive = true }
    func pictureInPictureController(_ c: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        pipStarting = false; pipActive = false
        print("PiP failed to start:", error)
        // Auto-PiP failed while leaving the app: fall back to background audio as usual.
        if inBackground { parkVideoForBackground(resume: isPlaying) }
        else { showToast("Picture in Picture could not start") }
    }
    func pictureInPictureControllerDidStopPictureInPicture(_ c: AVPictureInPictureController) {
        pipStarting = false; pipActive = false
        if inBackground {
            // PiP closed while the app is away: keep audio going like a normal background play.
            parkVideoForBackground(resume: false)
        } else {
            restoreVideoAfterBackground(force: true)
        }
    }
    func pictureInPictureController(_ c: AVPictureInPictureController, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) { completionHandler(true) }
}

// MARK: VLC Picture in Picture playback controls (sample-buffer content source)
extension PlayerController: AVPictureInPictureSampleBufferPlaybackDelegate {
    func pictureInPictureController(_ c: AVPictureInPictureController, setPlaying playing: Bool) { pipSetPlaying(playing) }
    func pictureInPictureControllerTimeRangeForPlayback(_ c: AVPictureInPictureController) -> CMTimeRange { pipTimeRange() }
    func pictureInPictureControllerIsPlaybackPaused(_ c: AVPictureInPictureController) -> Bool { pipIsPaused }
    func pictureInPictureController(_ c: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}
    func pictureInPictureController(_ c: AVPictureInPictureController, skipByInterval skipInterval: CMTime, completion completionHandler: @escaping () -> Void) {
        pipSkip(skipInterval)
        completionHandler()
    }

    // The PiP window's play/pause, progress and ±skip buttons drive the VLC player through these.
    func pipSetPlaying(_ playing: Bool) { playing ? play() : pause() }
    var pipIsPaused: Bool { !isPlaying }
    func pipTimeRange() -> CMTimeRange { Self.pipTimeRange(position: position, duration: duration) }
    func pipSkip(_ interval: CMTime) {
        let s = CMTimeGetSeconds(interval)
        if s.isFinite { skip(s) }
    }
    func pictureInPictureControllerShouldProhibitBackgroundAudioPlayback(_ c: AVPictureInPictureController) -> Bool { false }

    /// The sample-buffer layer has no timebase (frames are shown immediately), so the range is in host time:
    /// it started `position` seconds ago and lasts `duration`. Unknown length (streams) = open-ended.
    static func pipTimeRange(position: Double, duration: Double, now: CMTime = CMClockGetTime(CMClockGetHostTimeClock())) -> CMTimeRange {
        guard duration > 0, duration.isFinite else { return CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity) }
        let start = CMTimeSubtract(now, CMTime(seconds: max(0, position), preferredTimescale: 1000))
        return CMTimeRange(start: start, duration: CMTime(seconds: duration, preferredTimescale: 1000))
    }
}

/// Up Next bookkeeping when videos are deleted (unit-tested).
enum PlayerQueue {
    static func removing(_ urls: [URL], from playlist: [URL], current: Int) -> (playlist: [URL], index: Int, currentRemoved: Bool) {
        let keys = Set(urls.map(PlaybackStore.key))
        let currentRemoved = playlist.indices.contains(current) && keys.contains(PlaybackStore.key(playlist[current]))
        let before = playlist.prefix(max(0, min(current, playlist.count))).filter { keys.contains(PlaybackStore.key($0)) }.count
        let kept = playlist.filter { !keys.contains(PlaybackStore.key($0)) }
        let idx = kept.isEmpty ? 0 : min(max(0, current - before), kept.count - 1)
        return (kept, idx, currentRemoved)
    }
}

/// HDR handling for the AVPlayer path.
enum HDRVideo {
    /// True for HLG / PQ / Dolby Vision video tracks (iPhone camera videos are HLG or Dolby Vision 8.4).
    static func isHDR(_ asset: AVAsset) async -> Bool {
        guard let tracks = try? await asset.loadTracks(withMediaCharacteristic: .containsHDRVideo) else { return false }
        return !tracks.isEmpty
    }
    /// A composition with BT.709 colour properties: AVFoundation tone-maps HDR to SDR for it
    /// (the documented way; never a BGRA conversion without colour handling).
    static func sdrComposition(for asset: AVAsset) async -> AVVideoComposition? {
        guard let c = try? await AVMutableVideoComposition.videoComposition(withPropertiesOf: asset) else { return nil }
        c.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        c.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        c.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        return c
    }
}
