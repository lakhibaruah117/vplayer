import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

// MARK: Playlists
struct PlaylistsView: View {
    @EnvironmentObject var library: LibraryStore
    @State private var creating = false
    @State private var name = ""
    @State private var renaming: Playlist?
    var body: some View {
        NavigationStack {
            List {
                if library.playlists.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "music.note.list").font(.largeTitle).foregroundColor(.secondary)
                        Text("No playlists yet").font(.headline)
                        Text("Tap + to create one, or long-press any video › Add to playlist.").font(.caption).foregroundColor(.secondary).multilineTextAlignment(.center)
                    }.frame(maxWidth: .infinity).padding(30).listRowBackground(Color.clear)
                }
                ForEach(library.playlists) { p in
                    NavigationLink(value: p.id) {
                        HStack(spacing: 12) {
                            if let first = library.urls(of: p).first { ThumbView(url: first, cornerRadius: 8).frame(width: 96, height: 54) }
                            else { RoundedRectangle(cornerRadius: 8).fill(Color.cardVP).frame(width: 96, height: 54).overlay(Image(systemName: "music.note.list").foregroundColor(.secondary)) }
                            VStack(alignment: .leading) {
                                Text(p.name).font(.headline)
                                Text("\(p.items.count) videos").font(.caption).foregroundColor(.secondary)
                            }
                        }
                    }
                    .accessibilityIdentifier("playlist_\(p.name)")
                    .contextMenu {
                        Button { renaming = p; name = p.name } label: { Label("Rename", systemImage: "pencil") }
                        Button(role: .destructive) { library.deletePlaylist(p.id) } label: { Label("Delete", systemImage: "trash") }
                    }
                }
                .onDelete { idx in idx.map { library.playlists[$0].id }.forEach(library.deletePlaylist) }
            }
            .scrollContentBackground(.hidden)
            .background(Color.bgVP.ignoresSafeArea())
            .navigationTitle("Playlists")
            .navigationDestination(for: UUID.self) { id in PlaylistDetailView(id: id) }
            .toolbar { Button { name = ""; creating = true } label: { Image(systemName: "plus") }.accessibilityIdentifier("newPlaylistButton") }
            .alert("New playlist", isPresented: $creating) {
                TextField("Name", text: $name).accessibilityIdentifier("playlistNameField")
                Button("Create") { library.createPlaylist(name) }
                Button("Cancel", role: .cancel) {}
            }
            .alert("Rename playlist", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Name", text: $name)
                Button("Save") { if let r = renaming { library.renamePlaylist(r.id, to: name) }; renaming = nil }
                Button("Cancel", role: .cancel) { renaming = nil }
            }
        }
    }
}

struct PlaylistDetailView: View {
    let id: UUID
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var presenter: PlayerPresenter
    @State private var repeatAll = false
    @State private var adding = false
    var playlist: Playlist? { library.playlists.first { $0.id == id } }
    var body: some View {
        if let p = playlist {
            let urls = library.urls(of: p)
            List {
                Section {
                    HStack(spacing: 12) {
                        Button { presenter.play(urls, index: 0, repeatAll: repeatAll, title: nil) } label: { Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity) }
                            .buttonStyle(.borderedProminent).accessibilityIdentifier("playlistPlay")
                        Button { presenter.play(urls.shuffled(), index: 0, shuffle: true, repeatAll: repeatAll) } label: { Label("Shuffle", systemImage: "shuffle").frame(maxWidth: .infinity) }
                            .buttonStyle(.bordered)
                    }
                    .tint(.accentVP).disabled(urls.isEmpty)
                    Toggle(isOn: $repeatAll) { Label("Repeat playlist", systemImage: "repeat") }
                }
                .listRowBackground(Color.clear)
                Section("\(urls.count) videos") {
                    ForEach(Array(urls.enumerated()), id: \.offset) { i, u in
                        Button { presenter.play(urls, index: i, repeatAll: repeatAll) } label: {
                            HStack(spacing: 12) {
                                ThumbView(url: u, cornerRadius: 6).frame(width: 96, height: 54)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(u.deletingPathExtension().lastPathComponent).font(.subheadline).lineLimit(2)
                                    if let d = PlaybackStore.shared.duration(u) { Text(Fmt.time(d)).font(.caption).foregroundColor(.secondary) }
                                    if u.isFileURL && !FileManager.default.fileExists(atPath: u.path) { Text("Missing file").font(.caption).foregroundColor(.red) }
                                }
                            }
                        }
                    }
                    .onMove { library.moveItems(from: $0, to: $1, inPlaylist: id) }
                    .onDelete { library.removeItems(at: $0, fromPlaylist: id) }
                    Button { adding = true } label: { Label("Add videos", systemImage: "plus.circle") }.accessibilityIdentifier("playlistAddVideos")
                }
            }
            .navigationTitle(p.name)
            .toolbar { EditButton() }
            .sheet(isPresented: $adding) { AddVideosSheet(playlistID: id) }
        } else {
            Text("Playlist deleted").foregroundColor(.secondary)
        }
    }
}

struct AddVideosSheet: View {
    let playlistID: UUID
    @EnvironmentObject var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var picked = Set<URL>()
    var body: some View {
        NavigationStack {
            List(library.sorted(library.allItems, by: .name)) { item in
                Button {
                    if picked.contains(item.url) { picked.remove(item.url) } else { picked.insert(item.url) }
                } label: {
                    HStack {
                        ThumbView(url: item.url, cornerRadius: 6).frame(width: 80, height: 45)
                        Text(item.name).lineLimit(2)
                        Spacer()
                        Image(systemName: picked.contains(item.url) ? "checkmark.circle.fill" : "circle").foregroundColor(.accentVP)
                    }
                }
                .accessibilityIdentifier("pick_\(item.fileName)")
            }
            .navigationTitle("Add videos").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Add (\(picked.count))") { library.add(Array(picked), toPlaylist: playlistID); dismiss() }.accessibilityIdentifier("addPickedButton") }
            }
        }
    }
}

// MARK: Sources (Photos + Files + linked folders)
struct PickedMovie: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { m in SentTransferredFile(m.url) } importing: { received in
            let dest = Paths.unique(in: Paths.photos, name: received.file.lastPathComponent)
            try FileManager.default.copyItem(at: received.file, to: dest)
            return PickedMovie(url: dest)
        }
    }
}

struct SourcesView: View {
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var presenter: PlayerPresenter
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var importingFiles = false
    @State private var linkingFolder = false
    @State private var busy: String?
    @State private var lastImported: [URL] = []

    var body: some View {
        NavigationStack {
            List {
                Section {
                    PhotosPicker(selection: $photoItems, maxSelectionCount: 50, matching: .videos, photoLibrary: .shared()) {
                        sourceRow("photo.on.rectangle.angled", "Photos", "Import videos from your Photos library")
                    }.accessibilityIdentifier("photosSource")
                    Button { importingFiles = true } label: { sourceRow("doc.fill", "Files", "Copy videos & subtitles from Files, iCloud, USB") }
                        .accessibilityIdentifier("filesSource")
                    Button { linkingFolder = true } label: { sourceRow("folder.badge.plus", "Link a folder", "Keep a Files folder (e.g. Downloads, Terabox) in your library without copying") }
                        .accessibilityIdentifier("linkFolderSource")
                    Button {
                        if let u = URL(string: "shareddocuments://" + Paths.documents.path) { UIApplication.shared.open(u) }
                    } label: { sourceRow("iphone", "Open VPlayer in Files", "On My iPhone › VPlayer — drop videos there from Files or a PC") }
                } header: { Text("Add videos") }
                if let b = busy { Section { HStack { ProgressView(); Text(b) } } }
                if !lastImported.isEmpty {
                    Section("Just imported") {
                        ForEach(lastImported, id: \.self) { u in
                            Button { presenter.play(lastImported, index: lastImported.firstIndex(of: u) ?? 0) } label: { Label(u.lastPathComponent, systemImage: "play.circle") }
                        }
                    }
                }
                Section("Linked folders") {
                    if library.linkedFolders.isEmpty { Text("None yet. Tap “Link a folder”.").foregroundColor(.secondary) }
                    ForEach(library.linkedFolders) { lf in
                        if let u = library.url(for: lf) {
                            NavigationLink(value: FolderItem(url: u)) { Label(lf.name, systemImage: "link") }
                        } else {
                            Label("\(lf.name) (unavailable)", systemImage: "exclamationmark.triangle").foregroundColor(.secondary)
                        }
                    }
                    .onDelete { idx in idx.map { library.linkedFolders[$0] }.forEach(library.removeLinked) }
                }
                Section("Open in VPlayer") {
                    Text("In any app (Files, Telegram, Safari downloads, Terabox app), tap Share › VPlayer to copy the video in and play it.").font(.footnote).foregroundColor(.secondary)
                }
            }
            .navigationTitle("Sources")
            .navigationDestination(for: FolderItem.self) { f in FolderBrowserView(dir: f.url) }
            .onChange(of: photoItems) { _, items in importPhotos(items) }
            .fileImporter(isPresented: $importingFiles, allowedContentTypes: MediaFormats.importTypes + [.item], allowsMultipleSelection: true) { r in
                if case .success(let urls) = r { importFiles(urls) }
            }
            .background(EmptyView().fileImporter(isPresented: $linkingFolder, allowedContentTypes: [.folder]) { r in
                if case .success(let u) = r { library.addLinkedFolder(u) }
            })
        }
    }

    private func sourceRow(_ icon: String, _ title: String, _ sub: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.title3).foregroundColor(.accentVP).frame(width: 40, height: 40).background(Color.accentVP.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).foregroundColor(.primary)
                Text(sub).font(.caption).foregroundColor(.secondary)
            }
        }
    }

    private func importPhotos(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        busy = "Importing \(items.count) from Photos…"
        Task {
            var out: [URL] = []
            for it in items {
                if let m = try? await it.loadTransferable(type: PickedMovie.self) { out.append(m.url) }
            }
            await MainActor.run {
                busy = nil; photoItems = []; lastImported = out; library.refresh()
                if out.count == 1 { presenter.play(out, index: 0) }
            }
        }
    }

    func importFiles(_ urls: [URL]) {
        busy = "Copying \(urls.count) file(s)…"
        DispatchQueue.global(qos: .userInitiated).async {
            var out: [URL] = []
            for u in urls { if let d = try? Paths.importCopy(u, to: Paths.imported), MediaFormats.isMedia(d) { out.append(d) } }
            DispatchQueue.main.async { busy = nil; lastImported = out; library.refresh() }
        }
    }
}

// MARK: Network
struct NetworkView: View {
    @EnvironmentObject var presenter: PlayerPresenter
    @State private var urlText = ""
    @State private var teraLink = ""
    @State private var openTerabox = false
    @AppStorage("vp.urlHistory") private var historyRaw = ""
    var history: [String] { historyRaw.split(separator: "\n").map(String.init) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("https://… .mp4 / .mkv / .m3u8", text: $urlText)
                        .keyboardType(.URL).autocorrectionDisabled().textInputAutocapitalization(.never)
                        .accessibilityIdentifier("streamURLField")
                    HStack {
                        Button { stream() } label: { Label("Stream", systemImage: "play.fill").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("streamButton")
                        Button { download() } label: { Label("Download", systemImage: "arrow.down").frame(maxWidth: .infinity) }.buttonStyle(.bordered)
                        Button { if let s = UIPasteboard.general.string { urlText = s } } label: { Image(systemName: "doc.on.clipboard") }.buttonStyle(.bordered)
                    }.tint(.accentVP).disabled(false)
                } header: { Text("Play or download any link") } footer: { Text("Direct video links and HLS (.m3u8) streams. Downloads keep going in the background.") }

                Section {
                    TextField("Paste Terabox share link (optional)", text: $teraLink)
                        .keyboardType(.URL).autocorrectionDisabled().textInputAutocapitalization(.never)
                        .accessibilityIdentifier("teraboxShareField")
                    NavigationLink { TeraboxBrowserView(initialLink: teraLink) } label: {
                        Label("Open Terabox browser", systemImage: "cloud.fill")
                    }.accessibilityIdentifier("openTeraboxBrowser")
                } header: { Text("Terabox") } footer: { Text("Log in with your own Terabox account once (it stays logged in). Open a share link and tap Download or play the video – VPlayer catches the file and saves it to Library › Terabox Downloads with its original name and folder.") }

                Section("Downloads") { DownloadsListView() }

                if !history.isEmpty {
                    Section("Recent links") {
                        ForEach(history, id: \.self) { h in
                            Button { urlText = h } label: { Text(h).font(.caption).lineLimit(1) }
                        }
                        Button("Clear history", role: .destructive) { historyRaw = "" }
                    }
                }
            }
            .navigationTitle("Network")
        }
    }

    private func normalized() -> URL? {
        var t = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        if !t.contains("://") { t = "https://" + t }
        return URL(string: t)
    }
    private func remember(_ u: URL) {
        var h = history.filter { $0 != u.absoluteString }
        h.insert(u.absoluteString, at: 0)
        historyRaw = h.prefix(15).joined(separator: "\n")
    }
    private func stream() { guard let u = normalized() else { return }; remember(u); presenter.play([u], index: 0) }
    private func download() {
        guard let u = normalized() else { return }
        remember(u)
        DownloadManager.shared.start(url: u)
    }
}

// MARK: Settings
struct SettingsView: View {
    @ObservedObject var s = AppSettings.shared
    @EnvironmentObject var library: LibraryStore
    @State private var cleared = false
    var body: some View {
        NavigationStack {
            Form {
                Section("Playback") {
                    Picker("Skip amount (double-tap & buttons)", selection: $s.seekStep) {
                        ForEach([5, 10, 15, 30], id: \.self) { Text("\($0) seconds").tag($0) }
                    }.accessibilityIdentifier("seekStepPicker")
                    Picker("Default speed", selection: $s.defaultSpeed) {
                        ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { Text($0 == 1 ? "Normal" : String(format: "%gx", $0)).tag($0) }
                    }
                    Toggle("Resume where I left off", isOn: $s.resume)
                    Toggle("Auto-play next video", isOn: $s.autoNext)
                    Toggle("Keep playing audio in background", isOn: $s.backgroundAudio)
                    Toggle("Auto Picture in Picture when leaving app", isOn: $s.autoPiP)
                    Toggle("Use AVPlayer for MP4/MOV (enables PiP)", isOn: $s.preferAVForNative)
                }
                Section {
                    Toggle("Swap swipe sides", isOn: $s.swapGestureSides).accessibilityIdentifier("swapGesturesToggle")
                } header: { Text("Gestures") } footer: {
                    Text(s.swapGestureSides ? "Left side: brightness · Right side: volume" : "Left side: volume · Right side: brightness") +
                    Text("\nDouble-tap left/right: skip \(s.seekStep)s · Hold: 2x speed · Swipe left/right: seek · Pinch: zoom · Swipe down: minimise / exit full screen · Swipe up: full screen / Up next")
                }
                Section("Subtitles") {
                    Stepper("Size: \(s.subtitleScale)%", value: $s.subtitleScale, in: 50...300, step: 10)
                    Picker("Color", selection: $s.subtitleColorHex) {
                        Text("White").tag("FFFFFF"); Text("Yellow").tag("FFE600"); Text("Cyan").tag("00E5FF"); Text("Green").tag("7CFF4F")
                    }
                }
                Section("Storage") {
                    LabeledContent("Library size", value: Fmt.bytes(library.storageUsed))
                    LabeledContent("Videos", value: "\(library.allItems.count)")
                    Button("Clear thumbnail cache") { Thumbnails.shared.clearAll(); cleared = true }
                    Button("Clear watch history", role: .destructive) { PlaybackStore.shared.clearRecents(); library.refreshToken = UUID() }
                }
                Section("About") {
                    LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")
                    LabeledContent("Engines", value: "VLC (MobileVLCKit) + AVPlayer")
                }
            }
            .navigationTitle("Settings")
            .alert("Thumbnails cleared", isPresented: $cleared) { Button("OK") {} }
        }
    }
}
