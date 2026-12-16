import Foundation
import SwiftUI
import Combine

/// A folder or single file linked in place from Files (security-scoped bookmark, never copied).
struct LinkedFolder: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
    var bookmark: Data
    var isFile: Bool? = nil      // nil/false = folder (older saves were folders only)
    var lastPath: String? = nil  // last resolved path, used to re-point history/playlists if it moves
    var linksFile: Bool { isFile ?? false }
}

/// What the app itself stores on the phone.
struct StorageBreakdown: Equatable {
    var downloads: Int64 = 0, downloadsCount = 0        // Downloads + Terabox Downloads (real files only the app has)
    var imported: Int64 = 0, importedCount = 0          // Imported + From Photos copies (duplicates of files elsewhere)
    var fromPhotos: Int64 = 0, fromPhotosCount = 0      // subset of imported: old copies of Photos videos
    var other: Int64 = 0, otherCount = 0                // files in your own VPlayer folders
    var total: Int64 { downloads + imported + other }
}

struct Playlist: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
    var items: [String] // PlaybackStore keys / absolute URL strings
    var created: Date = Date()
}

final class LibraryStore: ObservableObject {
    static let shared = LibraryStore()

    /// Everything: Photos library videos + linked Files + the app's own folders.
    @Published var allItems: [MediaItem] = [] { didSet { itemIndex = Dictionary(allItems.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }) } }
    private var itemIndex: [String: MediaItem] = [:]
    /// The library entry for a URL (file or Photos asset), if known.
    func item(for url: URL) -> MediaItem? { itemIndex[MediaItem(remote: url).id] }
    /// Friendly title for any URL (Photos UUID names become the recording date/time).
    func displayName(for url: URL) -> String {
        if let m = item(for: url) { return m.displayName }
        let n = url.deletingPathExtension().lastPathComponent
        return DisplayName.title(name: n.removingPercentEncoding ?? n, date: nil)
    }
    @Published var isRefreshing = false
    @Published var fileItems: [MediaItem] = []
    @Published var linkedFolders: [LinkedFolder] = []
    @Published var playlists: [Playlist] = []
    @Published var storage = StorageBreakdown()
    @Published var refreshToken = UUID()
    var storageUsed: Int64 { storage.total }

    private var resolvedLinked: [UUID: URL] = [:]
    /// Monotonic scan id: overlapping refreshes (launch, foreground, pull-to-refresh, tests) finish out of
    /// order on a slow device, and an older scan must never overwrite a newer one's results.
    private var refreshGeneration = 0
    private let refreshGenerationLock = NSLock()
    private let fm = FileManager.default
    private var photoSub: AnyCancellable?

    private init() {
        _ = Paths.downloads; _ = Paths.terabox; _ = Paths.imported
        loadLinked()
        loadPlaylists()
        photoSub = PhotosLibrary.shared.$items.receive(on: DispatchQueue.main).sink { [weak self] p in
            guard let self else { return }
            self.allItems = LibraryQuery.merge([self.fileItems, p])
            self.refreshToken = UUID()
        }
        refresh()
    }

    var photoItems: [MediaItem] { PhotosLibrary.shared.items }

    // MARK: Scanning
    /// Rescans everything: re-resolves linked folders, the app's folders, linked Files folders and the Photos library.
    func refreshAll(completion: (() -> Void)? = nil) {
        PhotosLibrary.shared.refreshStatus()
        PhotosLibrary.shared.reload()
        refresh(completion: completion)
    }
    /// async variant for `.refreshable` (keeps the spinner until the scan is done).
    func rescan() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { self.refreshAll { c.resume() } }
        }
    }

    func refresh(completion: (() -> Void)? = nil) {
        refreshGenerationLock.lock(); refreshGeneration += 1; let generation = refreshGeneration; refreshGenerationLock.unlock()
        resolveMissingLinks()
        isRefreshing = true
        let linked = linkedFolders.compactMap { lf in resolvedLinked[lf.id].map { (lf, $0) } }
        DispatchQueue.global(qos: .userInitiated).async {
            var items: [MediaItem] = []
            var st = StorageBreakdown()
            // 1. App's own folders (counts toward app storage)
            let docs = Paths.documents
            if let en = self.fm.enumerator(at: docs, includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey, .creationDateKey, .addedToDirectoryDateKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
                for case let url as URL in en {
                    if url.lastPathComponent == "Inbox" || url.lastPathComponent == ".Trash" { en.skipDescendants(); continue }
                    let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
                    if vals?.isDirectory == true { continue }
                    let size = Int64(vals?.fileSize ?? 0)
                    let kind = Self.storageKind(url)
                    switch kind {
                    case .downloads: st.downloads += size; st.downloadsCount += 1
                    case .imported, .fromPhotos:
                        st.imported += size; st.importedCount += 1
                        if kind == .fromPhotos { st.fromPhotos += size; st.fromPhotosCount += 1 }
                    case .other: st.other += size; st.otherCount += 1
                    }
                    if MediaFormats.isMedia(url) { items.append(MediaItem(url: url)) }
                }
            }
            // 2. Linked Files folders (recursive) and files — read in place, no space used
            for (lf, root) in linked {
                if lf.linksFile {
                    if self.fm.fileExists(atPath: root.path) { items.append(MediaItem(url: root)) }
                    continue
                }
                // Walk with contentsOfDirectory (the same call the folder browser uses, which works for every
                // Files location); NSDirectoryEnumerator can come back empty for some file-provider folders.
                for url in Self.mediaFiles(under: root) {
                    var m = MediaItem(url: url)
                    m.source = .linked
                    items.append(m)
                }
            }
            let files = LibraryQuery.merge([items])
            DispatchQueue.main.async {
                self.refreshGenerationLock.lock(); let isLatest = generation == self.refreshGeneration; self.refreshGenerationLock.unlock()
                guard isLatest else { completion?(); return }
                self.fileItems = files
                self.allItems = LibraryQuery.merge([files, PhotosLibrary.shared.items])
                self.storage = st
                self.refreshToken = UUID()
                self.isRefreshing = false
                completion?()
            }
        }
    }

    /// Recursive list of media files under `root` (hidden files and packages skipped, max depth 12).
    static func mediaFiles(under root: URL, depth: Int = 0) -> [URL] {
        guard depth < 12, let list = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey], options: [.skipsHiddenFiles]) else { return [] }
        var out: [URL] = []
        for u in list {
            let v = try? u.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            if v?.isDirectory == true {
                if v?.isPackage != true { out += mediaFiles(under: u, depth: depth + 1) }
            } else if MediaFormats.isMedia(u) { out.append(u) }
        }
        return out
    }

    enum StorageKind { case downloads, imported, fromPhotos, other }
    static func storageKind(_ url: URL) -> StorageKind {
        let p = Paths.norm(url.standardizedFileURL.path), docs = Paths.norm(Paths.documents.standardizedFileURL.path)
        guard p.hasPrefix(docs + "/") else { return .other }
        let top = String(p.dropFirst(docs.count + 1)).split(separator: "/").first.map(String.init) ?? ""
        switch top {
        case "Downloads", "Terabox Downloads": return .downloads
        case "Imported", "Inbox": return .imported
        case "From Photos": return .fromPhotos
        default: return .other
        }
    }

    // MARK: Copies cleanup (no more duplicate storage)
    /// Old copies of Photos videos (the "From Photos" folder).
    func fromPhotosCopies() -> [MediaItem] { fileItems.filter { Self.storageKind($0.url) == .fromPhotos } }

    /// Deletes app copies. Old "From Photos" copies are re-pointed to the matching Photos asset first,
    /// so watch progress and playlists carry over. Returns bytes freed.
    @discardableResult
    func removeCopies(includeImported: Bool) -> Int64 {
        var dirs = [Paths.documents.appendingPathComponent("From Photos")]
        if includeImported { dirs += [Paths.imported, Paths.documents.appendingPathComponent("Inbox")] }
        let copies = fromPhotosCopies()
        let matches = LibraryQuery.matchCopies(copies, to: PhotosLibrary.shared.items)
        for (copy, photo) in matches {
            PlaybackStore.shared.rename(from: copy, to: photo)
            replaceInPlaylists(old: copy, new: photo)
        }
        var freed: Int64 = 0
        var removedKeys = Set<String>()
        for dir in dirs {
            guard let en = fm.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey], options: []) else { continue }
            for case let u as URL in en {
                let v = try? u.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
                if v?.isDirectory == true { continue }
                freed += Int64(v?.fileSize ?? 0)
                removedKeys.insert(PlaybackStore.key(u))
                Thumbnails.shared.forget(u)
            }
            if let kids = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) { kids.forEach { try? fm.removeItem(at: $0) } }
        }
        try? fm.removeItem(at: Paths.documents.appendingPathComponent("From Photos"))
        // drop dead references
        PlaybackStore.shared.removeRecents(keys: removedKeys)
        for i in playlists.indices { playlists[i].items.removeAll { removedKeys.contains($0) } }
        savePlaylists()
        refresh()
        return freed
    }

    func contents(of dir: URL, hideEmptyLinked: Bool = false) -> (folders: [FolderItem], files: [MediaItem]) {
        let access = dir.startAccessingSecurityScopedResource()
        defer { if access && !isLinkedRoot(dir) { dir.stopAccessingSecurityScopedResource() } }
        guard let list = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return ([], []) }
        var folders: [FolderItem] = []; var files: [MediaItem] = []
        for u in list {
            let isDir = (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir { if u.lastPathComponent != "Inbox" { folders.append(FolderItem(url: u)) } }
            else if MediaFormats.isMedia(u) { files.append(MediaItem(url: u)) }
        }
        // Inside folders linked from Files, subfolders without any video/audio (e.g. code projects) are just noise.
        if hideEmptyLinked && MediaSource.classify(dir) == .linked { folders.removeAll { videoCount(in: $0.url) == 0 } }
        folders.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return (folders, files)
    }

    /// Media files under `dir` (recursive), taken from the last library scan so it matches what All Videos shows.
    func videoCount(in dir: URL) -> Int {
        let root = Paths.norm(dir.standardizedFileURL.path) + "/"
        let fromScan = fileItems.filter { $0.url.isFileURL && Paths.norm($0.url.standardizedFileURL.path).hasPrefix(root) }.count
        if fromScan > 0 || !fileItems.isEmpty { return fromScan }
        return videoCountOnDisk(in: dir)
    }
    func videoCountOnDisk(in dir: URL) -> Int {
        guard let en = fm.enumerator(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return 0 }
        var n = 0
        for case let u as URL in en where MediaFormats.isMedia(u) { n += 1 }
        return n
    }

    func sorted(_ items: [MediaItem], by mode: SortMode, ascending: Bool? = nil) -> [MediaItem] {
        let ps = PlaybackStore.shared
        return LibraryQuery.sort(items, by: mode, ascending: ascending) { $0.duration ?? ps.duration($0.url) ?? 0 }
    }

    // MARK: File ops
    func rename(_ item: MediaItem, to newName: String) {
        let ext = item.url.pathExtension
        let name = newName.hasSuffix(".\(ext)") ? newName : newName + (ext.isEmpty ? "" : ".\(ext)")
        let dest = Paths.unique(in: item.url.deletingLastPathComponent(), name: name)
        do {
            try fm.moveItem(at: item.url, to: dest)
            PlaybackStore.shared.rename(from: item.url, to: dest)
            replaceInPlaylists(old: item.url, new: dest)
            Thumbnails.shared.forget(item.url)
        } catch { print("rename failed", error) }
        refresh()
    }
    func renameFolder(_ f: FolderItem, to newName: String) {
        let dest = Paths.unique(in: f.url.deletingLastPathComponent(), name: newName)
        try? fm.moveItem(at: f.url, to: dest)
        refresh()
    }
    func delete(_ urls: [URL]) {
        for u in urls where u.isFileURL {
            // a single linked file: just unlink it — never delete the user's original in Files
            if let lf = linkedFolders.first(where: { $0.linksFile && resolvedLinked[$0.id]?.standardizedFileURL == u.standardizedFileURL }) { removeLinked(lf); continue }
            try? fm.removeItem(at: u); PlaybackStore.shared.removeRecent(u); Thumbnails.shared.forget(u)
        }
        refresh()
    }
    // MARK: Permanent delete (All Videos, Linked Files)
    /// Permanently deletes videos: Photos assets via PhotoKit (one system prompt, Recently Deleted),
    /// files via a coordinated delete. Network items are skipped. Completion on main with an error message, if any.
    func deletePermanently(_ urls: [URL], completion: ((String?) -> Void)? = nil) {
        let plan = DeletePlan(urls)
        let fileResult = deleteFilesPermanently(plan.files)
        var errors = fileResult.failed.map { "\($0.0.lastPathComponent): \($0.1)" }
        if !plan.unsupported.isEmpty { errors.append("Network videos can't be deleted from VPlayer.") }
        guard !plan.photos.isEmpty else {
            completion?(errors.isEmpty ? nil : errors.joined(separator: "\n"))
            return
        }
        PhotosLibrary.shared.deleteAssets(plan.photos) { [weak self] done, err in
            guard let self else { return }
            if !done.isEmpty {
                PhotosLibrary.shared.drop(Set(done))
                self.forgetDeleted(done)
                PhotosLibrary.shared.reload()
            }
            if let err { errors.append(err) }
            completion?(errors.isEmpty ? nil : errors.joined(separator: "\n"))
        }
    }

    /// Deletes the actual files (linked folders/files, Downloads, Imported, app folders) with NSFileCoordinator,
    /// inside security-scoped access. Bookkeeping is cleaned for every file that is gone. Synchronous.
    @discardableResult
    func deleteFilesPermanently(_ urls: [URL]) -> (deleted: [URL], failed: [(URL, String)]) {
        var deleted: [URL] = [], failed: [(URL, String)] = []
        for u in urls where u.isFileURL {
            Thumbnails.shared.purge(u)
            let access = u.startAccessingSecurityScopedResource()
            defer { if access { u.stopAccessingSecurityScopedResource() } }
            var coordErr: NSError?
            var opErr: Error?
            NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: u, options: .forDeleting, error: &coordErr) { target in
                do { try FileManager.default.removeItem(at: target) } catch { opErr = error }
            }
            if !fm.fileExists(atPath: u.path) {
                deleted.append(u)
            } else {
                let e = (opErr ?? coordErr) as NSError?
                let readOnly = e?.code == NSFileWriteNoPermissionError || e?.code == NSFileWriteVolumeReadOnlyError || e?.code == 513
                failed.append((u, readOnly ? "This location is read-only, so the file can't be deleted from VPlayer. Delete it in the Files app." : (e?.localizedDescription ?? "Couldn't delete the file.")))
            }
        }
        if !deleted.isEmpty {
            // a deleted linked file no longer needs its link
            let gone = Set(deleted.map { $0.standardizedFileURL.path })
            for lf in linkedFolders where lf.linksFile {
                if let r = resolvedLinked[lf.id], gone.contains(r.standardizedFileURL.path) {
                    r.stopAccessingSecurityScopedResource()
                    resolvedLinked[lf.id] = nil
                    linkedFolders.removeAll { $0.id == lf.id }
                }
            }
            saveLinked()
            forgetDeleted(deleted)
            refresh()
        }
        return (deleted, failed)
    }

    /// Removes every trace of deleted videos: library lists, playlists, resume positions/history, thumbnails,
    /// and tells the player (Up Next / now playing) via `.vpMediaDeleted`.
    func forgetDeleted(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let keys = Set(urls.map(PlaybackStore.key))
        let ids = Set(urls.map { MediaItem(remote: $0).id })
        PlaybackStore.shared.forget(keys: keys)
        var changed = false
        for i in playlists.indices {
            let before = playlists[i].items.count
            playlists[i].items.removeAll { keys.contains($0) }
            if playlists[i].items.count != before { changed = true }
        }
        if changed { savePlaylists() }
        urls.forEach { Thumbnails.shared.forget($0) }
        fileItems.removeAll { ids.contains($0.id) }
        allItems.removeAll { ids.contains($0.id) }
        refreshToken = UUID()
        NotificationCenter.default.post(name: .vpMediaDeleted, object: nil, userInfo: ["urls": urls])
    }

    /// Size of a linked file (from the library scan, else the file system).
    func size(of url: URL) -> Int64 {
        if let m = item(for: url), m.size > 0 { return m.size }
        return Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    func createFolder(named: String, in dir: URL) {
        Paths.ensure(Paths.unique(in: dir, name: named.isEmpty ? "New Folder" : named))
        refresh()
    }
    func move(_ urls: [URL], to dir: URL) {
        for u in urls where u.isFileURL && Paths.norm(u.path).hasPrefix(Paths.norm(Paths.documents.path)) {
            let dest = Paths.unique(in: dir, name: u.lastPathComponent)
            if (try? fm.moveItem(at: u, to: dest)) != nil {
                PlaybackStore.shared.rename(from: u, to: dest)
                replaceInPlaylists(old: u, new: dest)
            }
        }
        refresh()
    }
    func allFolders() -> [URL] {
        var out = [Paths.documents]
        if let en = fm.enumerator(at: Paths.documents, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            for case let u as URL in en where ((try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false) && u.lastPathComponent != "Inbox" { out.append(u) }
        }
        return out
    }

    // MARK: Linked folders & files (security-scoped bookmarks — read in place, never copied)
    func addLinkedFolder(_ url: URL) { link(url, isFile: false) }

    /// Links files picked in Files / opened in place. Returns the URLs to play.
    @discardableResult
    func linkFiles(_ urls: [URL]) -> [URL] {
        var out: [URL] = []
        for u in urls { if let r = link(u, isFile: true) { out.append(r) } }
        return out
    }

    @discardableResult
    private func link(_ url: URL, isFile: Bool) -> URL? {
        let access = url.startAccessingSecurityScopedResource() // kept open while linked
        let std = url.standardizedFileURL
        // already linked (directly, or inside a linked folder)?
        for (id, u) in resolvedLinked {
            let lp = u.standardizedFileURL.path
            let isLinkedFile = linkedFolders.first { $0.id == id }?.linksFile ?? false
            if lp == std.path || (!isLinkedFile && std.path.hasPrefix(lp + "/")) {
                if access { url.stopAccessingSecurityScopedResource() }
                return u.standardizedFileURL.path == std.path ? u : url
            }
        }
        guard let data = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) else {
            if access { url.stopAccessingSecurityScopedResource() }
            return nil
        }
        let lf = LinkedFolder(name: url.lastPathComponent, bookmark: data, isFile: isFile, lastPath: std.path)
        linkedFolders.append(lf)
        resolvedLinked[lf.id] = url
        saveLinked(); refresh()
        return url
    }
    func removeLinked(_ lf: LinkedFolder) {
        if let u = resolvedLinked[lf.id] { u.stopAccessingSecurityScopedResource() }
        resolvedLinked[lf.id] = nil
        linkedFolders.removeAll { $0.id == lf.id }
        saveLinked(); refresh()
    }
    func url(for lf: LinkedFolder) -> URL? { resolvedLinked[lf.id] }
    /// Videos found under a linked folder in the last scan.
    func videoCount(linked lf: LinkedFolder) -> Int {
        guard let u = resolvedLinked[lf.id] else { return 0 }
        let root = Paths.norm(u.standardizedFileURL.path)
        return fileItems.filter { $0.url.isFileURL && Paths.norm($0.url.standardizedFileURL.path).hasPrefix(root + "/") }.count
    }
    func isLinkedRoot(_ url: URL) -> Bool { resolvedLinked.values.contains { url.path.hasPrefix($0.path) } }
    var linkedFileEntries: [LinkedFolder] { linkedFolders.filter(\.linksFile) }
    var linkedFolderEntries: [LinkedFolder] { linkedFolders.filter { !$0.linksFile } }

    /// Bookmarks that could not be resolved at launch (e.g. the file provider was not ready) are retried on every refresh.
    private func resolveMissingLinks() {
        var changed = false
        for i in linkedFolders.indices where resolvedLinked[linkedFolders[i].id] == nil {
            if let r = Self.resolve(linkedFolders[i]) { resolvedLinked[r.1.id] = r.0; linkedFolders[i] = r.1; changed = true }
        }
        if changed { saveLinked() }
    }

    /// Resolves a bookmark and starts security-scoped access, kept open for as long as the app runs
    /// (scanning, thumbnails and playback all read through it). iOS has no `.withSecurityScope` option:
    /// bookmarks made from a document-picker URL carry the scope implicitly, so options are [].
    static func resolve(_ link: LinkedFolder) -> (URL, LinkedFolder)? {
        var lf = link
        var stale = false
        guard let u = try? URL(resolvingBookmarkData: lf.bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
        _ = u.startAccessingSecurityScopedResource()
        if stale, let nd = try? u.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) { lf.bookmark = nd }
        return (u, lf)
    }

    private func loadLinked() {
        guard let data = UserDefaults.standard.data(forKey: "vp.linked"),
              let list = try? JSONDecoder().decode([LinkedFolder].self, from: data) else { return }
        var updated: [LinkedFolder] = []
        for var lf in list {
            if let r = Self.resolve(lf) {
                let u = r.0
                lf = r.1
                let newPath = u.standardizedFileURL.path
                if let old = lf.lastPath, old != newPath {
                    // the folder/file moved: keep its history and playlist entries
                    PlaybackStore.shared.remapPrefix(from: old, to: newPath)
                    pendingRemaps.append((old, newPath))
                }
                lf.lastPath = newPath
                resolvedLinked[lf.id] = u
            }
            updated.append(lf)
        }
        linkedFolders = updated
        saveLinked()
    }
    private var pendingRemaps: [(String, String)] = []
    func saveLinked() {
        if let d = try? JSONEncoder().encode(linkedFolders) { UserDefaults.standard.set(d, forKey: "vp.linked") }
    }

    // MARK: Playlists
    private func loadPlaylists() {
        if let d = UserDefaults.standard.data(forKey: "vp.playlists"), let p = try? JSONDecoder().decode([Playlist].self, from: d) { playlists = p }
        if !pendingRemaps.isEmpty {
            for (old, new) in pendingRemaps {
                for i in playlists.indices { playlists[i].items = playlists[i].items.map { $0.hasPrefix(old) ? new + $0.dropFirst(old.count) : $0 } }
            }
            pendingRemaps = []
            savePlaylists()
        }
    }
    func savePlaylists() {
        if let d = try? JSONEncoder().encode(playlists) { UserDefaults.standard.set(d, forKey: "vp.playlists") }
    }
    @discardableResult
    func createPlaylist(_ name: String, with urls: [URL] = []) -> Playlist {
        let p = Playlist(name: name.isEmpty ? "Playlist \(playlists.count + 1)" : name, items: urls.map(PlaybackStore.key))
        playlists.append(p); savePlaylists(); return p
    }
    func renamePlaylist(_ id: UUID, to name: String) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[i].name = name; savePlaylists()
    }
    func deletePlaylist(_ id: UUID) { playlists.removeAll { $0.id == id }; savePlaylists() }
    /// Adds videos (skipping ones already in it). Returns how many were added.
    @discardableResult
    func add(_ urls: [URL], toPlaylist id: UUID) -> Int {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return 0 }
        var n = 0
        for u in urls { let k = PlaybackStore.key(u); if !playlists[i].items.contains(k) { playlists[i].items.append(k); n += 1 } }
        savePlaylists()
        return n
    }
    func contains(_ urls: [URL], inPlaylist p: Playlist) -> Bool {
        !urls.isEmpty && urls.allSatisfy { p.items.contains(PlaybackStore.key($0)) }
    }
    func removeItems(at offsets: IndexSet, fromPlaylist id: UUID) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[i].items.remove(atOffsets: offsets); savePlaylists()
    }
    func moveItems(from: IndexSet, to: Int, inPlaylist id: UUID) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[i].items.move(fromOffsets: from, toOffset: to); savePlaylists()
    }
    func urls(of p: Playlist) -> [URL] {
        p.items.compactMap { k in
            if k.hasPrefix("~D") { return URL(fileURLWithPath: k.replacingOccurrences(of: "~D", with: Paths.documents.path)) }
            if k.hasPrefix("/") { return URL(fileURLWithPath: k) }
            return URL(string: k)
        }
    }
    private func replaceInPlaylists(old: URL, new: URL) {
        let a = PlaybackStore.key(old), b = PlaybackStore.key(new)
        for i in playlists.indices { playlists[i].items = playlists[i].items.map { $0 == a ? b : $0 } }
        savePlaylists()
    }
}

extension Notification.Name {
    /// Posted after videos were permanently deleted. userInfo["urls"]: [URL]
    static let vpMediaDeleted = Notification.Name("vpMediaDeleted")
}

/// Splits a delete request by where each video lives (unit-tested).
struct DeletePlan: Equatable {
    var photos: [URL] = []
    var files: [URL] = []
    var unsupported: [URL] = []   // network streams, Terabox links
    init(_ urls: [URL]) {
        for u in urls {
            if u.isPhotoAsset { photos.append(u) }
            else if u.isFileURL { files.append(u) }
            else { unsupported.append(u) }
        }
    }
    static func canDelete(_ url: URL) -> Bool { url.isPhotoAsset || url.isFileURL }

    /// Confirmation text for the alert.
    static func message(for urls: [URL]) -> String {
        let p = DeletePlan(urls)
        let n = p.photos.count + p.files.count
        var s = n == 1 ? "This removes the video from your iPhone, not just VPlayer." : "This removes \(n) videos from your iPhone, not just VPlayer."
        if !p.photos.isEmpty { s += " Photos keeps \(p.photos.count == 1 && n == 1 ? "it" : "Photos videos") in Recently Deleted for 30 days." }
        if !p.files.isEmpty { s += p.photos.isEmpty ? " This can't be undone." : " Files are deleted for good." }
        return s
    }
}
