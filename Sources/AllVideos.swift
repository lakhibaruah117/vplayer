import SwiftUI
import Photos

/// Navigation value for the merged "All Videos" view (optionally pre-filtered).
struct AllVideosRoute: Hashable {
    var filter: SourceFilter = .all
    var linkedOnly = false
}

/// Sort pickers shared by every menu (mode + ascending/descending).
struct SortPickerItems: View {
    @ObservedObject var settings = AppSettings.shared
    var mode: SortMode { SortMode(rawValue: settings.sortRaw) ?? .date }
    var body: some View {
        Picker("Sort by", selection: Binding(get: { settings.sortRaw }, set: { v in
            settings.sortRaw = v
            settings.sortAscending = (SortMode(rawValue: v) ?? .date).defaultAscending
        })) {
            ForEach(SortMode.allCases) { m in Text(m.label).tag(m.rawValue) }
        }
        Picker("Order", selection: $settings.sortAscending) {
            Text(Self.orderLabel(mode, ascending: true)).tag(true)
            Text(Self.orderLabel(mode, ascending: false)).tag(false)
        }
    }
    static func orderLabel(_ m: SortMode, ascending: Bool) -> String {
        switch m {
        case .name: return ascending ? "A → Z" : "Z → A"
        case .date, .created: return ascending ? "Oldest first" : "Newest first"
        case .size: return ascending ? "Smallest first" : "Largest first"
        case .duration: return ascending ? "Shortest first" : "Longest first"
        }
    }
}

/// Prompts for Photos access / more photos when needed.
struct PhotosAccessBanner: View {
    @ObservedObject var photos = PhotosLibrary.shared
    var body: some View {
        if photos.notAsked {
            card(icon: "photo.on.rectangle.angled", title: "Show your Photos videos here",
                 text: "VPlayer plays them straight from your Photos library — nothing is copied, no extra space used.",
                 button: "Allow access", id: "allowPhotosAccess") { photos.requestAccess() }
        } else if photos.isDenied {
            card(icon: "photo.badge.exclamationmark", title: "Photos access is off",
                 text: "Turn it on in Settings › VPlayer › Photos (Full Access) to see all your videos here.",
                 button: "Open Settings", id: "openPhotosSettings") {
                if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
            }
        } else if photos.isLimited {
            HStack(spacing: 10) {
                Image(systemName: "photo.badge.plus").foregroundColor(.accentVP)
                Text("VPlayer sees only the videos you picked.").font(.caption).foregroundColor(.secondary)
                Spacer()
                Button("Select more photos") { photos.presentLimitedPicker() }.font(.caption.weight(.semibold))
                    .accessibilityIdentifier("selectMorePhotos")
            }
            .padding(10).background(Color.cardVP, in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 16)
        }
    }
    private func card(icon: String, title: String, text: String, button: String, id: String, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon).font(.subheadline.weight(.semibold))
            Text(text).font(.caption).foregroundColor(.secondary)
            Button(button, action: action).buttonStyle(.borderedProminent).tint(.accentVP).font(.footnote).accessibilityIdentifier(id)
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.cardVP, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 16)
    }
}

/// The merged list: Photos library + linked Files + the app's own folders, with source chips and sorting.
struct AllVideosContent: View {
    var search: String = ""
    var filterOverride: Binding<SourceFilter>? = nil
    var linkedOnly = false
    var selecting = false
    @Binding var selection: Set<URL>
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var presenter: PlayerPresenter
    @ObservedObject var settings = AppSettings.shared
    @ObservedObject var photos = PhotosLibrary.shared

    private var filter: Binding<SourceFilter> {
        filterOverride ?? Binding(get: { SourceFilter(rawValue: settings.sourceFilterRaw) ?? .all }, set: { settings.sourceFilterRaw = $0.rawValue })
    }
    private var mode: SortMode { SortMode(rawValue: settings.sortRaw) ?? .date }

    private var base: [MediaItem] {
        guard linkedOnly else { return library.allItems }
        let linked = Set(library.linkedFileEntries.compactMap { library.url(for: $0)?.standardizedFileURL })
        return library.allItems.filter { $0.url.isFileURL && linked.contains($0.url.standardizedFileURL) }
    }

    var body: some View {
        let all = base
        let items = library.sorted(LibraryQuery.filter(all, source: linkedOnly ? .all : filter.wrappedValue, search: search),
                                   by: mode, ascending: settings.sortAscending)
        VStack(alignment: .leading, spacing: 12) {
            if !linkedOnly { chips(all) }
            HStack(spacing: 12) {
                Text(search.isEmpty ? "\(items.count) videos" : "\(items.count) results").font(.caption).foregroundColor(.secondary)
                    .accessibilityIdentifier("allVideosCount")
                Spacer()
                Menu {
                    SortPickerItems()
                } label: {
                    Label("\(mode.label) · \(SortPickerItems.orderLabel(mode, ascending: settings.sortAscending))", systemImage: "arrow.up.arrow.down")
                        .font(.caption.weight(.semibold))
                }
                .accessibilityIdentifier("sortMenu")
                Button { settings.gridMode.toggle() } label: { Image(systemName: settings.gridMode ? "list.bullet" : "square.grid.2x2") }
                    .accessibilityIdentifier("gridListToggle")
                    .accessibilityLabel(settings.gridMode ? "Show as list" : "Show as grid")
            }
            .padding(.horizontal, 16)
            if !linkedOnly && (filter.wrappedValue == .all || filter.wrappedValue == .photos) { PhotosAccessBanner() }
            if !items.isEmpty && search.isEmpty {
                HStack(spacing: 12) {
                    Button { presenter.play(items.map(\.url), index: 0) } label: { Label("Play all", systemImage: "play.fill").frame(maxWidth: .infinity) }
                        .buttonStyle(.borderedProminent)
                    Button { presenter.play(items.map(\.url).shuffled(), index: 0, shuffle: true) } label: { Label("Shuffle", systemImage: "shuffle").frame(maxWidth: .infinity) }
                        .buttonStyle(.bordered)
                }.tint(.accentVP).padding(.horizontal, 16)
            }
            if items.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "film.stack").font(.largeTitle).foregroundColor(.secondary)
                    Text(search.isEmpty ? "No videos here yet" : "No matches").font(.headline)
                    if search.isEmpty {
                        Text("Allow Photos access, add files or folders from Files in Sources, download in Network, or use “Open in VPlayer” from any app.")
                            .font(.caption).foregroundColor(.secondary).multilineTextAlignment(.center)
                    }
                }.frame(maxWidth: .infinity).padding(30)
            }
            MediaCollection(items: items, grid: settings.gridMode, selecting: selecting, selection: $selection)
        }
    }

    private func chips(_ all: [MediaItem]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(SourceFilter.allCases) { f in
                    let n = f == .all ? all.count : all.filter { f.matches($0.source) }.count
                    let on = filter.wrappedValue == f
                    Button { filter.wrappedValue = f } label: {
                        HStack(spacing: 5) {
                            Image(systemName: f.icon).font(.caption2)
                            Text("\(f.rawValue) \(n)").font(.caption.weight(.semibold))
                        }
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .foregroundColor(on ? .black : .white)
                        .background(on ? Color.accentVP : Color.cardVP, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("chip_\(f.rawValue)")
                }
            }.padding(.horizontal, 16)
        }
    }
}

/// Full-screen All Videos page (also used for the Photos and Linked files smart folders).
struct AllVideosPage: View {
    let route: AllVideosRoute
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var presenter: PlayerPresenter
    @State private var filter: SourceFilter
    @State private var search = ""
    @State private var selecting = false
    @State private var selection = Set<URL>()

    init(route: AllVideosRoute) {
        self.route = route
        _filter = State(initialValue: route.filter)
    }

    var body: some View {
        ScrollView {
            AllVideosContent(search: search, filterOverride: $filter, linkedOnly: route.linkedOnly, selecting: selecting, selection: $selection)
                .padding(.vertical, 10).padding(.bottom, 30)
        }
        .background(Color.bgVP.ignoresSafeArea())
        .navigationTitle(route.linkedOnly ? "Linked files" : "All Videos")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: "Search all videos")
        .refreshable { library.refresh(); PhotosLibrary.shared.reload() }
        .toolbar {
            Button(selecting ? "Done" : "Select") { selecting.toggle(); selection = [] }
        }
        .safeAreaInset(edge: .bottom) {
            if selecting {
                HStack(spacing: 22) {
                    Text("\(selection.count) selected").font(.subheadline.weight(.semibold))
                    Spacer()
                    Button { presenter.play(Array(selection), index: 0) } label: { Image(systemName: "play.fill") }.disabled(selection.isEmpty)
                    Menu {
                        Button { library.createPlaylist("", with: Array(selection)); selecting = false } label: { Label("New playlist", systemImage: "plus") }
                        ForEach(library.playlists) { p in Button(p.name) { library.add(Array(selection), toPlaylist: p.id); selecting = false } }
                    } label: { Image(systemName: "text.badge.plus") }.disabled(selection.isEmpty)
                }.font(.title3).padding(.horizontal, 20).padding(.vertical, 12).background(.bar)
            }
        }
    }
}

/// What "App storage" is made of, and the one-tap cleanup of duplicate copies.
struct StorageSheet: View {
    @ObservedObject var library = LibraryStore.shared
    @ObservedObject var photos = PhotosLibrary.shared
    @Environment(\.dismiss) private var dismiss
    @State private var confirmRemove = false
    @State private var freed: Int64?

    var body: some View {
        let st = library.storage
        let photoCount = library.allItems.filter { $0.source == .photos }.count
        let linkedCount = library.allItems.filter { $0.source == .linked }.count
        NavigationStack {
            List {
                Section {
                    LabeledContent("App storage", value: Fmt.bytes(st.total)).font(.headline)
                } footer: { Text("Only the files VPlayer itself keeps on your iPhone.") }

                Section("What's using it") {
                    row("arrow.down.circle.fill", "Downloads & Terabox", st.downloads, st.downloadsCount,
                        "Videos you downloaded. They exist only in VPlayer.")
                    row("doc.on.doc.fill", "Imported copies", st.imported, st.importedCount,
                        "Duplicates made by older imports, Photos imports, or apps that only allow sending a copy.")
                    if st.otherCount > 0 {
                        row("folder.fill", "Your VPlayer folders", st.other, st.otherCount, "Files you put in VPlayer's own folders.")
                    }
                }

                Section {
                    Button(role: .destructive) { confirmRemove = true } label: {
                        Label("Remove imported copies (\(Fmt.bytes(st.imported)))", systemImage: "trash")
                    }
                    .disabled(st.importedCount == 0)
                    .accessibilityIdentifier("removeImportedCopies")
                    if let freed { Text("Freed \(Fmt.bytes(freed)).").font(.footnote).foregroundColor(.green) }
                } footer: {
                    Text("Deletes VPlayer's Imported and From Photos folders. Your Photos library and Files are not touched. If a copy's original is no longer in the other app, that video is gone for good.")
                }

                Section {
                    Label("Photos library · \(photoCount) videos", systemImage: "photo.on.rectangle")
                    Label("Linked from Files · \(linkedCount) videos", systemImage: "link")
                } header: { Text("Uses no extra space") } footer: {
                    Text("These play straight from Photos and Files, so they take up no space in VPlayer. New videos from Files are linked in place, not copied.")
                }
            }
            .navigationTitle("Storage").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() }.accessibilityIdentifier("storageDone") }
            .confirmationDialog("Remove \(st.importedCount) imported copies?", isPresented: $confirmRemove, titleVisibility: .visible) {
                Button("Remove (\(Fmt.bytes(st.imported)))", role: .destructive) { freed = library.removeCopies(includeImported: true) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Copies of Photos videos are switched to the Photos originals where the names match, keeping watch progress and playlists.")
            }
        }
    }

    private func row(_ icon: String, _ title: String, _ bytes: Int64, _ count: Int, _ note: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).foregroundColor(.accentVP).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(title).font(.subheadline.weight(.semibold))
                    Spacer()
                    Text(Fmt.bytes(bytes)).font(.subheadline.monospacedDigit())
                }
                Text("\(count) files · \(note)").font(.caption).foregroundColor(.secondary)
            }
        }
    }
}
