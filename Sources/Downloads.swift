import Foundation
import SwiftUI
import WebKit

struct DownloadItem: Identifiable, Equatable {
    enum State: Equatable { case queued, running, paused, done, failed(String), cancelled }
    let id: UUID
    var sourceURL: URL
    var name: String
    var subfolder: String?
    var destRoot: String // "downloads" or "terabox"
    var received: Int64 = 0
    var total: Int64 = 0
    var state: State = .queued
    var fileURL: URL?
    var progress: Double { total > 0 ? Double(received) / Double(total) : 0 }
}

struct DownloadMeta: Codable {
    var id: UUID
    var name: String
    var subfolder: String?
    var destRoot: String
    var source: String
}

final class DownloadManager: NSObject, ObservableObject {
    static let shared = DownloadManager(background: true)
    static var backgroundCompletion: (() -> Void)?

    @Published var items: [DownloadItem] = []
    private var session: URLSession!
    private var tasks: [UUID: URLSessionDownloadTask] = [:]
    private var webDownloads: [UUID: (WKDownload, NSKeyValueObservation)] = [:]
    private let lock = NSLock()

    init(background: Bool) {
        super.init()
        let cfg: URLSessionConfiguration
        if background {
            cfg = URLSessionConfiguration.background(withIdentifier: "com.lakhi.vplayer.downloads")
            cfg.sessionSendsLaunchEvents = true
            cfg.isDiscretionary = false
        } else {
            cfg = .default
        }
        cfg.httpMaximumConnectionsPerHost = 4
        cfg.timeoutIntervalForRequest = 60
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        if background {
            session.getAllTasks { tasks in
                for t in tasks {
                    guard let dt = t as? URLSessionDownloadTask, let meta = Self.meta(from: dt) else { continue }
                    DispatchQueue.main.async {
                        self.tasks[meta.id] = dt
                        if !self.items.contains(where: { $0.id == meta.id }) {
                            self.items.append(DownloadItem(id: meta.id, sourceURL: URL(string: meta.source) ?? URL(string: "about:blank")!, name: meta.name, subfolder: meta.subfolder, destRoot: meta.destRoot, state: .running))
                        }
                    }
                }
            }
        }
    }

    // MARK: Public API
    @discardableResult
    func start(url: URL, suggestedName: String? = nil, subfolder: String? = nil, terabox: Bool = false,
               headers: [String: String] = [:], cookies: [HTTPCookie] = []) -> UUID {
        var req = URLRequest(url: url)
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        if !cookies.isEmpty {
            let matching = cookies.filter { c in
                guard let host = url.host else { return false }
                let d = c.domain.hasPrefix(".") ? String(c.domain.dropFirst()) : c.domain
                return host == d || host.hasSuffix("." + d)
            }
            let use = matching.isEmpty ? cookies.filter { $0.domain.contains("terabox") } : matching
            for (k, v) in HTTPCookie.requestHeaderFields(with: use) { req.setValue(v, forHTTPHeaderField: k) }
        }
        let id = UUID()
        let name = suggestedName.map(Self.sanitize) ?? Self.fallbackName(for: url)
        let meta = DownloadMeta(id: id, name: name, subfolder: subfolder.map(Self.sanitizeFolder), destRoot: terabox ? "terabox" : "downloads", source: url.absoluteString)
        let task = session.downloadTask(with: req)
        task.taskDescription = (try? JSONEncoder().encode(meta)).flatMap { String(data: $0, encoding: .utf8) }
        let item = DownloadItem(id: id, sourceURL: url, name: name, subfolder: meta.subfolder, destRoot: meta.destRoot, state: .running)
        let work = {
            self.items.insert(item, at: 0)
            self.tasks[id] = task
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.sync(execute: work) }
        task.resume()
        return id
    }

    func cancel(_ id: UUID) {
        tasks[id]?.cancel(); tasks[id] = nil
        if let w = webDownloads[id] { w.0.cancel { _ in }; webDownloads[id] = nil }
        update(id) { $0.state = .cancelled }
    }
    func remove(_ id: UUID) { cancel(id); items.removeAll { $0.id == id } }
    func clearFinished() { items.removeAll { if case .done = $0.state { return true }; if case .cancelled = $0.state { return true }; if case .failed = $0.state { return true }; return false } }

    var activeCount: Int { items.filter { $0.state == .running }.count }

    // MARK: WKDownload tracking (blob: links etc.)
    func track(webDownload: WKDownload, name: String, subfolder: String?) -> URL {
        let id = UUID()
        let dir = Self.destinationDir(root: "terabox", subfolder: subfolder)
        let dest = Paths.unique(in: dir, name: Self.sanitize(name))
        let obs = webDownload.progress.observe(\.fractionCompleted, options: [.new]) { [weak self] p, _ in
            DispatchQueue.main.async {
                self?.update(id) { $0.received = p.completedUnitCount; $0.total = p.totalUnitCount }
            }
        }
        webDownloads[id] = (webDownload, obs)
        items.insert(DownloadItem(id: id, sourceURL: webDownload.originalRequest?.url ?? dest, name: dest.lastPathComponent, subfolder: subfolder, destRoot: "terabox", state: .running, fileURL: dest), at: 0)
        return dest
    }
    func webDownloadFinished(_ d: WKDownload, error: Error?) {
        guard let id = webDownloads.first(where: { $0.value.0 === d })?.key else { return }
        webDownloads[id] = nil
        update(id) { $0.state = error == nil ? .done : .failed(error!.localizedDescription) }
        LibraryStore.shared.refresh()
    }

    // MARK: Helpers (also used by tests)
    static func destinationDir(root: String, subfolder: String?) -> URL {
        var dir = root == "terabox" ? Paths.terabox : Paths.downloads
        if let s = subfolder, !s.isEmpty {
            for comp in s.split(separator: "/") where !comp.isEmpty && comp != ".." && comp != "." {
                dir = dir.appendingPathComponent(String(comp), isDirectory: true)
            }
            Paths.ensure(dir)
        }
        return dir
    }
    static func sanitize(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?%*|\"<>\n\r\t")
        let cleaned = s.components(separatedBy: bad).joined(separator: "_").trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "video" : String(cleaned.prefix(180))
    }
    static func sanitizeFolder(_ s: String) -> String {
        s.split(separator: "/").map { sanitize(String($0)) }.joined(separator: "/")
    }
    static func fallbackName(for url: URL) -> String {
        let last = url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent
        return (last.isEmpty || last == "/") ? "download-\(Int(Date().timeIntervalSince1970))" : sanitize(last)
    }
    static func filename(fromContentDisposition cd: String?) -> String? {
        guard let cd else { return nil }
        // RFC 5987 filename*=UTF-8''name
        if let r = cd.range(of: "filename\\*=([^;]+)", options: [.regularExpression, .caseInsensitive]) {
            var v = String(cd[r]).components(separatedBy: "=").dropFirst().joined(separator: "=")
            if let q = v.range(of: "''") { v = String(v[q.upperBound...]) }
            v = v.trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
            if let d = v.removingPercentEncoding, !d.isEmpty { return d }
        }
        if let r = cd.range(of: "filename=\"?([^\";]+)\"?", options: [.regularExpression, .caseInsensitive]) {
            let v = String(cd[r]).components(separatedBy: "=").dropFirst().joined(separator: "=").trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
            if !v.isEmpty { return v.removingPercentEncoding ?? v }
        }
        return nil
    }
    static func ext(forMIME mime: String?) -> String? {
        switch mime?.lowercased() ?? "" {
        case "video/mp4": return "mp4"
        case "video/x-matroska": return "mkv"
        case "video/quicktime": return "mov"
        case "video/webm": return "webm"
        case "video/x-msvideo", "video/avi": return "avi"
        case "video/x-flv": return "flv"
        case "video/mp2t": return "ts"
        case "audio/mpeg": return "mp3"
        case "application/vnd.apple.mpegurl", "application/x-mpegurl": return "m3u8"
        default: return nil
        }
    }
    /// Pick final file name: preferred (from page) > Content-Disposition > suggested > URL.
    static func finalName(preferred: String, response: URLResponse?) -> String {
        var name = preferred
        let http = response as? HTTPURLResponse
        let fromCD = filename(fromContentDisposition: http?.value(forHTTPHeaderField: "Content-Disposition"))
        let preferredIsFallback = preferred.hasPrefix("download-") || (preferred as NSString).pathExtension.isEmpty
        if preferredIsFallback, let cd = fromCD { name = cd }
        else if preferred.hasPrefix("download-"), let s = response?.suggestedFilename, !s.isEmpty, s != "Unknown" { name = s }
        if (name as NSString).pathExtension.isEmpty, let e = ext(forMIME: response?.mimeType) { name += ".\(e)" }
        return sanitize(name)
    }

    static func meta(from task: URLSessionTask) -> DownloadMeta? {
        guard let d = task.taskDescription?.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(DownloadMeta.self, from: d)
    }

    /// Moves a finished temp file into the library. Returns the final URL.
    @discardableResult
    static func place(tempFile: URL, meta: DownloadMeta, response: URLResponse?) throws -> URL {
        let dir = destinationDir(root: meta.destRoot, subfolder: meta.subfolder)
        let dest = Paths.unique(in: dir, name: finalName(preferred: meta.name, response: response))
        try FileManager.default.moveItem(at: tempFile, to: dest)
        return dest
    }

    private func update(_ id: UUID, _ f: @escaping (inout DownloadItem) -> Void) {
        let work = { if let i = self.items.firstIndex(where: { $0.id == id }) { f(&self.items[i]) } }
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }
}

extension DownloadManager: URLSessionDownloadDelegate {
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let meta = Self.meta(from: downloadTask) else { return }
        update(meta.id) { $0.received = totalBytesWritten; $0.total = max(totalBytesExpectedToWrite, 0); $0.state = .running }
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let meta = Self.meta(from: downloadTask) else { return }
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            update(meta.id) { $0.state = .failed("HTTP \(http.statusCode)") }
            return
        }
        do {
            let dest = try Self.place(tempFile: location, meta: meta, response: downloadTask.response)
            update(meta.id) { $0.state = .done; $0.fileURL = dest; $0.name = dest.lastPathComponent }
            DispatchQueue.main.async { LibraryStore.shared.refresh() }
        } catch {
            update(meta.id) { $0.state = .failed(error.localizedDescription) }
        }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let meta = Self.meta(from: task) else { return }
        let ns = error as NSError
        if ns.code == NSURLErrorCancelled { update(meta.id) { $0.state = .cancelled } }
        else { update(meta.id) { $0.state = .failed(error.localizedDescription) } }
    }
    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DispatchQueue.main.async { Self.backgroundCompletion?(); Self.backgroundCompletion = nil }
    }
}

struct DownloadsListView: View {
    @ObservedObject var dm = DownloadManager.shared
    @EnvironmentObject var presenter: PlayerPresenter
    var body: some View {
        if dm.items.isEmpty {
            Text("No downloads yet").foregroundColor(.secondary).frame(maxWidth: .infinity, alignment: .center).padding()
        }
        ForEach(dm.items) { d in
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: d.destRoot == "terabox" ? "cloud.fill" : "arrow.down.circle.fill").foregroundColor(.accentVP)
                    Text(d.name).font(.subheadline.weight(.medium)).lineLimit(2)
                    Spacer()
                    switch d.state {
                    case .running:
                        Button { dm.cancel(d.id) } label: { Image(systemName: "xmark.circle.fill").foregroundColor(.secondary) }.buttonStyle(.plain)
                    case .done:
                        if let f = d.fileURL { Button { presenter.play([f], index: 0) } label: { Image(systemName: "play.circle.fill").font(.title2).foregroundColor(.accentVP) }.buttonStyle(.plain) }
                    default:
                        Button { dm.remove(d.id) } label: { Image(systemName: "trash").foregroundColor(.secondary) }.buttonStyle(.plain)
                    }
                }
                if d.state == .running {
                    ProgressView(value: d.progress).tint(.accentVP)
                    Text(d.total > 0 ? "\(Fmt.bytes(d.received)) of \(Fmt.bytes(d.total)) · \(Int(d.progress * 100))%" : "\(Fmt.bytes(d.received))")
                        .font(.caption.monospacedDigit()).foregroundColor(.secondary)
                } else {
                    Text(statusText(d)).font(.caption).foregroundColor(.secondary)
                }
            }
            .padding(.vertical, 4)
        }
    }
    private func statusText(_ d: DownloadItem) -> String {
        switch d.state {
        case .done: return "Saved to \(d.destRoot == "terabox" ? "Terabox Downloads" : "Downloads")\(d.subfolder.map { "/\($0)" } ?? "")"
        case .failed(let e): return "Failed: \(e)"
        case .cancelled: return "Cancelled"
        case .queued: return "Queued"
        case .paused: return "Paused"
        case .running: return ""
        }
    }
}
