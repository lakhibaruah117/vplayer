import Foundation
import SwiftUI
import Combine

struct LinkedFolder: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
    var bookmark: Data
}

struct Playlist: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
    var items: [String] // PlaybackStore keys / absolute URL strings
    var created: Date = Date()
}

final class LibraryStore: ObservableObject {
    static let shared = LibraryStore()

    @Published var allItems: [MediaItem] = []
    @Published var linkedFolders: [LinkedFolder] = []
    @Published var playlists: [Playlist] = []
    @Published var storageUsed: Int64 = 0
    @Published var refreshToken = UUID()

    private var resolvedLinked: [UUID: URL] = [:]
    private let fm = FileManager.default

    private init() {
        _ = Paths.downloads; _ = Paths.terabox; _ = Paths.imported
        loadLinked()
        loadPlaylists()
        refresh()
    }

    // MARK: Scanning
    func refresh() {
        DispatchQueue.global(qos: .userInitiated).async {
            var items: [MediaItem] = []
            var total: Int64 = 0
            let roots = [Paths.documents] + self.resolvedLinked.values
            for root in roots {
                guard let en = self.fm.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey, .creationDateKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
                for case let url as URL in en {
                    if url.path.contains("/.Trash") || url.lastPathComponent == "Inbox" { continue }
                    if MediaFormats.isMedia(url) {
                        let m = MediaItem(url: url)
                        items.append(m)
                        if root == Paths.documents { total += m.size }
                    }
                }
            }
            DispatchQueue.main.async {
                self.allItems = items
                self.storageUsed = total
                self.refreshToken = UUID()
            }
        }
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

    func sorted(_ items: [MediaItem], by mode: SortMode) -> [MediaItem] {
        switch mode {
        case .name: return items.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .date: return items.sorted { $0.date > $1.date }
        case .size: return items.sorted { $0.size > $1.size }
        case .duration:
            let ps = PlaybackStore.shared
            return items.sorted { (ps.duration($0.url) ?? 0) > (ps.duration($1.url) ?? 0) }
        }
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
        for u in urls { try? fm.removeItem(at: u); PlaybackStore.shared.removeRecent(u); Thumbnails.shared.forget(u) }
        refresh()
    }
    func createFolder(named: String, in dir: URL) {
        Paths.ensure(Paths.unique(in: dir, name: named.isEmpty ? "New Folder" : named))
        refresh()
    }
    func move(_ urls: [URL], to dir: URL) {
        for u in urls {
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

    // MARK: Linked folders (security-scoped bookmarks)
    func addLinkedFolder(_ url: URL) {
        _ = url.startAccessingSecurityScopedResource() // kept open while linked
        guard let data = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) else { return }
        let lf = LinkedFolder(name: url.lastPathComponent, bookmark: data)
        linkedFolders.append(lf)
        resolvedLinked[lf.id] = url
        saveLinked(); refresh()
    }
    func removeLinked(_ lf: LinkedFolder) {
        if let u = resolvedLinked[lf.id] { u.stopAccessingSecurityScopedResource() }
        resolvedLinked[lf.id] = nil
        linkedFolders.removeAll { $0.id == lf.id }
        saveLinked(); refresh()
    }
    func url(for lf: LinkedFolder) -> URL? { resolvedLinked[lf.id] }
    func isLinkedRoot(_ url: URL) -> Bool { resolvedLinked.values.contains { url.path.hasPrefix($0.path) } }

    private func loadLinked() {
        guard let data = UserDefaults.standard.data(forKey: "vp.linked"),
              let list = try? JSONDecoder().decode([LinkedFolder].self, from: data) else { return }
        var updated: [LinkedFolder] = []
        for var lf in list {
            var stale = false
            if let u = try? URL(resolvingBookmarkData: lf.bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) {
                _ = u.startAccessingSecurityScopedResource()
                if stale, let nd = try? u.bookmarkData() { lf.bookmark = nd }
                resolvedLinked[lf.id] = u
            }
            updated.append(lf)
        }
        linkedFolders = updated
        saveLinked()
    }
    private func saveLinked() {
        if let d = try? JSONEncoder().encode(linkedFolders) { UserDefaults.standard.set(d, forKey: "vp.linked") }
    }

    // MARK: Playlists
    private func loadPlaylists() {
        if let d = UserDefaults.standard.data(forKey: "vp.playlists"), let p = try? JSONDecoder().decode([Playlist].self, from: d) { playlists = p }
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
