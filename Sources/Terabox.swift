import SwiftUI
import WebKit

struct CaughtVideo: Identifiable, Equatable {
    let id = UUID()
    var url: URL
    var name: String
    var folder: String?
    var size: Int64 = 0
}

/// In-app Terabox browser. Uses the persistent default website data store so the
/// user's own login survives restarts. Catches video responses / download links.
final class TeraboxModel: NSObject, ObservableObject {
    @Published var caught: [CaughtVideo] = []
    @Published var prompt: CaughtVideo?
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var isLoading = false
    @Published var progress: Double = 0
    @Published var currentURL: String = ""
    @Published var status: String?
    let webView: WKWebView
    private var kvo: [NSKeyValueObservation] = []
    private var pendingWebDownloadName: [ObjectIdentifier: (String, String?)] = [:]

    static let home = URL(string: "https://www.terabox.com/")!
    // In desktop mode: force a wide viewport the page can be zoomed out of, and undo overflow-x:hidden so sideways scroll works.
    static let desktopFitJS = """
    (function(){ if (!/Macintosh/.test(navigator.userAgent)) return;
      var m=document.querySelector('meta[name=viewport]'); if(!m){m=document.createElement('meta');m.name='viewport';document.head.appendChild(m);}
      m.content='width=1280, initial-scale=0.3, minimum-scale=0.1, maximum-scale=5, user-scalable=yes';
      var st=document.createElement('style'); st.textContent='html,body{overflow-x:auto !important; overflow-y:auto !important; touch-action:auto !important;}';
      document.head.appendChild(st); })();
    """
    static let desktopUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
    static let mobileUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    /// Hooks fetch/XHR and reports any JSON object carrying a `dlink` (Terabox file API),
    /// keeping server_filename and path so the original names/folders are preserved.
    static let hookJS = """
    (function(){
      if (window.__vpHooked) return; window.__vpHooked = true;
      function post(o){ try { window.webkit.messageHandlers.vp.postMessage(o); } catch(e){} }
      function scan(obj, depth){
        if (!obj || depth > 8) return;
        if (Array.isArray(obj)) { obj.forEach(function(x){ scan(x, depth+1); }); return; }
        if (typeof obj === 'object') {
          if (typeof obj.dlink === 'string' && obj.dlink.length > 0) {
            post({type:'dlink', url: obj.dlink, name: obj.server_filename || obj.filename || '', path: obj.path || '', size: obj.size || 0, isdir: obj.isdir || 0});
          }
          for (var k in obj) { if (obj.hasOwnProperty(k) && typeof obj[k] === 'object') scan(obj[k], depth+1); }
        }
      }
      function handleText(t){ if (!t || t.indexOf('dlink') < 0) return; try { scan(JSON.parse(t), 0); } catch(e) {
        var re = /"dlink"\\s*:\\s*"([^"]+)"/g, m; while ((m = re.exec(t)) !== null) post({type:'dlink', url: m[1].replace(/\\\\\\//g,'/'), name:'', path:''}); } }
      var of = window.fetch;
      if (of) window.fetch = function(){ return of.apply(this, arguments).then(function(r){ try { r.clone().text().then(handleText); } catch(e){} return r; }); };
      var oo = XMLHttpRequest.prototype.open, os = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.send = function(){ this.addEventListener('load', function(){ try { if (this.responseType === '' || this.responseType === 'text') handleText(this.responseText); } catch(e){} }); return os.apply(this, arguments); };
      document.addEventListener('click', function(e){ var a = e.target.closest && e.target.closest('a[href]'); if (a && /\\.(mp4|mkv|avi|mov|webm|m4v|ts|flv)(\\?|$)/i.test(a.href)) post({type:'link', url:a.href, name:(a.download||a.textContent||'').trim()}); }, true);
      document.querySelectorAll('video').forEach(function(v){ if (v.currentSrc && !v.currentSrc.startsWith('blob:')) post({type:'video', url:v.currentSrc, name: document.title}); });
    })();
    """

    override init() {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        let uc = WKUserContentController()
        uc.addUserScript(WKUserScript(source: Self.hookJS, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        uc.addUserScript(WKUserScript(source: Self.desktopFitJS, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        cfg.userContentController = uc
        cfg.defaultWebpagePreferences.preferredContentMode = AppSettings.shared.teraboxDesktopMode ? .desktop : .mobile
        webView = WKWebView(frame: .zero, configuration: cfg)
        webView.scrollView.isScrollEnabled = true
        webView.scrollView.alwaysBounceHorizontal = true
        webView.scrollView.minimumZoomScale = 0.2
        webView.scrollView.maximumZoomScale = 5
        super.init()
        uc.add(WeakScriptHandler(self), name: "vp")
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = !AppSettings.shared.teraboxDesktopMode
        webView.customUserAgent = AppSettings.shared.teraboxDesktopMode ? Self.desktopUA : Self.mobileUA
        webView.accessibilityIdentifier = "teraboxWebView"
        kvo.append(webView.observe(\.canGoBack) { [weak self] w, _ in DispatchQueue.main.async { self?.canGoBack = w.canGoBack } })
        kvo.append(webView.observe(\.canGoForward) { [weak self] w, _ in DispatchQueue.main.async { self?.canGoForward = w.canGoForward } })
        kvo.append(webView.observe(\.isLoading) { [weak self] w, _ in DispatchQueue.main.async { self?.isLoading = w.isLoading } })
        kvo.append(webView.observe(\.estimatedProgress) { [weak self] w, _ in DispatchQueue.main.async { self?.progress = w.estimatedProgress } })
        kvo.append(webView.observe(\.url) { [weak self] w, _ in DispatchQueue.main.async { self?.currentURL = w.url?.absoluteString ?? "" } })
    }

    func open(_ text: String) {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { webView.load(URLRequest(url: Self.home)); return }
        // extract first URL from pasted share text
        if let r = t.range(of: "https?://[^\\s]+", options: .regularExpression) { t = String(t[r]) }
        if !t.lowercased().hasPrefix("http") { t = "https://" + t }
        if let u = URL(string: t) { webView.load(URLRequest(url: u)) }
    }
    func goHome() { webView.load(URLRequest(url: Self.home)) }
    func setDesktop(_ on: Bool) {
        AppSettings.shared.teraboxDesktopMode = on
        webView.customUserAgent = on ? Self.desktopUA : Self.mobileUA
        webView.allowsBackForwardNavigationGestures = !on
        webView.configuration.defaultWebpagePreferences.preferredContentMode = on ? .desktop : .mobile
        webView.reload()
    }

    static func looksLikeTeraboxFileHost(_ u: URL) -> Bool {
        let h = u.host?.lowercased() ?? ""
        let p = u.path.lowercased()
        return (h.hasPrefix("d.") || h.contains("-d.") || h.contains("data.") || h.contains("dl.") || h.contains("cdn")) && (h.contains("terabox") || h.contains("1024tera") || h.contains("teraboxcdn") || h.contains("nephobox") || h.contains("freeterabox"))
            || p.contains("/file/") && (h.contains("terabox") || h.contains("1024tera"))
    }
    static func isVideoName(_ name: String) -> Bool { MediaFormats.isMedia(URL(fileURLWithPath: name)) }

    func catchVideo(url: URL, name: String?, folder: String?, size: Int64 = 0, ask: Bool = true) {
        let n = (name?.isEmpty == false ? name! : DownloadManager.fallbackName(for: url))
        if caught.contains(where: { $0.url == url }) { return }
        if let i = caught.firstIndex(where: { $0.name == n && !n.isEmpty && $0.folder == folder }) { caught[i].url = url; return }
        let v = CaughtVideo(url: url, name: n, folder: folder, size: size)
        caught.insert(v, at: 0)
        if ask && prompt == nil { prompt = v }
        status = "Caught: \(n)"
    }

    func cookies(_ done: @escaping ([HTTPCookie]) -> Void) {
        webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { done($0) }
    }

    func download(_ v: CaughtVideo) {
        cookies { cookies in
            DownloadManager.shared.start(url: v.url, suggestedName: v.name, subfolder: v.folder, terabox: true,
                                         headers: ["User-Agent": self.webView.customUserAgent ?? Self.mobileUA, "Referer": "https://www.terabox.com/"],
                                         cookies: cookies)
            DispatchQueue.main.async { self.status = "Downloading \(v.name)" }
        }
    }

    func stream(_ v: CaughtVideo, presenter: PlayerPresenter) {
        cookies { cookies in
            DispatchQueue.main.async {
                let ext = (v.name as NSString).pathExtension.lowercased()
                var req = PlaybackRequest(urls: [v.url], index: 0, title: v.name)
                req.httpHeaders = ["User-Agent": self.webView.customUserAgent ?? Self.mobileUA, "Referer": "https://www.terabox.com/"]
                req.cookies = cookies
                req.forceEngine = (MediaFormats.avNative.contains(ext) || ext.isEmpty) ? .av : .vlc
                presenter.present(req)
            }
        }
    }
}

final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: TeraboxModel?
    init(_ t: TeraboxModel) { target = t }
    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let t = target, let d = message.body as? [String: Any], let s = d["url"] as? String, let u = URL(string: s) else { return }
        if (d["isdir"] as? Int ?? 0) == 1 { return }
        let name = (d["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let path = d["path"] as? String ?? ""
        // Folder = parent folder of the Terabox path ("/Movies/Show/ep1.mkv" -> "Movies/Show")
        var folder: String?
        let comps = path.split(separator: "/").map(String.init)
        if comps.count > 1 { folder = comps.dropLast().joined(separator: "/") }
        let size = (d["size"] as? NSNumber)?.int64Value ?? 0
        if let n = name, !TeraboxModel.isVideoName(n) { return }
        DispatchQueue.main.async { t.catchVideo(url: u, name: name, folder: folder, size: size, ask: (d["type"] as? String) != "video") }
    }
}

extension TeraboxModel: WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let u = navigationAction.request.url else { decisionHandler(.allow); return }
        if u.scheme == "blob" && navigationAction.shouldPerformDownload { decisionHandler(.download); return }
        if navigationAction.shouldPerformDownload || (TeraboxModel.isVideoName(u.lastPathComponent) && u.scheme?.hasPrefix("http") == true) {
            decisionHandler(.cancel)
            catchVideo(url: u, name: nil, folder: nil)
            return
        }
        // Block app-store / app-scheme redirects that the mobile site pushes
        if let s = u.scheme, !["http", "https", "about", "blob", "data"].contains(s) { decisionHandler(.cancel); return }
        if u.host?.contains("apps.apple.com") == true { decisionHandler(.cancel); status = "Blocked App Store redirect – try Desktop mode"; return }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let r = navigationResponse.response
        let mime = r.mimeType?.lowercased() ?? ""
        let name = r.suggestedFilename ?? ""
        let http = r as? HTTPURLResponse
        let cd = http?.value(forHTTPHeaderField: "Content-Disposition")
        let isVideo = mime.hasPrefix("video/") || mime == "application/vnd.apple.mpegurl"
            || ((mime == "application/octet-stream" || mime == "binary/octet-stream" || cd?.lowercased().contains("attachment") == true) && TeraboxModel.isVideoName(DownloadManager.filename(fromContentDisposition: cd) ?? name))
            || (r.url.map(TeraboxModel.looksLikeTeraboxFileHost) ?? false && !mime.hasPrefix("text/"))
        if isVideo, let u = r.url, navigationResponse.isForMainFrame || !navigationResponse.canShowMIMEType || mime.hasPrefix("video/") {
            decisionHandler(.cancel)
            let finalName = DownloadManager.filename(fromContentDisposition: cd) ?? (name.isEmpty || name == "Unknown" ? nil : name)
            catchVideo(url: u, name: finalName, folder: nil, size: r.expectedContentLength)
            return
        }
        if !navigationResponse.canShowMIMEType { decisionHandler(.download); return }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = self }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { download.delegate = self }
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        let dest = DownloadManager.shared.track(webDownload: download, name: suggestedFilename, subfolder: nil)
        completionHandler(dest)
    }
    func downloadDidFinish(_ download: WKDownload) { DownloadManager.shared.webDownloadFinished(download, error: nil) }
    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) { DownloadManager.shared.webDownloadFinished(download, error: error) }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil { webView.load(navigationAction.request) }
        return nil
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webView.evaluateJavaScript(Self.hookJS, completionHandler: nil)
    }
}

struct WebViewHost: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct TeraboxBrowserView: View {
    @StateObject private var m = TeraboxModel()
    @EnvironmentObject var presenter: PlayerPresenter
    @ObservedObject var settings = AppSettings.shared
    @ObservedObject var dm = DownloadManager.shared
    var initialLink: String = ""
    @State private var link = ""
    @State private var showCaught = false
    @State private var showDownloads = false
    @State private var loadedOnce = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                TextField("Paste Terabox share link", text: $link)
                    .textFieldStyle(.roundedBorder).autocorrectionDisabled().textInputAutocapitalization(.never)
                    .keyboardType(.URL).submitLabel(.go).onSubmit { m.open(link) }
                    .accessibilityIdentifier("teraboxLinkField")
                Button { if let s = UIPasteboard.general.string { link = s; m.open(s) } } label: { Image(systemName: "doc.on.clipboard") }
                    .accessibilityIdentifier("teraboxPaste")
                Button("Go") { m.open(link) }.buttonStyle(.borderedProminent).tint(.accentVP)
            }
            .padding(8)
            if m.isLoading { ProgressView(value: m.progress).tint(.accentVP) }
            WebViewHost(webView: m.webView)
            if let s = m.status {
                Text(s).font(.caption).lineLimit(1).padding(6).frame(maxWidth: .infinity).background(Color.cardVP)
            }
            HStack {
                Button { m.webView.goBack() } label: { Image(systemName: "chevron.left") }.disabled(!m.canGoBack)
                Spacer()
                Button { m.webView.goForward() } label: { Image(systemName: "chevron.right") }.disabled(!m.canGoForward)
                Spacer()
                Button { m.webView.reload() } label: { Image(systemName: "arrow.clockwise") }
                Spacer()
                Button { m.goHome() } label: { Image(systemName: "house") }
                Spacer()
                Button { showDownloads = true } label: {
                    Image(systemName: "arrow.down.circle").overlay(alignment: .topTrailing) {
                        if dm.activeCount > 0 { Text("\(dm.activeCount)").font(.caption2.bold()).padding(3).background(Color.accentVP, in: Circle()).offset(x: 8, y: -8) }
                    }
                }.accessibilityIdentifier("teraboxDownloads")
                Spacer()
                Button { showCaught = true } label: {
                    Label("\(m.caught.count)", systemImage: "film.stack").font(.subheadline.weight(.semibold))
                }.accessibilityIdentifier("teraboxCaught")
            }
            .padding(.horizontal, 18).padding(.vertical, 10).background(.bar)
        }
        .navigationTitle("Terabox").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Menu {
                Toggle("Desktop site", isOn: Binding(get: { settings.teraboxDesktopMode }, set: { m.setDesktop($0) }))
                Button("Open terabox.com") { m.open("https://www.terabox.com/") }
                Button("Open 1024terabox.com") { m.open("https://www.1024terabox.com/") }
                Button("My files (after login)") { m.open("https://www.terabox.com/main?category=all") }
            } label: { Image(systemName: "ellipsis.circle") }
        }
        .onAppear {
            guard !loadedOnce else { return }
            loadedOnce = true
            link = initialLink
            m.open(initialLink)
        }
        .alert(item: $m.prompt) { v in
            Alert(title: Text("Video found"), message: Text(v.name + (v.size > 0 ? " (\(Fmt.bytes(v.size)))" : "")),
                  primaryButton: .default(Text("Download")) { m.download(v) },
                  secondaryButton: .default(Text("Stream")) { m.stream(v, presenter: presenter) })
        }
        .sheet(isPresented: $showCaught) {
            NavigationStack {
                List {
                    if m.caught.isEmpty {
                        Text("Open a share link, log in if asked, then tap Download (or play the video). Caught video links appear here.").foregroundColor(.secondary)
                    }
                    ForEach(m.caught) { v in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(v.name).font(.subheadline.weight(.medium))
                            if let f = v.folder { Text(f).font(.caption).foregroundColor(.secondary) }
                            HStack {
                                Button { m.download(v) } label: { Label("Download", systemImage: "arrow.down.circle") }.buttonStyle(.bordered)
                                Button { showCaught = false; m.stream(v, presenter: presenter) } label: { Label("Stream", systemImage: "play.circle") }.buttonStyle(.bordered)
                            }.tint(.accentVP)
                        }
                    }
                    if m.caught.count > 1 {
                        Button { m.caught.forEach { m.download($0) } } label: { Label("Download all (\(m.caught.count))", systemImage: "square.and.arrow.down.on.square") }
                    }
                }
                .navigationTitle("Caught videos").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { showCaught = false } }
            }
        }
        .sheet(isPresented: $showDownloads) {
            NavigationStack { List { DownloadsListView() }.navigationTitle("Downloads").toolbar { Button("Done") { showDownloads = false } } }
                .environmentObject(presenter)
        }
    }
}
