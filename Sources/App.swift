import SwiftUI
import AVFoundation

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        TestSupport.prepareIfNeeded()
        _ = DownloadManager.shared
        Orientation.startObserving()
        return true
    }
    /// Normally portrait + landscape; while the player forces fullscreen (or just left it) the mask is locked.
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask { Orientation.lock }
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        DownloadManager.backgroundCompletion = completionHandler
    }
}

final class PlayerPresenter: ObservableObject {
    @Published var request: PlaybackRequest?
    @Published var minimized = false
    func present(_ r: PlaybackRequest) {
        request = r
        minimized = false
    }
    func play(_ urls: [URL], index: Int, shuffle: Bool = false, repeatAll: Bool = false, title: String? = nil) {
        guard !urls.isEmpty else { return }
        var r = PlaybackRequest(urls: urls, index: index, title: title)
        r.shuffle = shuffle; r.repeatAll = repeatAll
        present(r)
    }
    func close() { withAnimation(.easeInOut(duration: 0.2)) { request = nil; minimized = false } }
}

/// Seeds sample media when launched by UI tests (`-uitest`).
enum TestSupport {
    static var isUITest: Bool { ProcessInfo.processInfo.arguments.contains("-uitest") }
    static var isUnitTest: Bool { ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil }
    static func prepareIfNeeded() {
        guard isUITest else { return }
        let fm = FileManager.default
        if ProcessInfo.processInfo.arguments.contains("-reset") {
            for name in (try? fm.contentsOfDirectory(atPath: Paths.documents.path)) ?? [] {
                try? fm.removeItem(at: Paths.documents.appendingPathComponent(name))
            }
            if let d = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: d) }
        }
        let samples = Paths.ensure(Paths.documents.appendingPathComponent("Samples", isDirectory: true))
        for (n, e) in [("sample", "mp4"), ("sample2", "mp4"), ("sample", "mkv")] {
            if let src = Bundle.main.url(forResource: n, withExtension: e) {
                let dst = samples.appendingPathComponent("\(n).\(e)")
                if !fm.fileExists(atPath: dst.path) { try? fm.copyItem(at: src, to: dst) }
            }
        }
        _ = Paths.terabox; _ = Paths.downloads
        if ProcessInfo.processInfo.arguments.contains("-bgSeed") {
            // 45 s clips for the background → foreground video test (the 6 s samples end too soon).
            let bg = Paths.ensure(Paths.documents.appendingPathComponent("BGTest", isDirectory: true))
            for e in ["mp4", "mkv"] {
                if let src = Bundle.main.url(forResource: "bgtest", withExtension: e) {
                    let dst = bg.appendingPathComponent("bgtest.\(e)")
                    if !fm.fileExists(atPath: dst.path) { try? fm.copyItem(at: src, to: dst) }
                }
            }
        }
        if ProcessInfo.processInfo.arguments.contains("-hdrSeed") {
            // 10-bit HEVC HLG (BT.2020 / ARIB STD-B67) clip, like an iPhone camera video.
            let hdr = Paths.ensure(Paths.documents.appendingPathComponent("HDRTest", isDirectory: true))
            if let src = Bundle.main.url(forResource: "hlg", withExtension: "mov") {
                let dst = hdr.appendingPathComponent("hlg.mov")
                if !fm.fileExists(atPath: dst.path) { try? fm.copyItem(at: src, to: dst) }
            }
        }
        if ProcessInfo.processInfo.arguments.contains("-longSeed") {
            // 1 h 49 m 19 s MOV (tiny 1 fps picture) with saved progress at 39:33, like the long video Lakhi
            // resumed when every button stopped responding.
            let long = Paths.ensure(Paths.documents.appendingPathComponent("LongTest", isDirectory: true))
            if let src = Bundle.main.url(forResource: "long", withExtension: "mov") {
                let dst = long.appendingPathComponent("long.mov")
                if !fm.fileExists(atPath: dst.path) { try? fm.copyItem(at: src, to: dst) }
                PlaybackStore.shared.save(position: 2373, duration: 6559, for: dst)
            }
        }
        if ProcessInfo.processInfo.arguments.contains("-auditSeed") {
            // Mixed portrait / landscape / audio / UUID-named media for the layout-audit screenshots.
            let audit = Paths.ensure(Paths.documents.appendingPathComponent("Audit Mix", isDirectory: true))
            let files: [(String, String, String)] = [("portrait", "mp4", "portrait.mp4"), ("landscape_wide", "mp4", "landscape_wide.mp4"),
                                                      ("song", "mp3", "song.mp3"), ("portrait", "mp4", "0B0F4E90-02C1-4C5B-9A1E-3D2F1A2B3C4D.mp4"),
                                                      ("sample", "mkv", "A very long downloaded file name AQOV_haHVtXk9 1080p WEB-DL x264 episode 01.mkv")]
            for (n, e, dst) in files {
                if let src = Bundle.main.url(forResource: n, withExtension: e) {
                    let d = audit.appendingPathComponent(dst)
                    if !fm.fileExists(atPath: d.path) { try? fm.copyItem(at: src, to: d) }
                }
            }
            let code = Paths.ensure(audit.appendingPathComponent("code-starter", isDirectory: true))
            try? "x".write(to: code.appendingPathComponent("main.swift"), atomically: true, encoding: .utf8)
            let lib = LibraryStore.shared
            if !lib.playlists.contains(where: { $0.name == "Audit Mix" }) {
                lib.createPlaylist("Audit Mix", with: ["portrait.mp4", "landscape_wide.mp4", "song.mp3"].map { audit.appendingPathComponent($0) })
            }
        }
        if ProcessInfo.processInfo.arguments.contains("-flowSeed") {
            // Player flow tests: two 45 s MP4s, a 45 s MKV and a long MOV, named so a Name sort gives a fixed queue.
            let flow = Paths.ensure(Paths.documents.appendingPathComponent("Flow", isDirectory: true))
            for (n, e, dst) in [("bgtest", "mp4", "a_clip.mp4"), ("bgtest", "mp4", "b_clip.mp4"), ("bgtest", "mkv", "c_clip.mkv"), ("long", "mov", "d_clip.mov")] {
                if let src = Bundle.main.url(forResource: n, withExtension: e) {
                    let d = flow.appendingPathComponent(dst)
                    if !fm.fileExists(atPath: d.path) { try? fm.copyItem(at: src, to: d) }
                }
            }
        }
        if ProcessInfo.processInfo.arguments.contains("-linkSeed") {
            // A video OUTSIDE the app's own folders, linked in place like a file picked from Files
            // (for Sources › Linked Files and "Remove from VPlayer").
            let outside = Paths.ensure(fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("LinkTest", isDirectory: true))
            if let src = Bundle.main.url(forResource: "sample", withExtension: "mp4") {
                let dst = outside.appendingPathComponent("linked_sample.mp4")
                if !fm.fileExists(atPath: dst.path) { try? fm.copyItem(at: src, to: dst) }
                _ = LibraryStore.shared.linkFiles([dst])
            }
        }
        LibraryStore.shared.refresh()
    }
    /// UI tests: does the linked test file still exist on disk (Remove from VPlayer must keep it)?
    static var linkSeedFileExists: Bool {
        let u = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("LinkTest/linked_sample.mp4")
        return FileManager.default.fileExists(atPath: u.path)
    }
}

@main
struct VPlayerApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var presenter = PlayerPresenter()
    @StateObject private var library = LibraryStore.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(presenter)
                .environmentObject(library)
                .preferredColorScheme(.dark)
                .tint(.accentVP)
                .onOpenURL { url in handleOpen(url) }
        }
    }

    private func handleOpen(_ url: URL) {
        if url.scheme == "vplayer" {
            // vplayer://open?url=...
            if let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "url" })?.value, let u = URL(string: q) {
                presenter.play([u], index: 0)
            }
            return
        }
        guard url.isFileURL else { presenter.play([url], index: 0); return }
        if MediaFormats.isSubtitle(url) {
            _ = try? Paths.importCopy(url, to: Paths.imported)
            library.refresh(); return
        }
        // Opened in place (LSSupportsOpeningDocumentsInPlace): link it, no copy.
        if !url.path.contains("/Inbox/") && !Paths.norm(url.path).hasPrefix(Paths.norm(Paths.documents.path)) {
            if let linked = library.linkFiles([url]).first { presenter.play([linked], index: 0); return }
        }
        // The sending app only allowed a copy (it lands in Inbox): move it to Imported, where it's
        // counted under App storage › Imported copies.
        do {
            let local = try Paths.importCopy(url, to: Paths.imported, move: url.path.contains("/Inbox/"))
            library.refresh()
            presenter.play([local], index: 0)
        } catch {
            presenter.play([url], index: 0)
        }
    }
}

struct RootView: View {
    @EnvironmentObject var presenter: PlayerPresenter
    @State private var tab = 0

    var body: some View {
        ZStack(alignment: .bottom) {
            TabView(selection: $tab) {
                LibraryView().tabItem { Label("Library", systemImage: "play.rectangle.on.rectangle.fill") }.tag(0)
                PlaylistsView().tabItem { Label("Playlists", systemImage: "music.note.list") }.tag(1)
                SourcesView().tabItem { Label("Sources", systemImage: "folder.fill") }.tag(2)
                NetworkView().tabItem { Label("Network", systemImage: "globe") }.tag(3)
                SettingsView().tabItem { Label("Settings", systemImage: "gearshape.fill") }.tag(4)
            }
            .safeAreaInset(edge: .bottom) { if presenter.request != nil && presenter.minimized { Color.clear.frame(height: 76) } }

            if let r = presenter.request {
                PlayerView(request: r, minimized: $presenter.minimized, onClose: { presenter.close() })
                    .id(r.id)
                    .frame(maxWidth: .infinity, maxHeight: presenter.minimized ? 76 : .infinity)
                    .padding(.bottom, presenter.minimized ? 54 : 0)
                    .transition(.move(edge: .bottom))
                    .zIndex(10)
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: presenter.minimized)
        .onAppear { TestProbe.installIfNeeded() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            LibraryStore.shared.refresh()
            PhotosLibrary.shared.refreshStatus()
        }
        .task {
            // Ask once for Photos access so All Videos can show Photos videos (read in place, never copied).
            let p = PhotosLibrary.shared
            if !TestSupport.isUITest && !TestSupport.isUnitTest && p.notAsked && !UserDefaults.standard.bool(forKey: "vp.photosAsked") {
                try? await Task.sleep(nanoseconds: 800_000_000)
                p.requestAccess()
            }
        }
    }
}
