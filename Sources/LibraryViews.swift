import SwiftUI
import UniformTypeIdentifiers

struct ThumbView: View {
    let url: URL
    var cornerRadius: CGFloat = 10
    @State private var image: UIImage?
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(white: 0.18), Color(white: 0.1)], startPoint: .topLeading, endPoint: .bottomTrailing)
            if let image { Image(uiImage: image).resizable().scaledToFill() }
            else { Image(systemName: MediaFormats.isAudio(url) ? "music.note" : (url.isPhotoAsset ? "photo" : (url.isFileURL ? "film" : "globe"))).font(.title2).foregroundColor(.white.opacity(0.35)) }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .clipped()
        .onAppear { load() }
        .onChange(of: url) { _, _ in image = nil; load() }
    }
    private func load() {
        if let c = Thumbnails.shared.cached(url) { image = c; return }
        Thumbnails.shared.thumbnail(for: url) { img in image = img }
    }
}

struct MediaBadges: View {
    let url: URL
    var duration: Double? = nil
    var body: some View {
        VStack {
            Spacer()
            HStack {
                HStack(spacing: 3) {
                    if url.isPhotoAsset { Image(systemName: "photo.fill").font(.system(size: 8, weight: .bold)) }
                    else if MediaSource.classify(url) == .linked { Image(systemName: "link").font(.system(size: 8, weight: .bold)) }
                    Text(url.pathExtension.uppercased()).font(.system(size: 9, weight: .heavy))
                }
                .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
                Spacer()
                if let d = duration ?? PlaybackStore.shared.duration(url) {
                    Text(Fmt.time(d)).font(.system(size: 10, weight: .semibold).monospacedDigit()).padding(.horizontal, 5).padding(.vertical, 2)
                        .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 4))
                }
            }.padding(5)
            let p = PlaybackStore.shared.progress(url)
            if p > 0.01 {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Rectangle().fill(.white.opacity(0.25))
                        Rectangle().fill(Color.accentVP).frame(width: g.size.width * p)
                    }
                }.frame(height: 3)
            }
        }
        .foregroundColor(.white)
    }
}

/// Shared context-menu actions for a video.
struct MediaActions: View {
    let item: MediaItem
    var playAll: (() -> Void)?
    @Binding var renaming: MediaItem?
    @Binding var moving: [URL]
    @EnvironmentObject var library: LibraryStore
    var body: some View {
        if let playAll { Button { playAll() } label: { Label("Play", systemImage: "play.fill") } }
        AddToPlaylistMenu(urls: [item.url])
        if item.url.isFileURL {
            let isLinkedFile = library.linkedFileEntries.contains { library.url(for: $0)?.standardizedFileURL == item.url.standardizedFileURL }
            if !isLinkedFile { Button { renaming = item } label: { Label("Rename", systemImage: "pencil") } }
            if item.url.path.hasPrefix(Paths.documents.path) { Button { moving = [item.url] } label: { Label("Move to folder", systemImage: "folder") } }
            ShareLink(item: item.url) { Label("Share", systemImage: "square.and.arrow.up") }
            if isLinkedFile {
                Button(role: .destructive) { library.delete([item.url]) } label: { Label("Remove from VPlayer (keeps the file)", systemImage: "minus.circle") }
            } else {
                Button(role: .destructive) { library.delete([item.url]) } label: { Label(item.source == .linked ? "Delete file from Files" : "Delete", systemImage: "trash") }
            }
        } else if item.url.isPhotoAsset {
            Text("In your Photos library — no copy stored")
        }
    }
}

struct AddToPlaylistMenu: View {
    let urls: [URL]
    @EnvironmentObject var library: LibraryStore
    var body: some View {
        Menu {
            Button { library.createPlaylist("", with: urls) } label: { Label("New playlist", systemImage: "plus") }
            ForEach(library.playlists) { p in
                Button(p.name) { library.add(urls, toPlaylist: p.id) }
            }
        } label: { Label("Add to playlist", systemImage: "text.badge.plus") }
    }
}

struct MediaCollection: View {
    let items: [MediaItem]
    let grid: Bool
    var selecting: Bool = false
    @Binding var selection: Set<URL>
    @EnvironmentObject var presenter: PlayerPresenter
    @EnvironmentObject var library: LibraryStore
    @State private var renaming: MediaItem?
    @State private var renameText = ""
    @State private var moving: [URL] = []

    var body: some View {
        Group {
            if grid {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 12)], spacing: 16) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                        cell(item, i, gridCell(item))
                    }
                }
                .padding(.horizontal, 16)
            } else {
                LazyVStack(spacing: 10) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                        cell(item, i, listCell(item))
                    }
                }
                .padding(.horizontal, 16)
            }
        }
        .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameText)
            Button("Save") { if let r = renaming { library.rename(r, to: renameText) }; renaming = nil }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .onChange(of: renaming) { _, r in renameText = r?.name ?? "" }
        .sheet(isPresented: Binding(get: { !moving.isEmpty }, set: { if !$0 { moving = [] } })) {
            FolderPicker { dest in library.move(moving, to: dest); moving = [] }
        }
    }

    private func cell<V: View>(_ item: MediaItem, _ i: Int, _ content: V) -> some View {
        Button {
            if selecting { if selection.contains(item.url) { selection.remove(item.url) } else { selection.insert(item.url) } }
            else { presenter.play(items.map(\.url), index: i) }
        } label: {
            content.overlay(alignment: .topTrailing) {
                if selecting {
                    Image(systemName: selection.contains(item.url) ? "checkmark.circle.fill" : "circle")
                        .font(.title2).foregroundStyle(selection.contains(item.url) ? Color.accentVP : .white).padding(6)
                }
            }
        }
        .buttonStyle(.plain)
        .contextMenu { MediaActions(item: item, playAll: { presenter.play(items.map(\.url), index: i) }, renaming: $renaming, moving: $moving) }
        .accessibilityIdentifier("media_\(item.fileName)")
    }

    private func subtitle(_ item: MediaItem) -> String {
        let size = item.size > 0 ? Fmt.bytes(item.size) : nil
        switch item.source {
        case .photos: return ["Photos", size].compactMap { $0 }.joined(separator: " · ")
        case .linked: return ["Files", size].compactMap { $0 }.joined(separator: " · ")
        default: return size ?? ""
        }
    }

    private func gridCell(_ item: MediaItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack { ThumbView(url: item.url); MediaBadges(url: item.url, duration: item.duration).clipShape(RoundedRectangle(cornerRadius: 10)) }
                .aspectRatio(16 / 9, contentMode: .fit)
            Text(item.name).font(.footnote.weight(.semibold)).lineLimit(2).foregroundColor(.white)
            Text(subtitle(item)).font(.caption2).foregroundColor(.secondary).lineLimit(1)
        }
    }
    private func listCell(_ item: MediaItem) -> some View {
        HStack(spacing: 12) {
            ZStack { ThumbView(url: item.url, cornerRadius: 8); MediaBadges(url: item.url, duration: item.duration).clipShape(RoundedRectangle(cornerRadius: 8)) }
                .frame(width: 140, height: 79)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.name).font(.subheadline.weight(.semibold)).lineLimit(2).foregroundColor(.white)
                Text("\(subtitle(item)) · \(item.date.formatted(date: .abbreviated, time: .omitted))").font(.caption).foregroundColor(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }
}

struct FolderRow: View {
    let url: URL
    var icon = "folder.fill"
    var subtitle: String?
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.title2).foregroundColor(.accentVP).frame(width: 44, height: 44)
                .background(Color.accentVP.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 2) {
                Text(url.lastPathComponent).font(.subheadline.weight(.semibold)).foregroundColor(.white)
                Text(subtitle ?? "\(LibraryStore.shared.videoCount(in: url)) videos").font(.caption).foregroundColor(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundColor(.secondary)
        }
        .padding(10).background(Color.cardVP, in: RoundedRectangle(cornerRadius: 12))
    }
}

struct LibraryView: View {
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var presenter: PlayerPresenter
    @ObservedObject var settings = AppSettings.shared
    @ObservedObject var photos = PhotosLibrary.shared
    @State private var search = ""
    @State private var selecting = false
    @State private var selection = Set<URL>()
    @State private var newFolder = false
    @State private var newFolderName = ""
    @State private var moving: [URL] = []
    @State private var showStorage = false
    @State private var confirmMigration = false
    @AppStorage("vp.photoCopiesPromptDismissed") private var migrationDismissed = false

    var sortMode: SortMode { SortMode(rawValue: settings.sortRaw) ?? .date }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if search.isEmpty {
                        storageHeader
                        if library.storage.fromPhotosCount > 0 && !migrationDismissed { migrationBanner }
                        ContinueWatchingRow()
                        if settings.folderView { folderSection } else {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("All videos").font(.title3.bold()).padding(.horizontal, 16)
                                AllVideosContent(selecting: selecting, selection: $selection)
                            }
                        }
                    } else {
                        AllVideosContent(search: search, selecting: selecting, selection: $selection)
                    }
                }
                .padding(.vertical, 8)
                .padding(.bottom, 30)
            }
            .background(Color.bgVP.ignoresSafeArea())
            .navigationTitle("Library")
            .searchable(text: $search, prompt: "Search all videos")
            .refreshable { library.refresh(); photos.reload() }
            .toolbar { toolbar }
            .safeAreaInset(edge: .bottom) { if selecting { selectionBar } }
            .navigationDestination(for: FolderItem.self) { f in FolderBrowserView(dir: f.url) }
            .navigationDestination(for: AllVideosRoute.self) { r in AllVideosPage(route: r) }
            .alert("New folder", isPresented: $newFolder) {
                TextField("Folder name", text: $newFolderName)
                Button("Create") { library.createFolder(named: newFolderName, in: Paths.documents); newFolderName = "" }
                Button("Cancel", role: .cancel) {}
            }
            .sheet(isPresented: Binding(get: { !moving.isEmpty }, set: { if !$0 { moving = [] } })) {
                FolderPicker { dest in library.move(moving, to: dest); moving = []; selection = []; selecting = false }
            }
            .sheet(isPresented: $showStorage) { StorageSheet() }
            .confirmationDialog("Delete \(library.storage.fromPhotosCount) copied Photos videos?", isPresented: $confirmMigration, titleVisibility: .visible) {
                Button("Delete copies (\(Fmt.bytes(library.storage.fromPhotos)))", role: .destructive) { library.removeCopies(includeImported: false); migrationDismissed = true }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(photos.canRead ? "The originals stay in your Photos library and now show in All Videos. Watch progress and playlists move to the Photos versions where the names match." : "Allow Photos access first if you want them to keep showing in VPlayer — the originals stay in your Photos library.")
            }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button(selecting ? "Done" : "Select") { selecting.toggle(); selection = [] }.accessibilityIdentifier("selectButton")
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button { settings.folderView.toggle() } label: { Image(systemName: settings.folderView ? "folder.fill" : "square.grid.3x3.fill") }
                .accessibilityIdentifier("folderViewToggle")
                .accessibilityLabel(settings.folderView ? "Folders view" : "All videos view")
            Menu {
                Picker("View", selection: $settings.gridMode) {
                    Label("Grid", systemImage: "square.grid.2x2").tag(true)
                    Label("List", systemImage: "list.bullet").tag(false)
                }
                SortPickerItems()
                Button { newFolder = true } label: { Label("New folder", systemImage: "folder.badge.plus") }
            } label: { Image(systemName: "line.3.horizontal.decrease.circle") }
                .accessibilityIdentifier("libraryOptions")
        }
    }

    private var storageHeader: some View {
        HStack(spacing: 10) {
            Label("\(library.allItems.count) videos", systemImage: "film.stack")
            Spacer()
            Button { showStorage = true } label: {
                HStack(spacing: 4) {
                    Image(systemName: "internaldrive")
                    Text("App storage: \(Fmt.bytes(library.storageUsed))")
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("appStorageButton")
        }
        .font(.caption.weight(.medium)).foregroundColor(.secondary)
        .padding(.horizontal, 16)
    }

    private var migrationBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Free up \(Fmt.bytes(library.storage.fromPhotos))", systemImage: "externaldrive.badge.minus").font(.subheadline.weight(.semibold))
            Text("VPlayer now plays Photos videos straight from your library. The \(library.storage.fromPhotosCount) copies it made earlier are duplicates.")
                .font(.caption).foregroundColor(.secondary)
            HStack {
                Button("Delete copies") { confirmMigration = true }.buttonStyle(.borderedProminent).accessibilityIdentifier("deletePhotoCopies")
                Button("Keep") { migrationDismissed = true }.buttonStyle(.bordered)
            }.tint(.accentVP).font(.footnote)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.accentVP.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 16)
    }

    private var folderSection: some View {
        let root = library.contents(of: Paths.documents)
        let special = ["Terabox Downloads", "Downloads"]
        let others = root.folders.filter { !special.contains($0.name) }
        let rootFiles = library.sorted(root.files, by: sortMode, ascending: settings.sortAscending)
        let photoCount = library.allItems.filter { $0.source == .photos }.count
        return VStack(alignment: .leading, spacing: 10) {
            Text("Folders").font(.title3.bold()).padding(.horizontal, 16)
            VStack(spacing: 8) {
                NavigationLink(value: AllVideosRoute(filter: .all)) {
                    SmartFolderRow(title: "All Videos", icon: "square.stack.fill", subtitle: "\(library.allItems.count) videos · Photos, Files & downloads")
                }.accessibilityIdentifier("folder_All Videos")
                NavigationLink(value: AllVideosRoute(filter: .photos)) {
                    SmartFolderRow(title: "Photos", icon: "photo.on.rectangle.angled",
                                   subtitle: photos.canRead ? "\(photoCount) videos\(photos.isLimited ? " · limited access" : "") · no copies" : (photos.isDenied ? "Access off — tap to fix" : "Tap to show your Photos videos"))
                }.accessibilityIdentifier("folder_Photos")
                NavigationLink(value: FolderItem(url: Paths.terabox)) { FolderRow(url: Paths.terabox, icon: "cloud.fill") }.accessibilityIdentifier("folder_Terabox Downloads")
                NavigationLink(value: FolderItem(url: Paths.downloads)) { FolderRow(url: Paths.downloads, icon: "arrow.down.circle.fill") }
                ForEach(others) { f in NavigationLink(value: f) { FolderRow(url: f.url) }.accessibilityIdentifier("folder_\(f.name)") }
                ForEach(library.linkedFolderEntries) { lf in
                    if let u = library.url(for: lf) {
                        NavigationLink(value: FolderItem(url: u)) { FolderRow(url: u, icon: "link", subtitle: "Linked from Files · no copy") }
                    }
                }
                if !library.linkedFileEntries.isEmpty {
                    NavigationLink(value: AllVideosRoute(filter: .files, linkedOnly: true)) {
                        SmartFolderRow(title: "Linked files", icon: "link", subtitle: "\(library.linkedFileEntries.count) files from Files · no copy")
                    }
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            if !rootFiles.isEmpty {
                Text("Videos").font(.title3.bold()).padding(.horizontal, 16).padding(.top, 6)
                MediaCollection(items: rootFiles, grid: settings.gridMode, selecting: selecting, selection: $selection)
            }
        }
        .id(library.refreshToken)
    }

    private var selectionBar: some View {
        HStack(spacing: 22) {
            Text("\(selection.count) selected").font(.subheadline.weight(.semibold))
            Spacer()
            Button { presenter.play(Array(selection).sorted { $0.lastPathComponent < $1.lastPathComponent }, index: 0) } label: { Image(systemName: "play.fill") }.disabled(selection.isEmpty)
            Menu {
                Button { library.createPlaylist("", with: Array(selection)); selecting = false } label: { Label("New playlist", systemImage: "plus") }
                ForEach(library.playlists) { p in Button(p.name) { library.add(Array(selection), toPlaylist: p.id); selecting = false } }
            } label: { Image(systemName: "text.badge.plus") }.disabled(selection.isEmpty).accessibilityIdentifier("selectionAddToPlaylist")
            Button { moving = Array(selection).filter { $0.isFileURL && $0.path.hasPrefix(Paths.documents.path) } } label: { Image(systemName: "folder") }.disabled(selection.isEmpty)
            Button(role: .destructive) { library.delete(Array(selection)); selection = []; selecting = false } label: { Image(systemName: "trash") }
                .disabled(selection.isEmpty || !selection.contains { $0.isFileURL })
        }
        .font(.title3)
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(.bar)
    }
}

struct SmartFolderRow: View {
    let title: String
    let icon: String
    let subtitle: String
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.title2).foregroundColor(.accentVP).frame(width: 44, height: 44)
                .background(Color.accentVP.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundColor(.white)
                Text(subtitle).font(.caption).foregroundColor(.secondary).lineLimit(1)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundColor(.secondary)
        }
        .padding(10).background(Color.cardVP, in: RoundedRectangle(cornerRadius: 12))
    }
}

struct ContinueWatchingRow: View {
    @EnvironmentObject var presenter: PlayerPresenter
    @EnvironmentObject var library: LibraryStore
    var body: some View {
        let recents = PlaybackStore.shared.recentURLs().filter { PlaybackStore.shared.position($0) > 3 || !$0.isLocalMedia }.prefix(12)
        if !recents.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Continue watching").font(.title3.bold())
                    Spacer()
                    Button("Clear") { PlaybackStore.shared.clearRecents(); library.refreshToken = UUID() }.font(.caption)
                }.padding(.horizontal, 16)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 12) {
                        ForEach(Array(recents), id: \.self) { u in
                            Button { presenter.play([u], index: 0) } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    ZStack { ThumbView(url: u); MediaBadges(url: u).clipShape(RoundedRectangle(cornerRadius: 10)) }
                                        .frame(width: 200, height: 112)
                                    Text(u.deletingPathExtension().lastPathComponent.removingPercentEncoding ?? u.lastPathComponent).font(.caption.weight(.semibold)).lineLimit(1).frame(width: 200, alignment: .leading)
                                    if PlaybackStore.shared.position(u) > 0 {
                                        Text("\(Fmt.time(PlaybackStore.shared.position(u))) watched").font(.caption2).foregroundColor(.secondary)
                                    }
                                }
                            }.buttonStyle(.plain)
                        }
                    }.padding(.horizontal, 16)
                }
            }
            .id(library.refreshToken)
        }
    }
}

struct FolderBrowserView: View {
    let dir: URL
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var presenter: PlayerPresenter
    @ObservedObject var settings = AppSettings.shared
    @State private var selecting = false
    @State private var selection = Set<URL>()
    @State private var newFolder = false
    @State private var newFolderName = ""
    @State private var renamingFolder: FolderItem?
    @State private var renameText = ""

    var body: some View {
        let c = library.contents(of: dir)
        let files = library.sorted(c.files, by: SortMode(rawValue: settings.sortRaw) ?? .date, ascending: settings.sortAscending)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !files.isEmpty {
                    HStack(spacing: 12) {
                        Button { presenter.play(files.map(\.url), index: 0) } label: { Label("Play all", systemImage: "play.fill").frame(maxWidth: .infinity) }
                            .buttonStyle(.borderedProminent)
                        Button { presenter.play(files.map(\.url).shuffled(), index: 0, shuffle: true) } label: { Label("Shuffle", systemImage: "shuffle").frame(maxWidth: .infinity) }
                            .buttonStyle(.bordered)
                    }.tint(.accentVP).padding(.horizontal, 16)
                }
                if !c.folders.isEmpty {
                    VStack(spacing: 8) {
                        ForEach(c.folders) { f in
                            NavigationLink(value: f) { FolderRow(url: f.url) }
                                .contextMenu {
                                    Button { renamingFolder = f; renameText = f.name } label: { Label("Rename", systemImage: "pencil") }
                                    Button(role: .destructive) { library.delete([f.url]) } label: { Label("Delete folder", systemImage: "trash") }
                                }
                        }
                    }.buttonStyle(.plain).padding(.horizontal, 16)
                }
                if files.isEmpty && c.folders.isEmpty {
                    Text(dir == Paths.terabox ? "Videos you download with the Terabox browser (Network tab) land here, keeping their Terabox names and folders." : "This folder is empty.")
                        .font(.subheadline).foregroundColor(.secondary).padding(30).frame(maxWidth: .infinity)
                }
                MediaCollection(items: files, grid: settings.gridMode, selecting: selecting, selection: $selection)
            }
            .padding(.vertical, 10).padding(.bottom, 30)
        }
        .background(Color.bgVP.ignoresSafeArea())
        .navigationTitle(dir.lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { library.refresh() }
        .id(library.refreshToken)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button(selecting ? "Done" : "Select") { selecting.toggle(); selection = [] }
                Menu {
                    Picker("View", selection: $settings.gridMode) { Text("Grid").tag(true); Text("List").tag(false) }
                    SortPickerItems()
                    if dir.path.hasPrefix(Paths.documents.path) { Button { newFolder = true } label: { Label("New folder", systemImage: "folder.badge.plus") } }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if selecting {
                HStack(spacing: 22) {
                    Text("\(selection.count) selected").font(.subheadline.weight(.semibold))
                    Spacer()
                    Menu {
                        Button { library.createPlaylist(dir.lastPathComponent, with: Array(selection)); selecting = false } label: { Label("New playlist", systemImage: "plus") }
                        ForEach(library.playlists) { p in Button(p.name) { library.add(Array(selection), toPlaylist: p.id); selecting = false } }
                    } label: { Image(systemName: "text.badge.plus") }.disabled(selection.isEmpty)
                    Button(role: .destructive) { library.delete(Array(selection)); selection = []; selecting = false } label: { Image(systemName: "trash") }.disabled(selection.isEmpty)
                }.font(.title3).padding(.horizontal, 20).padding(.vertical, 12).background(.bar)
            }
        }
        .alert("New folder", isPresented: $newFolder) {
            TextField("Folder name", text: $newFolderName)
            Button("Create") { library.createFolder(named: newFolderName, in: dir); newFolderName = "" }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Rename folder", isPresented: Binding(get: { renamingFolder != nil }, set: { if !$0 { renamingFolder = nil } })) {
            TextField("Name", text: $renameText)
            Button("Save") { if let f = renamingFolder { library.renameFolder(f, to: renameText) }; renamingFolder = nil }
            Button("Cancel", role: .cancel) { renamingFolder = nil }
        }
    }
}

struct FolderPicker: View {
    var onPick: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List(LibraryStore.shared.allFolders(), id: \.self) { u in
                Button {
                    onPick(u); dismiss()
                } label: {
                    Label(u == Paths.documents ? "Library (top level)" : u.path.replacingOccurrences(of: Paths.documents.path + "/", with: ""), systemImage: "folder")
                }
            }
            .navigationTitle("Move to").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cancel") { dismiss() } }
        }
    }
}
