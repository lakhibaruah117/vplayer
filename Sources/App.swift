import SwiftUI
import AVFoundation

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        TestSupport.prepareIfNeeded()
        _ = DownloadManager.shared
        return true
    }
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask { .allButUpsideDown }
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
        LibraryStore.shared.refresh()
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
