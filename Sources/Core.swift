import Foundation
import SwiftUI
import UniformTypeIdentifiers
import AVFoundation

enum MediaFormats {
    static let video: Set<String> = ["mp4","m4v","mov","mkv","mk3d","avi","wmv","flv","webm","ts","m2ts","mts","3gp","3g2","mpg","mpeg","vob","ogv","rm","rmvb","asf","divx","f4v","m3u8","mxf","dv","iso"]
    static let audio: Set<String> = ["mp3","flac","aac","m4a","wav","ogg","opus","ac3","dts","wma","aiff","alac","mka","eac3"]
    static let subtitles: Set<String> = ["srt","ass","ssa","vtt","sub","idx","smi"]
    static let avNative: Set<String> = ["mp4","m4v","mov","m3u8","3gp","m4a","mp3","aac","wav","aiff"]

    static func isMedia(_ url: URL) -> Bool {
        let e = url.pathExtension.lowercased()
        return video.contains(e) || audio.contains(e)
    }
    static func isSubtitle(_ url: URL) -> Bool { subtitles.contains(url.pathExtension.lowercased()) }
    static func isAudio(_ url: URL) -> Bool { audio.contains(url.pathExtension.lowercased()) }

    static var importTypes: [UTType] {
        var t: [UTType] = [.movie, .video, .audiovisualContent, .audio, .mpeg4Movie, .quickTimeMovie, .avi]
        for e in ["mkv","webm","flv","wmv","ts","m2ts","srt","ass","ssa","vtt","rmvb","vob","mpg"] {
            if let u = UTType(filenameExtension: e) { t.append(u) }
        }
        return t
    }
}

enum Paths {
    static var documents: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    static var downloads: URL { ensure(documents.appendingPathComponent("Downloads", isDirectory: true)) }
    static var imported: URL { ensure(documents.appendingPathComponent("Imported", isDirectory: true)) }
    static var terabox: URL { ensure(documents.appendingPathComponent("Terabox Downloads", isDirectory: true)) }
    static var photos: URL { ensure(documents.appendingPathComponent("From Photos", isDirectory: true)) }
    static var caches: URL { ensure(FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("thumbs", isDirectory: true)) }

    @discardableResult
    static func ensure(_ url: URL) -> URL {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Returns a non-existing URL in `dir` for `name`, adding " (2)" etc.
    static func unique(in dir: URL, name: String) -> URL {
        let clean = name.replacingOccurrences(of: "/", with: "_").trimmingCharacters(in: .whitespaces)
        let base = (clean as NSString).deletingPathExtension
        let ext = (clean as NSString).pathExtension
        var candidate = dir.appendingPathComponent(clean.isEmpty ? "video" : clean)
        var i = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(base) (\(i))" + (ext.isEmpty ? "" : ".\(ext)"))
            i += 1
        }
        return candidate
    }

    static func importCopy(_ src: URL, to dir: URL = Paths.imported, move: Bool = false) throws -> URL {
        let access = src.startAccessingSecurityScopedResource()
        defer { if access { src.stopAccessingSecurityScopedResource() } }
        if src.path.hasPrefix(documents.path), !src.path.contains("/Inbox/") { return src }
        let dest = unique(in: dir, name: src.lastPathComponent)
        if move { try FileManager.default.moveItem(at: src, to: dest) }
        else { try FileManager.default.copyItem(at: src, to: dest) }
        return dest
    }
}

struct MediaItem: Identifiable, Hashable {
    var id: String { url.absoluteString }
    let url: URL
    var name: String { url.deletingPathExtension().lastPathComponent }
    var fileName: String { url.lastPathComponent }
    let size: Int64
    let date: Date
    var isRemote: Bool { !url.isFileURL }

    init(url: URL) {
        self.url = url
        let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .creationDateKey])
        size = Int64(vals?.fileSize ?? 0)
        date = vals?.creationDate ?? vals?.contentModificationDate ?? .distantPast
    }
    init(remote: URL) { url = remote; size = 0; date = Date() }
}

struct FolderItem: Identifiable, Hashable {
    var id: String { url.path }
    let url: URL
    var name: String { url.lastPathComponent }
}

enum Fmt {
    static func time(_ s: Double) -> String {
        guard s.isFinite, s >= 0 else { return "--:--" }
        let t = Int(s.rounded(.down))
        let h = t / 3600, m = (t % 3600) / 60, sec = t % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%02d:%02d", m, sec)
    }
    static func bytes(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }
}

/// Persistent playback progress and durations.
final class PlaybackStore {
    static let shared = PlaybackStore()
    private let d = UserDefaults.standard
    private var positions: [String: Double]
    private var durations: [String: Double]
    private var recents: [String] // keys (paths or urls)
    private var lastPlayed: [String: Double]

    private init() {
        positions = d.dictionary(forKey: "vp.positions") as? [String: Double] ?? [:]
        durations = d.dictionary(forKey: "vp.durations") as? [String: Double] ?? [:]
        recents = d.stringArray(forKey: "vp.recents") ?? []
        lastPlayed = d.dictionary(forKey: "vp.lastPlayed") as? [String: Double] ?? [:]
    }
    static func key(_ url: URL) -> String { url.isFileURL ? url.standardizedFileURL.path.replacingOccurrences(of: Paths.documents.path, with: "~D") : url.absoluteString }

    func position(_ url: URL) -> Double { positions[Self.key(url)] ?? 0 }
    func duration(_ url: URL) -> Double? { durations[Self.key(url)] }
    func progress(_ url: URL) -> Double {
        guard let du = duration(url), du > 0 else { return 0 }
        return min(1, position(url) / du)
    }
    func setDuration(_ v: Double, for url: URL) {
        guard v.isFinite, v > 0 else { return }
        durations[Self.key(url)] = v
        d.set(durations, forKey: "vp.durations")
    }
    func save(position: Double, duration: Double, for url: URL) {
        let k = Self.key(url)
        if duration > 0 { durations[k] = duration }
        // Treat >95% as finished
        if duration > 0 && position / duration > 0.95 { positions[k] = 0 } else { positions[k] = position }
        recents.removeAll { $0 == k }
        recents.insert(k, at: 0)
        if recents.count > 40 { recents = Array(recents.prefix(40)) }
        lastPlayed[k] = Date().timeIntervalSince1970
        d.set(positions, forKey: "vp.positions"); d.set(durations, forKey: "vp.durations")
        d.set(recents, forKey: "vp.recents"); d.set(lastPlayed, forKey: "vp.lastPlayed")
    }
    func recentURLs() -> [URL] {
        recents.compactMap { k in
            if k.hasPrefix("~D") {
                let p = k.replacingOccurrences(of: "~D", with: Paths.documents.path)
                return FileManager.default.fileExists(atPath: p) ? URL(fileURLWithPath: p) : nil
            }
            if k.hasPrefix("/") { return FileManager.default.fileExists(atPath: k) ? URL(fileURLWithPath: k) : nil }
            return URL(string: k)
        }
    }
    func removeRecent(_ url: URL) {
        recents.removeAll { $0 == Self.key(url) }
        d.set(recents, forKey: "vp.recents")
    }
    func clearRecents() { recents = []; d.set(recents, forKey: "vp.recents") }
    func rename(from: URL, to: URL) {
        let a = Self.key(from), b = Self.key(to)
        if let v = positions[a] { positions[b] = v; positions[a] = nil }
        if let v = durations[a] { durations[b] = v; durations[a] = nil }
        recents = recents.map { $0 == a ? b : $0 }
        d.set(positions, forKey: "vp.positions"); d.set(durations, forKey: "vp.durations"); d.set(recents, forKey: "vp.recents")
    }
}

/// User settings
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    @AppStorage("set.seekStep") var seekStep: Int = 10
    @AppStorage("set.resume") var resume: Bool = true
    @AppStorage("set.autoNext") var autoNext: Bool = true
    @AppStorage("set.preferAV") var preferAVForNative: Bool = true
    @AppStorage("set.bgAudio") var backgroundAudio: Bool = true
    @AppStorage("set.subScale") var subtitleScale: Int = 100
    @AppStorage("set.subColor") var subtitleColorHex: String = "FFFFFF"
    @AppStorage("set.defaultSpeed") var defaultSpeed: Double = 1.0
    @AppStorage("set.gridMode") var gridMode: Bool = true
    @AppStorage("set.folderView") var folderView: Bool = true
    @AppStorage("set.sort") var sortRaw: String = SortMode.date.rawValue
    /// Default: right half = brightness, left half = volume. When true, swapped.
    @AppStorage("set.swapGestures") var swapGestureSides: Bool = false
    @AppStorage("set.autoPiP") var autoPiP: Bool = true
    @AppStorage("set.desktopTerabox") var teraboxDesktopMode: Bool = false
}

enum SortMode: String, CaseIterable, Identifiable {
    case name = "Name", date = "Date", size = "Size", duration = "Duration"
    var id: String { rawValue }
}

extension Color {
    init(hex: String) {
        var v: UInt64 = 0
        Scanner(string: hex.replacingOccurrences(of: "#", with: "")).scanHexInt64(&v)
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
    static let accentVP = Color(red: 1.0, green: 0.42, blue: 0.2)
    static let bgVP = Color(red: 0.04, green: 0.04, blue: 0.06)
    static let cardVP = Color(white: 0.11)
}
