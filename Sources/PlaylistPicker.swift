import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: Add to playlist (shared everywhere)

/// A request to add videos to a playlist, shown as a sheet by whichever view raised it.
struct PlaylistAddRequest: Identifiable {
    let id = UUID()
    let urls: [URL]
}

extension View {
    /// Presents the "Add to playlist" picker for `request`.
    func playlistPicker(_ request: Binding<PlaylistAddRequest?>, onDone: (() -> Void)? = nil) -> some View {
        sheet(item: request) { r in
            PlaylistPickerSheet(urls: r.urls, onDone: onDone)
                .environmentObject(LibraryStore.shared)
                .presentationDetents([.medium, .large])
        }
    }
}

/// Context-menu / menu item that opens the playlist picker.
struct AddToPlaylistButton: View {
    let urls: [URL]
    @Binding var request: PlaylistAddRequest?
    var body: some View {
        Button { request = PlaylistAddRequest(urls: urls) } label: { Label("Add to playlist…", systemImage: "text.badge.plus") }
            .accessibilityIdentifier("addToPlaylist")
    }
}

struct PlaylistPickerSheet: View {
    let urls: [URL]
    var onDone: (() -> Void)?
    @EnvironmentObject var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""
    @State private var added: String?
    @FocusState private var nameFocused: Bool

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 10) {
                        Image(systemName: "plus.rectangle.on.rectangle").foregroundColor(.accentVP)
                        TextField("New playlist…", text: $newName)
                            .focused($nameFocused)
                            .submitLabel(.done)
                            .onSubmit(createAndAdd)
                            .accessibilityIdentifier("newPlaylistInlineField")
                        Button("Create", action: createAndAdd)
                            .buttonStyle(.borderedProminent).tint(.accentVP).font(.footnote.weight(.semibold))
                            .accessibilityIdentifier("createPlaylistInline")
                    }
                } header: { Text(urls.count == 1 ? "Add 1 video" : "Add \(urls.count) videos") } footer: {
                    Text("Leave the name empty to call it “Playlist \(library.playlists.count + 1)”.")
                }
                if !library.playlists.isEmpty {
                    Section("Your playlists") {
                        ForEach(library.playlists) { p in
                            let already = library.contains(urls, inPlaylist: p)
                            Button { add(to: p) } label: {
                                HStack(spacing: 12) {
                                    if let first = library.urls(of: p).first { ThumbBox(url: first, cornerRadius: 6).frame(width: 64, height: 36) }
                                    else { RoundedRectangle(cornerRadius: 6).fill(Color.cardVP).frame(width: 64, height: 36).overlay(Image(systemName: "music.note.list").font(.caption).foregroundColor(.secondary)) }
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(p.name).foregroundColor(.primary)
                                        Text(p.items.count == 1 ? "1 video" : "\(p.items.count) videos").font(.caption).foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    if already { Image(systemName: "checkmark.circle.fill").foregroundColor(.accentVP) }
                                }
                            }
                            .accessibilityIdentifier("pickPlaylist_\(p.name)")
                        }
                    }
                }
                if let added {
                    Section { Label(added, systemImage: "checkmark.circle.fill").foregroundColor(.green) }
                }
            }
            .navigationTitle("Add to playlist").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .onAppear { if library.playlists.isEmpty { nameFocused = true } }
        }
    }

    private func createAndAdd() {
        let p = library.createPlaylist(newName.trimmingCharacters(in: .whitespaces), with: urls)
        finish("Added to “\(p.name)”")
    }
    private func add(to p: Playlist) {
        let n = library.add(urls, toPlaylist: p.id)
        finish(n == 0 ? "Already in “\(p.name)”" : "Added \(n) to “\(p.name)”")
    }
    private func finish(_ msg: String) {
        added = msg
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { onDone?(); dismiss() }
    }
}

// MARK: Link a Files folder (UIDocumentPicker in folder mode)

/// Folder picker that grants VPlayer lasting, in-place access to a Files folder (no copy).
struct FolderDocumentPicker: UIViewControllerRepresentable {
    var onPick: (URL) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let vc = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        vc.allowsMultipleSelection = false
        vc.shouldShowFileExtensions = true
        vc.delegate = context.coordinator
        return vc
    }
    func updateUIViewController(_ vc: UIDocumentPickerViewController, context: Context) {}
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void
        init(onPick: @escaping (URL) -> Void) { self.onPick = onPick }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let u = urls.first { onPick(u) }
        }
    }
}

/// Small modifier: `.linkFolderPicker(isPresented:)` presents the folder picker and links the result.
extension View {
    func linkFolderPicker(isPresented: Binding<Bool>) -> some View {
        sheet(isPresented: isPresented) {
            FolderDocumentPicker { url in LibraryStore.shared.addLinkedFolder(url) }.ignoresSafeArea()
        }
    }
}

/// Prominent card explaining why Files videos need a one-time folder link.
struct LinkFilesFolderCard: View {
    var showHide = true
    @EnvironmentObject var library: LibraryStore
    @State private var picking = false
    @AppStorage("vp.filesCardHidden") private var hidden = false

    var body: some View {
        if library.linkedFolderEntries.isEmpty && (!hidden || !showHide) {
            VStack(alignment: .leading, spacing: 8) {
                Label("Show your Files videos: link a folder once", systemImage: "folder.badge.plus").font(.subheadline.weight(.semibold))
                Text("iPhone doesn't let apps look inside Files on their own. Tap below, then pick “On My iPhone”, Downloads, or your Terabox folder and tap Open. VPlayer reads the videos in place (subfolders too, no copies) and rescans every time you open it.")
                    .font(.caption).foregroundColor(.secondary)
                HStack {
                    Button { picking = true } label: { Label("Link a folder", systemImage: "link") }
                        .buttonStyle(.borderedProminent).accessibilityIdentifier("linkFilesFolderCard")
                    if showHide { Button("Not now") { hidden = true }.buttonStyle(.bordered) }
                }.tint(.accentVP).font(.footnote)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.accentVP.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal, 16)
            .linkFolderPicker(isPresented: $picking)
        }
    }
}

// MARK: Playlist "Add videos" picker (search, sources, sort, select all)

/// Source tabs for the Add videos sheet: All | Photos | each linked Files folder | Linked files | In VPlayer.
enum AddSource: Hashable {
    case all, photos, folder(UUID), linkedFiles, inApp

    /// Pure filter (unit-tested): `roots` = resolved path of each linked folder.
    static func filter(_ items: [MediaItem], _ s: AddSource, roots: [UUID: String], linkedFilePaths: Set<String>) -> [MediaItem] {
        func path(_ m: MediaItem) -> String { Paths.norm(m.url.standardizedFileURL.path) }
        switch s {
        case .all: return items
        case .photos: return items.filter { $0.source == .photos }
        case .inApp: return items.filter { $0.source == .downloaded || $0.source == .app }
        case .linkedFiles: return items.filter { $0.url.isFileURL && linkedFilePaths.contains(path($0)) }
        case .folder(let id):
            guard let r = roots[id] else { return [] }
            return items.filter { $0.url.isFileURL && path($0).hasPrefix(r + "/") }
        }
    }
}

/// Multi-select document picker for video files, opened in place (no copy).
struct FilesDocumentPicker: UIViewControllerRepresentable {
    var onPick: ([URL]) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let vc = UIDocumentPickerViewController(forOpeningContentTypes: MediaFormats.importTypes, asCopy: false)
        vc.allowsMultipleSelection = true
        vc.delegate = context.coordinator
        return vc
    }
    func updateUIViewController(_ vc: UIDocumentPickerViewController, context: Context) {}
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void
        init(onPick: @escaping ([URL]) -> Void) { self.onPick = onPick }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { onPick(urls) }
    }
}

struct AddVideosSheet: View {
    let playlistID: UUID
    @EnvironmentObject var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var picked = Set<URL>()
    @State private var search = ""
    @State private var source: AddSource = .all
    @State private var browsing = false
    @State private var typeFilter = TypeFilter.load("addVideos")
    @State private var mode: SortMode = .created
    @State private var ascending = false

    private var roots: [UUID: String] {
        var r: [UUID: String] = [:]
        for lf in library.linkedFolderEntries { if let u = library.url(for: lf) { r[lf.id] = Paths.norm(u.standardizedFileURL.path) } }
        return r
    }
    private var linkedFilePaths: Set<String> {
        Set(library.linkedFileEntries.compactMap { library.url(for: $0).map { Paths.norm($0.standardizedFileURL.path) } })
    }
    private func pool(_ s: AddSource) -> [MediaItem] {
        AddSource.filter(library.allItems, s, roots: roots, linkedFilePaths: linkedFilePaths)
    }
    private var items: [MediaItem] {
        library.sorted(typeFilter.apply(LibraryQuery.filter(pool(source), search: search)), by: mode, ascending: ascending)
    }

    var body: some View {
        let list = items
        let allPicked = !list.isEmpty && list.allSatisfy { picked.contains($0.url) }
        NavigationStack {
            List {
                Section {
                    chips
                        .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                    HStack {
                        Text("\(list.count) \(list.count == 1 ? "item" : "items")").font(.caption).foregroundColor(.secondary)
                        Spacer()
                        TypeFilterMenu(filter: $typeFilter, items: LibraryQuery.filter(pool(source), search: search))
                        Menu {
                            Picker("Sort by", selection: Binding(get: { mode }, set: { mode = $0; ascending = $0.defaultAscending })) {
                                ForEach(SortMode.allCases) { m in Text(m.label).tag(m) }
                            }
                            Picker("Order", selection: $ascending) {
                                Text(SortPickerItems.orderLabel(mode, ascending: true)).tag(true)
                                Text(SortPickerItems.orderLabel(mode, ascending: false)).tag(false)
                            }
                        } label: {
                            Label(([mode.label, SortPickerItems.orderLabel(mode, ascending: ascending)] + [typeFilter.label].compactMap { $0 }).joined(separator: " · "), systemImage: "arrow.up.arrow.down").font(.caption.weight(.semibold)).lineLimit(1)
                        }.accessibilityIdentifier("addVideosSort")
                        Button(allPicked ? "Deselect all" : "Select all") {
                            if allPicked { list.forEach { picked.remove($0.url) } } else { list.forEach { picked.insert($0.url) } }
                        }
                        .font(.caption.weight(.semibold)).padding(.leading, 8)
                        .disabled(list.isEmpty)
                        .accessibilityIdentifier("addVideosSelectAll")
                    }
                    .buttonStyle(.borderless)
                }
                Section {
                    Button { browsing = true } label: { Label("Browse Files…", systemImage: "folder.badge.plus") }
                        .accessibilityIdentifier("addVideosBrowseFiles")
                } footer: { Text("Pick videos anywhere in Files. They're linked in place — nothing is copied.") }
                Section {
                    if list.isEmpty {
                        Text(search.isEmpty ? "No videos in this source." : "No matches.").foregroundColor(.secondary)
                    }
                    ForEach(list) { item in
                        Button {
                            if picked.contains(item.url) { picked.remove(item.url) } else { picked.insert(item.url) }
                        } label: {
                            HStack(spacing: 12) {
                                ThumbBox(url: item.url, duration: item.duration, cornerRadius: 6).frame(width: 120, height: 68)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.displayName).font(.subheadline).lineLimit(2).truncationMode(.middle).foregroundColor(.primary)
                                    Text(detail(item)).font(.caption).foregroundColor(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                Image(systemName: picked.contains(item.url) ? "checkmark.circle.fill" : "circle")
                                    .font(.title3).foregroundColor(.accentVP)
                            }
                        }
                        .accessibilityIdentifier("pick_\(item.fileName)")
                    }
                }
            }
            .navigationTitle("Add videos").navigationBarTitleDisplayMode(.inline)
            .onChange(of: typeFilter) { _, f in f.save("addVideos") }
            .sheet(isPresented: $browsing) {
                FilesDocumentPicker { urls in
                    let linked = library.linkFiles(urls.filter { !MediaFormats.isSubtitle($0) })
                    linked.forEach { picked.insert($0) }
                }.ignoresSafeArea()
            }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search videos")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add (\(picked.count))") { library.add(Array(orderedPicked(list)), toPlaylist: playlistID); dismiss() }
                        .disabled(picked.isEmpty)
                        .accessibilityIdentifier("addPickedButton")
                }
            }
        }
    }

    /// Picked videos in the order shown (so "Select all" keeps the sort order in the playlist).
    private func orderedPicked(_ list: [MediaItem]) -> [URL] {
        let shown = list.map(\.url).filter { picked.contains($0) }
        let rest = picked.subtracting(shown).sorted { $0.absoluteString < $1.absoluteString }
        return shown + rest
    }

    private func detail(_ item: MediaItem) -> String {
        var parts: [String] = []
        if let d = item.duration ?? PlaybackStore.shared.duration(item.url) { parts.append(Fmt.time(d)) }
        if item.date != .distantPast { parts.append(item.date.formatted(date: .abbreviated, time: .shortened)) }
        if item.size > 0 { parts.append(Fmt.bytes(item.size)) }
        return parts.joined(separator: " · ")
    }

    private var chips: some View {
        struct Tab: Hashable { let src: AddSource; let title: String; let icon: String }
        var tabs = [Tab(src: .all, title: "All", icon: "square.stack"), Tab(src: .photos, title: "Photos", icon: "photo.on.rectangle")]
        for lf in library.linkedFolderEntries where library.url(for: lf) != nil { tabs.append(Tab(src: .folder(lf.id), title: lf.name, icon: "folder")) }
        if !library.linkedFileEntries.isEmpty { tabs.append(Tab(src: .linkedFiles, title: "Linked files", icon: "link")) }
        tabs.append(Tab(src: .inApp, title: "Imported", icon: "arrow.down.circle"))
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(tabs, id: \.self) { t in
                    let on = source == t.src
                    Button { source = t.src } label: {
                        HStack(spacing: 5) {
                            Image(systemName: t.icon).font(.caption2)
                            Text("\(t.title) \(typeFilter.apply(pool(t.src)).count)").font(.caption.weight(.semibold)).lineLimit(1)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .foregroundColor(on ? .black : .white)
                        .background(on ? Color.accentVP : Color.cardVP, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("addChip_\(t.title)")
                }
            }.padding(.leading, 16).padding(.trailing, 28).padding(.vertical, 6)
        }
    }
}
