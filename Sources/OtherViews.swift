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
                            if let first = library.urls(of: p).first { ThumbBox(url: first, cornerRadius: 8).frame(width: 120, height: 68) }
                            else { RoundedRectangle(cornerRadius: 8).fill(Color.cardVP).frame(width: 120, height: 68).overlay(Image(systemName: "music.note.list").foregroundColor(.secondary)) }
                            VStack(alignment: .leading, spacing: 3) {
                                Text(p.name).font(.headline).lineLimit(2)
                                Text(p.items.count == 1 ? "1 video" : "\(p.items.count) videos").font(.caption).foregroundColor(.secondary)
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
            .refreshable { await library.rescan() }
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
                        Button { presenter.play(urls, index: 0, repeatAll: repeatAll, title: nil) } label: { Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity, minHeight: 34) }
                            .buttonStyle(.borderedProminent).accessibilityIdentifier("playlistPlay")
                        Button { presenter.play(urls.shuffled(), index: 0, shuffle: true, repeatAll: repeatAll) } label: { Label("Shuffle", systemImage: "shuffle").frame(maxWidth: .infinity, minHeight: 34) }
                            .buttonStyle(.bordered)
                    }
                    .tint(.accentVP).disabled(urls.isEmpty)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
                Section {
                    Toggle(isOn: $repeatAll) { Label("Repeat playlist", systemImage: "repeat") }.tint(.accentVP)
                }
                Section(urls.count == 1 ? "1 video" : "\(urls.count) videos") {
                    ForEach(Array(urls.enumerated()), id: \.offset) { i, u in
                        Button { presenter.play(urls, index: i, repeatAll: repeatAll) } label: {
                            HStack(spacing: 12) {
                                ThumbBox(url: u, cornerRadius: 6).frame(width: 120, height: 68)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(library.displayName(for: u)).font(.subheadline).lineLimit(2)
                                    if let d = PlaybackStore.shared.duration(u) { Text(Fmt.time(d)).font(.caption).foregroundColor(.secondary) }
                                    if u.isFileURL && !FileManager.default.fileExists(atPath: u.path) { Text("Missing file").font(.caption).foregroundColor(.red) }
                                }
                                Spacer(minLength: 0)
                            }
                            .frame(height: 72)
                        }
                    }
                    .onMove { library.moveItems(from: $0, to: $1, inPlaylist: id) }
                    .onDelete { library.removeItems(at: $0, fromPlaylist: id) }
                    Button { adding = true } label: { Label("Add videos", systemImage: "plus.circle") }.accessibilityIdentifier("playlistAddVideos")
                }
            }
            .navigationTitle(p.name)
            .refreshable { await library.rescan() }
            .toolbar { EditButton() }
            .sheet(isPresented: $adding) { AddVideosSheet(playlistID: id) }
        } else {
            Text("Playlist deleted").foregroundColor(.secondary)
        }
    }
}

// MARK: Sources (Photos + Files + linked folders)
struct SourcesView: View {
    enum PickMode { case linkFiles, copyFiles, linkFolder }
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var presenter: PlayerPresenter
    @ObservedObject var photos = PhotosLibrary.shared
    @State private var picking = false
    @State private var pickMode: PickMode = .linkFiles
    @State private var busy: String?
    @State private var lastAdded: [URL] = []
    @State private var linkingFolder = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button { photosTapped() } label: { sourceRow("photo.on.rectangle.angled", "Photos", photosSubtitle) }
                        .accessibilityIdentifier("photosSource")
                    Button { pick(.linkFiles) } label: { sourceRow("doc.fill", "Files", "Add videos from Files, iCloud Drive, USB — linked in place, no copy") }
                        .accessibilityIdentifier("filesSource")
                    Button { linkingFolder = true } label: { sourceRow("folder.badge.plus", "Link a folder", "Pick On My iPhone, Downloads or your Terabox folder once — all its videos (subfolders too) show in All Videos, no copy") }
                        .accessibilityIdentifier("linkFolderSource")
                    Button {
                        if let u = URL(string: "shareddocuments://" + Paths.documents.path) { UIApplication.shared.open(u) }
                    } label: { sourceRow("iphone", "Open VPlayer in Files", "On My iPhone › VPlayer — drop videos there from Files or a PC") }
                } header: { Text("Add videos") } footer: { Text("Photos and Files videos all show up in Library › All Videos, without using extra space.") }
                Section {
                    Button { pick(.copyFiles) } label: { sourceRow("square.and.arrow.down.on.square", "Copy files into VPlayer", "Only for files you want to keep after unplugging a USB drive (uses space)") }
                        .accessibilityIdentifier("copyFilesSource")
                }
                if let b = busy { Section { HStack { ProgressView(); Text(b) } } }
                if !lastAdded.isEmpty {
                    Section("Just added") {
                        ForEach(lastAdded, id: \.self) { u in
                            Button { presenter.play(lastAdded, index: lastAdded.firstIndex(of: u) ?? 0) } label: { Label(u.lastPathComponent, systemImage: "play.circle") }
                        }
                    }
                }
                Section {
                    if library.linkedFolderEntries.isEmpty { Text("None yet. Tap “Link a folder”.").foregroundColor(.secondary) }
                    ForEach(library.linkedFolderEntries) { lf in
                        if let u = library.url(for: lf) {
                            NavigationLink(value: FolderItem(url: u)) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Label(lf.name, systemImage: "link")
                                    Text("\(library.videoCount(linked: lf)) videos").font(.caption).foregroundColor(.secondary)
                                }
                            }
                            .contextMenu {
                                Button(role: .destructive) { library.removeLinked(lf) } label: { Label("Remove link (keeps files)", systemImage: "minus.circle") }
                            }
                            .swipeActions { Button(role: .destructive) { library.removeLinked(lf) } label: { Label("Remove", systemImage: "minus.circle") } }
                        } else {
                            HStack {
                                Label("\(lf.name) (unavailable)", systemImage: "exclamationmark.triangle").foregroundColor(.secondary)
                                Spacer()
                                Button("Remove", role: .destructive) { library.removeLinked(lf) }.buttonStyle(.borderless)
                            }
                        }
                    }
                    Button { linkingFolder = true } label: { Label(library.linkedFolderEntries.isEmpty ? "Link a folder" : "Link another folder", systemImage: "plus.circle") }
                        .accessibilityIdentifier("linkAnotherFolder")
                } header: { Text("Linked folders") } footer: {
                    Text("Swipe or long-press to remove a link. Your files stay in Files. Pull down to rescan.")
                }
                Section {
                    NavigationLink(value: LinkedFilesRoute()) {
                        HStack(spacing: 14) {
                            Image(systemName: "doc.on.doc.fill").font(.title3).foregroundColor(.accentVP).frame(width: 40, height: 40)
                                .background(Color.accentVP.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
                            Text("Linked Files").font(.headline)
                            Spacer()
                            let n = library.linkedFileEntries.count
                            Text(n == 0 ? "None" : (n == 1 ? "1 file" : "\(n) files"))
                                .font(.caption.weight(.semibold)).foregroundColor(n == 0 ? .secondary : .black)
                                .padding(.horizontal, 9).padding(.vertical, 4)
                                .background(n == 0 ? Color.cardVP : Color.accentVP, in: Capsule())
                                .accessibilityIdentifier("linkedFilesCount")
                        }
                    }
                    .accessibilityIdentifier("linkedFilesButton")
                } footer: { Text("Single files you added from Files. They play in place — no copy.") }
                Section("Open in VPlayer") {
                    Text("In any app (Files, Telegram, Safari downloads, Terabox app), tap Share › VPlayer. Files from the Files app open in place; apps that only send a copy put it in Imported (see App storage in Library).").font(.footnote).foregroundColor(.secondary)
                }
            }
            .navigationTitle("Sources")
            .refreshable { await library.rescan() }
            .linkFolderPicker(isPresented: $linkingFolder)
            .navigationDestination(for: FolderItem.self) { f in FolderBrowserView(dir: f.url) }
            .navigationDestination(for: LinkedFilesRoute.self) { _ in LinkedFilesView() }
            .fileImporter(isPresented: $picking,
                          allowedContentTypes: pickMode == .linkFolder ? [.folder] : MediaFormats.importTypes + [.item],
                          allowsMultipleSelection: pickMode != .linkFolder) { r in
                guard case .success(let urls) = r else { return }
                switch pickMode {
                case .linkFolder: if let u = urls.first { library.addLinkedFolder(u) }
                case .linkFiles: linkFiles(urls)
                case .copyFiles: copyFiles(urls)
                }
            }
        }
    }

    private var photosSubtitle: String {
        if photos.canRead {
            let n = library.allItems.filter { $0.source == .photos }.count
            return photos.isLimited ? "\(n) videos · limited access — tap to select more" : "\(n) videos shown straight from Photos — no copies"
        }
        if photos.isDenied { return "Access is off — tap to open Settings" }
        return "Tap to show all your Photos videos (read in place, no copies)"
    }

    private func photosTapped() {
        if photos.notAsked { photos.requestAccess() }
        else if photos.isDenied { if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) } }
        else if photos.isLimited { photos.presentLimitedPicker() }
        else { photos.reload() }
    }

    private func pick(_ m: PickMode) { pickMode = m; picking = true }

    private func sourceRow(_ icon: String, _ title: String, _ sub: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.title3).foregroundColor(.accentVP).frame(width: 40, height: 40).background(Color.accentVP.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).foregroundColor(.primary)
                Text(sub).font(.caption).foregroundColor(.secondary)
            }
        }
    }

    /// Default: link in place (security-scoped bookmarks). Subtitle files are tiny, so they're copied.
    private func linkFiles(_ urls: [URL]) {
        let subs = urls.filter(MediaFormats.isSubtitle)
        for s in subs { _ = try? Paths.importCopy(s, to: Paths.imported) }
        let media = urls.filter { !MediaFormats.isSubtitle($0) }
        lastAdded = library.linkFiles(media).filter(MediaFormats.isMedia)
    }

    func copyFiles(_ urls: [URL]) {
        busy = "Copying \(urls.count) file(s)…"
        DispatchQueue.global(qos: .userInitiated).async {
            var out: [URL] = []
            for u in urls { if let d = try? Paths.importCopy(u, to: Paths.imported), MediaFormats.isMedia(d) { out.append(d) } }
            DispatchQueue.main.async { busy = nil; lastAdded = out; library.refresh() }
        }
    }
}

struct LinkedFilesRoute: Hashable {}

/// Sources › Linked Files: the single files linked from Files, with play, remove-link and permanent delete.
struct LinkedFilesView: View {
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var presenter: PlayerPresenter
    @State private var picking = false
    @State private var addRequest: PlaylistAddRequest?
    @State private var deleting: DeleteRequest?

    struct Entry: Identifiable { let lf: LinkedFolder; let url: URL?; var id: UUID { lf.id } }
    private var entries: [Entry] { library.linkedFileEntries.map { Entry(lf: $0, url: library.url(for: $0)) } }

    var body: some View {
        let list = entries
        let playable = list.compactMap(\.url)
        List {
            if list.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "doc.badge.plus").font(.largeTitle).foregroundColor(.secondary)
                    Text("No linked files yet").font(.headline)
                    Text("Tap “Add files” to pick videos from Files, iCloud Drive or a USB drive. They play in place — nothing is copied.")
                        .font(.caption).foregroundColor(.secondary).multilineTextAlignment(.center)
                    Button { picking = true } label: { Label("Add files", systemImage: "plus") }
                        .buttonStyle(.borderedProminent).tint(.accentVP).font(.footnote)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 30)
                .listRowBackground(Color.clear)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("linkedFilesEmpty")
            }
            ForEach(list) { e in
                if let u = e.url {
                    Button { presenter.play(playable, index: playable.firstIndex(of: u) ?? 0) } label: { row(e.lf, u) }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) { deleting = DeleteRequest(urls: [u]) } label: { Label("Delete", systemImage: "trash") }
                            Button { library.removeLinked(e.lf) } label: { Label("Remove from VPlayer", systemImage: "minus.circle") }.tint(.gray)
                        }
                        .contextMenu {
                            Button { presenter.play(playable, index: playable.firstIndex(of: u) ?? 0) } label: { Label("Play", systemImage: "play.fill") }
                            AddToPlaylistButton(urls: [u], request: $addRequest)
                            ShareLink(item: u) { Label("Share", systemImage: "square.and.arrow.up") }
                            Button { library.removeLinked(e.lf) } label: { Label("Remove from VPlayer (keeps the file)", systemImage: "minus.circle") }
                            Button(role: .destructive) { deleting = DeleteRequest(urls: [u]) } label: { Label("Delete", systemImage: "trash") }
                        }
                        .accessibilityIdentifier("linked_\(u.lastPathComponent)")
                } else {
                    HStack {
                        Label("\(e.lf.name) (unavailable)", systemImage: "exclamationmark.triangle").foregroundColor(.secondary)
                        Spacer()
                    }
                    .swipeActions { Button { library.removeLinked(e.lf) } label: { Label("Remove from VPlayer", systemImage: "minus.circle") }.tint(.gray) }
                }
            }
            if !list.isEmpty {
                Text("Swipe left: Remove from VPlayer keeps the file in Files; Delete removes it from your iPhone.")
                    .font(.caption).foregroundColor(.secondary).listRowBackground(Color.clear)
            }
        }
        .navigationTitle("Linked Files")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await library.rescan() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { picking = true } label: { Label("Add files", systemImage: "plus") }.accessibilityIdentifier("linkedFilesAdd")
            }
        }
        .playlistPicker($addRequest)
        .deleteConfirmation($deleting)
        .fileImporter(isPresented: $picking, allowedContentTypes: MediaFormats.importTypes + [.item], allowsMultipleSelection: true) { r in
            guard case .success(let urls) = r else { return }
            let subs = urls.filter(MediaFormats.isSubtitle)
            for s in subs { _ = try? Paths.importCopy(s, to: Paths.imported) }
            library.linkFiles(urls.filter { !MediaFormats.isSubtitle($0) })
        }
    }

    private func row(_ lf: LinkedFolder, _ u: URL) -> some View {
        HStack(spacing: 12) {
            ThumbBox(url: u, duration: library.item(for: u)?.duration, cornerRadius: 8).frame(width: 112, height: 63)
            VStack(alignment: .leading, spacing: 4) {
                Text(library.displayName(for: u)).font(.subheadline.weight(.semibold)).lineLimit(2).truncationMode(.middle).foregroundColor(.white)
                let size = library.size(of: u)
                Text([u.pathExtension.uppercased(), size > 0 ? Fmt.bytes(size) : nil].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundColor(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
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
    @State private var showStorage = false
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
                    Toggle("Auto Picture in Picture when leaving app", isOn: $s.autoPiP).accessibilityIdentifier("autoPiPToggle")
                    Toggle("Picture in Picture for MKV (VLC)", isOn: $s.vlcPiP).accessibilityIdentifier("vlcPiPToggle")
                    Toggle("Use AVPlayer for MP4/MOV (enables PiP)", isOn: $s.preferAVForNative)
                }
                Section {
                    Picker("HDR video", selection: $s.hdrVideo) {
                        Text("On").tag(true)
                        Text("Off (SDR tone-mapped)").tag(false)
                    }.accessibilityIdentifier("hdrVideoPicker")
                } header: { Text("Video") } footer: {
                    Text("iPhone camera videos are HDR. On shows them like the Photos app. Off converts them to standard range (dimmer, no bright highlights). Applies from the next video you open.")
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
                    Button { showStorage = true } label: { LabeledContent("App storage", value: Fmt.bytes(library.storageUsed)) }
                        .foregroundColor(.primary)
                    LabeledContent("Videos (all sources)", value: "\(library.allItems.count)")
                    Toggle("Hide duplicates (same video in Files and Photos)", isOn: $s.hideDuplicates).tint(.accentVP)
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
            .sheet(isPresented: $showStorage) { StorageSheet() }
        }
    }
}
