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

    /// Strips the "/private" prefix iOS sometimes adds to sandbox paths.
    static func norm(_ p: String) -> String { p.hasPrefix("/private/var/") ? String(p.dropFirst(8)) : p }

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

/// Where a video lives. Photos and linked Files videos are never copied into the app.
enum MediaSource: String, Codable, CaseIterable {
    case photos      // Photos library asset (read via PhotoKit)
    case linked      // file or folder linked in place from Files (security-scoped bookmark)
    case downloaded  // app-owned: Downloads / Terabox Downloads
    case app         // other files inside VPlayer's own folders (Imported copies, user folders)

    /// Classifies a file URL by its location.
    static func classify(_ url: URL) -> MediaSource {
        if url.isPhotoAsset { return .photos }
        guard url.isFileURL else { return .app }
        let p = Paths.norm(url.standardizedFileURL.path)
        let docs = Paths.norm(Paths.documents.standardizedFileURL.path)
        guard p.hasPrefix(docs + "/") else { return .linked }
        let rel = String(p.dropFirst(docs.count + 1))
        let top = rel.split(separator: "/").first.map(String.init) ?? ""
        if top == "Downloads" || top == "Terabox Downloads" { return .downloaded }
        return .app
    }
}

enum SourceFilter: String, CaseIterable, Identifiable {
    case all = "All", photos = "Photos", files = "Files", downloaded = "Downloaded"
    var id: String { rawValue }
    var icon: String {
        switch self { case .all: return "square.stack"; case .photos: return "photo.on.rectangle"; case .files: return "folder"; case .downloaded: return "arrow.down.circle" }
    }
    func matches(_ s: MediaSource) -> Bool {
        switch self {
        case .all: return true
        case .photos: return s == .photos
        case .files: return s == .linked || s == .app
        case .downloaded: return s == .downloaded
        }
    }
}

struct MediaItem: Identifiable, Hashable {
    var id: String { url.isFileURL ? "file://" + Paths.norm(url.standardizedFileURL.path) : url.absoluteString }
    let url: URL
    var name: String { url.deletingPathExtension().lastPathComponent }
    var fileName: String { url.lastPathComponent }
    let size: Int64
    /// Date created (file creation date / Photos capture date)
    let date: Date
    /// Date added to the library (file added-to-folder date; Photos: creation date, PhotoKit has no public "added" date)
    let dateAdded: Date
    var duration: Double?
    var source: MediaSource
    var isRemote: Bool { !url.isLocalMedia }

    init(url: URL) {
        self.url = url
        let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .creationDateKey, .addedToDirectoryDateKey])
        size = Int64(vals?.fileSize ?? 0)
        date = vals?.creationDate ?? vals?.contentModificationDate ?? .distantPast
        dateAdded = vals?.addedToDirectoryDate ?? vals?.creationDate ?? vals?.contentModificationDate ?? .distantPast
        duration = nil
        source = MediaSource.classify(url)
    }
    /// Title to show. Photos assets often carry UUID-like file names; show the recording date/time instead.
    var displayName: String { DisplayName.title(name: name, date: date) }
    init(remote: URL) { url = remote; size = 0; date = Date(); dateAdded = Date(); duration = nil; source = .app }
    init(url: URL, size: Int64, date: Date, dateAdded: Date, duration: Double?, source: MediaSource) {
        self.url = url; self.size = size; self.date = date; self.dateAdded = dateAdded; self.duration = duration; self.source = source
    }
}

/// Pure merge / filter / sort logic for the All Videos view (unit-tested).
enum LibraryQuery {
    /// Merges several lists, dropping duplicates by id (first occurrence wins).
    static func merge(_ lists: [[MediaItem]]) -> [MediaItem] {
        var seen = Set<String>(); var out: [MediaItem] = []
        for l in lists { for m in l where seen.insert(m.id).inserted { out.append(m) } }
        return out
    }
    static func filter(_ items: [MediaItem], source: SourceFilter = .all, search: String = "", includeAudio: Bool = true) -> [MediaItem] {
        let q = search.trimmingCharacters(in: .whitespaces)
        return items.filter {
            source.matches($0.source) && (includeAudio || !MediaFormats.isAudio($0.url))
                && (q.isEmpty || $0.fileName.localizedCaseInsensitiveContains(q) || $0.displayName.localizedCaseInsensitiveContains(q))
        }
    }
    static func sort(_ items: [MediaItem], by mode: SortMode, ascending: Bool? = nil, duration: (MediaItem) -> Double = { $0.duration ?? 0 }) -> [MediaItem] {
        let asc = ascending ?? mode.defaultAscending
        func byName(_ a: MediaItem, _ b: MediaItem) -> Bool { a.name.localizedStandardCompare(b.name) == .orderedAscending }
        func cmp<T: Comparable>(_ x: T, _ y: T, _ a: MediaItem, _ b: MediaItem) -> Bool {
            if x == y { return byName(a, b) }
            return asc ? x < y : x > y
        }
        switch mode {
        case .name:
            return items.sorted { a, b in
                let r = a.name.localizedStandardCompare(b.name)
                if r == .orderedSame { return a.id < b.id }
                return asc ? r == .orderedAscending : r == .orderedDescending
            }
        case .date: return items.sorted { cmp($0.dateAdded, $1.dateAdded, $0, $1) }
        case .created: return items.sorted { cmp($0.date, $1.date, $0, $1) }
        case .size: return items.sorted { cmp($0.size, $1.size, $0, $1) }
        case .duration:
            let d = Dictionary(items.map { ($0.id, duration($0)) }, uniquingKeysWith: { a, _ in a })
            return items.sorted { cmp(d[$0.id] ?? 0, d[$1.id] ?? 0, $0, $1) }
        }
    }
    /// Drops repeats of the same video seen through two sources (e.g. Files and Photos): same name
    /// (case-insensitive, no extension) and, when both are known, same size and duration (±1s). First wins.
    static func dedupe(_ items: [MediaItem], duration: (MediaItem) -> Double? = { $0.duration }) -> [MediaItem] {
        var seen: [String: [MediaItem]] = [:]
        var out: [MediaItem] = []
        for m in items {
            let k = m.name.lowercased()
            let dupe = (seen[k] ?? []).contains { o in
                let sizeOK = o.size == 0 || m.size == 0 || o.size == m.size
                let da = duration(o), db = duration(m)
                let durOK = da == nil || db == nil || abs((da ?? 0) - (db ?? 0)) <= 1
                return sizeOK && durOK
            }
            if dupe { continue }
            seen[k, default: []].append(m); out.append(m)
        }
        return out
    }
    /// Pairs app copies (e.g. old "From Photos" imports) with the Photos asset of the same file name.
    static func matchCopies(_ copies: [MediaItem], to photos: [MediaItem]) -> [URL: URL] {
        var byName: [String: URL] = [:]
        for p in photos { byName[p.fileName.lowercased()] = byName[p.fileName.lowercased()] ?? p.url }
        var out: [URL: URL] = [:]
        for c in copies {
            if let u = byName[c.fileName.lowercased()] { out[c.url] = u; continue }
            // PhotosPicker may have added " (2)" on name clashes
            let stripped = c.name.replacingOccurrences(of: #" \(\d+\)$"#, with: "", options: .regularExpression) + "." + c.url.pathExtension
            if let u = byName[stripped.lowercased()] { out[c.url] = u }
        }
        return out
    }
}

/// Friendly titles for files whose names are machine ids (e.g. Photos "3F2504E0-4F89-….MOV").
enum DisplayName {
    private static let uuidRegex = try! NSRegularExpression(pattern: "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}", options: [.caseInsensitive])
    private static let hexRegex = try! NSRegularExpression(pattern: "^[0-9a-f]{24,}$", options: [.caseInsensitive])
    static func looksLikeID(_ name: String) -> Bool {
        let r = NSRange(name.startIndex..., in: name)
        return uuidRegex.firstMatch(in: name, range: r) != nil || hexRegex.firstMatch(in: name, range: r) != nil
    }
    static let formatter: DateFormatter = {
        let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .short; return f
    }()
    static func title(name: String, date: Date?) -> String {
        guard looksLikeID(name) else { return name }
        guard let d = date, d != .distantPast else { return "Video" }
        return "Video · " + formatter.string(from: d)
    }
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
    /// Stores many durations with one write (Photos scan). Only fills unknown ones.
    func setDurations(_ list: [(URL, Double)]) {
        var changed = false
        for (u, v) in list where v.isFinite && v > 0 {
            let k = Self.key(u)
            if durations[k] == nil { durations[k] = v; changed = true }
        }
        if changed { d.set(durations, forKey: "vp.durations") }
    }
    /// Re-points progress/history keys when a linked folder's resolved path changes.
    func remapPrefix(from old: String, to new: String) {
        guard old != new, !old.isEmpty else { return }
        func m(_ k: String) -> String { k.hasPrefix(old) ? new + k.dropFirst(old.count) : k }
        positions = Dictionary(positions.map { (m($0.key), $0.value) }, uniquingKeysWith: { a, _ in a })
        durations = Dictionary(durations.map { (m($0.key), $0.value) }, uniquingKeysWith: { a, _ in a })
        lastPlayed = Dictionary(lastPlayed.map { (m($0.key), $0.value) }, uniquingKeysWith: { a, _ in a })
        recents = recents.map(m)
        d.set(positions, forKey: "vp.positions"); d.set(durations, forKey: "vp.durations")
        d.set(recents, forKey: "vp.recents"); d.set(lastPlayed, forKey: "vp.lastPlayed")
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
    func removeRecents(keys: Set<String>) {
        recents.removeAll { keys.contains($0) }
        d.set(recents, forKey: "vp.recents")
    }
    func removeRecent(_ url: URL) {
        recents.removeAll { $0 == Self.key(url) }
        d.set(recents, forKey: "vp.recents")
    }
    func clearRecents() { recents = []; d.set(recents, forKey: "vp.recents") }
    /// Drops everything remembered about deleted videos (resume position, duration, history).
    func forget(keys: Set<String>) {
        guard !keys.isEmpty else { return }
        for k in keys { positions[k] = nil; durations[k] = nil; lastPlayed[k] = nil }
        recents.removeAll { keys.contains($0) }
        d.set(positions, forKey: "vp.positions"); d.set(durations, forKey: "vp.durations")
        d.set(recents, forKey: "vp.recents"); d.set(lastPlayed, forKey: "vp.lastPlayed")
    }
    func hasRecord(_ url: URL) -> Bool {
        let k = Self.key(url)
        return positions[k] != nil || durations[k] != nil || lastPlayed[k] != nil || recents.contains(k)
    }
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
    @AppStorage("set.sortAsc") var sortAscending: Bool = false
    @AppStorage("set.sourceFilter") var sourceFilterRaw: String = SourceFilter.all.rawValue
    /// Default: right half = brightness, left half = volume. When true, swapped.
    @AppStorage("set.swapGestures") var swapGestureSides: Bool = false
    /// New key (Dec 2026) so Auto PiP is ON for everyone again, whatever an older build saved.
    @AppStorage("set.autoPiP.v2") var autoPiP: Bool = true
    /// VLC (MKV etc.) renders through a PiP-capable layer so it can float when leaving the app.
    @AppStorage("set.vlcPiP") var vlcPiP: Bool = true
    @AppStorage("set.desktopTerabox") var teraboxDesktopMode: Bool = false
    /// Show a video only once when it is both in Files and in Photos.
    @AppStorage("set.hideDuplicates") var hideDuplicates: Bool = false
    /// HDR video (iPhone HLG / Dolby Vision) shown in HDR. Off = AVFoundation tone-maps it to SDR (BT.709).
    @AppStorage("set.hdrVideo") var hdrVideo: Bool = true
}

enum SortMode: String, CaseIterable, Identifiable {
    // raw "Date" kept for saved-settings compatibility; it means date added
    case name = "Name", date = "Date", created = "Created", size = "Size", duration = "Duration"
    var id: String { rawValue }
    var label: String {
        switch self { case .name: return "Name"; case .date: return "Date added"; case .created: return "Date created"; case .size: return "Size"; case .duration: return "Duration" }
    }
    /// Name sorts A→Z by default; everything else newest/largest/longest first.
    var defaultAscending: Bool { self == .name }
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

/// File-type filter: All / Video / Audio plus optional specific formats (MKV, MP4, MP3…). Remembered per screen.
struct TypeFilter: Codable, Equatable {
    enum Kind: String, Codable, CaseIterable, Identifiable { case all = "All", video = "Video", audio = "Audio"; var id: String { rawValue } }
    var kind: Kind = .all
    var formats: Set<String> = []   // lowercased extensions; empty = any format of `kind`

    var isActive: Bool { kind != .all || !formats.isEmpty }

    static func ext(_ url: URL) -> String { url.pathExtension.lowercased() }

    func matches(_ url: URL) -> Bool {
        let e = Self.ext(url)
        switch kind {
        case .all: break
        case .video: if MediaFormats.isAudio(url) { return false }
        case .audio: if !MediaFormats.isAudio(url) { return false }
        }
        return formats.isEmpty || formats.contains(e)
    }
    func apply(_ items: [MediaItem]) -> [MediaItem] { isActive ? items.filter { matches($0.url) } : items }

    /// Formats present in `items` (restricted to `kind`), with counts, most common first.
    func availableFormats(in items: [MediaItem]) -> [(ext: String, count: Int)] {
        var c: [String: Int] = [:]
        for m in items {
            switch kind {
            case .all: break
            case .video: if MediaFormats.isAudio(m.url) { continue }
            case .audio: if !MediaFormats.isAudio(m.url) { continue }
            }
            let e = Self.ext(m.url); if !e.isEmpty { c[e, default: 0] += 1 }
        }
        return c.map { ($0.key, $0.value) }.sorted { $0.count != $1.count ? $0.count > $1.count : $0.ext < $1.ext }
    }

    /// Short header label, nil when no filter ("MKV", "MP4, MKV", "Audio", "Video · MKV +2").
    var label: String? {
        guard isActive else { return nil }
        let f = formats.sorted().map { $0.uppercased() }
        if f.isEmpty { return kind.rawValue }
        let shown = f.count <= 2 ? f.joined(separator: ", ") : "\(f[0]) +\(f.count - 1)"
        return shown
    }

    static func load(_ key: String) -> TypeFilter {
        guard let d = UserDefaults.standard.data(forKey: "vp.typeFilter." + key), let f = try? JSONDecoder().decode(TypeFilter.self, from: d) else { return TypeFilter() }
        return f
    }
    func save(_ key: String) {
        if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: "vp.typeFilter." + key) }
    }
}
