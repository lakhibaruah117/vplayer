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
    @Published var allItems: [MediaItem] = []
    @Published var fileItems: [MediaItem] = []
    @Published var linkedFolders: [LinkedFolder] = []
    @Published var playlists: [Playlist] = []
    @Published var storage = StorageBreakdown()
    @Published var refreshToken = UUID()
    var storageUsed: Int64 { storage.total }

    private var resolvedLinked: [UUID: URL] = [:]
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
    func refresh() {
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
                guard let en = self.fm.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey, .creationDateKey, .addedToDirectoryDateKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
                for case let url as URL in en where MediaFormats.isMedia(url) {
                    var m = MediaItem(url: url)
                    m.source = .linked
                    items.append(m)
                }
            }
            let files = LibraryQuery.merge([items])
            DispatchQueue.main.async {
                self.fileItems = files
                self.allItems = LibraryQuery.merge([files, PhotosLibrary.shared.items])
                self.storage = st
                self.refreshToken = UUID()
            }
        }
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

    func contents(of dir: URL) -> (folders: [FolderItem], files: [MediaItem]) {
        let access = dir.startAccessingSecurityScopedResource()
        defer { if access && !isLinkedRoot(dir) { dir.stopAccessingSecurityScopedResource() } }
        guard let list = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return ([], []) }
        var folders: [FolderItem] = []; var files: [MediaItem] = []
        for u in list {
            let isDir = (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir { if u.lastPathComponent != "Inbox" { folders.append(FolderItem(url: u)) } }
            else if MediaFormats.isMedia(u) { files.append(MediaItem(url: u)) }
        }
        folders.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return (folders, files)
    }

    func videoCount(in dir: URL) -> Int {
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
    func isLinkedRoot(_ url: URL) -> Bool { resolvedLinked.values.contains { url.path.hasPrefix($0.path) } }
    var linkedFileEntries: [LinkedFolder] { linkedFolders.filter(\.linksFile) }
    var linkedFolderEntries: [LinkedFolder] { linkedFolders.filter { !$0.linksFile } }

    private func loadLinked() {
        guard let data = UserDefaults.standard.data(forKey: "vp.linked"),
              let list = try? JSONDecoder().decode([LinkedFolder].self, from: data) else { return }
        var updated: [LinkedFolder] = []
        for var lf in list {
            var stale = false
            if let u = try? URL(resolvingBookmarkData: lf.bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) {
                _ = u.startAccessingSecurityScopedResource()
                if stale, let nd = try? u.bookmarkData() { lf.bookmark = nd }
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
    private func saveLinked() {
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
    private func savePlaylists() {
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
    func add(_ urls: [URL], toPlaylist id: UUID) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        for u in urls { let k = PlaybackStore.key(u); if !playlists[i].items.contains(k) { playlists[i].items.append(k) } }
        savePlaylists()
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
