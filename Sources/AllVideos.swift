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

/// Menu: All / Video / Audio + per-format multi-select built from the formats present (with counts).
struct TypeFilterMenu: View {
    @Binding var filter: TypeFilter
    let items: [MediaItem]
    var body: some View {
        Menu {
            Picker("Type", selection: Binding(get: { filter.kind }, set: { k in
                filter.kind = k
                // drop formats that don't belong to the new kind
                let allowed = Set(TypeFilter(kind: k).availableFormats(in: items).map(\.ext))
                filter.formats = filter.formats.intersection(allowed)
            })) {
                ForEach(TypeFilter.Kind.allCases) { k in
                    let n = TypeFilter(kind: k).apply(items).count
                    Text("\(k.rawValue) (\(n))").tag(k)
                }
            }
            let formats = TypeFilter(kind: filter.kind).availableFormats(in: items)
            if !formats.isEmpty {
                Section("Formats") {
                    ForEach(formats, id: \.ext) { f in
                        Toggle(isOn: Binding(get: { filter.formats.contains(f.ext) }, set: { on in
                            if on { filter.formats.insert(f.ext) } else { filter.formats.remove(f.ext) }
                        })) { Text("\(f.ext.uppercased()) (\(f.count))") }
                    }
                }
            }
            if filter.isActive {
                Button(role: .destructive) { filter = TypeFilter() } label: { Label("Clear type filter", systemImage: "xmark.circle") }
            }
        } label: {
            Image(systemName: filter.isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                .foregroundColor(filter.isActive ? .accentVP : .white)
        }
        .accessibilityIdentifier("typeFilterMenu")
        .accessibilityLabel("File type filter")
    }
}

/// Source chips (All / Photos / Files / Downloaded) in a horizontal scroller.
struct SourceChips: View {
    @Binding var filter: SourceFilter
    let counts: (SourceFilter) -> Int
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(SourceFilter.allCases) { f in
                    let on = filter == f
                    Button { filter = f } label: {
                        HStack(spacing: 5) {
                            Image(systemName: f.icon).font(.caption2)
                            Text("\(f.rawValue) \(counts(f))").font(.caption.weight(.semibold))
                        }
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .foregroundColor(on ? .black : .white)
                        .background(on ? Color.accentVP : Color.cardVP, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("chip_\(f.rawValue)")
                }
            }
            .padding(.leading, 16).padding(.trailing, 28).padding(.vertical, 8)
        }
        .frame(height: 46)
    }
}

/// The merged list: Photos library + linked Files + the app's own folders, with source chips, type filter and sorting.
struct AllVideosContent: View {
    var search: String = ""
    var filterOverride: Binding<SourceFilter>? = nil
    var linkedOnly = false
    var selecting = false
    /// Chips are drawn by the parent (pinned under the nav bar) when false.
    var showChips = true
    @Binding var selection: Set<URL>
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var presenter: PlayerPresenter
    @ObservedObject var settings = AppSettings.shared
    @ObservedObject var photos = PhotosLibrary.shared
    @State private var typeFilter: TypeFilter
    private let screenKey: String

    init(search: String = "", filterOverride: Binding<SourceFilter>? = nil, linkedOnly: Bool = false, selecting: Bool = false,
         showChips: Bool = true, screenKey: String? = nil, selection: Binding<Set<URL>>) {
        self.search = search; self.filterOverride = filterOverride; self.linkedOnly = linkedOnly
        self.selecting = selecting; self.showChips = showChips; self._selection = selection
        let key = screenKey ?? (search.isEmpty ? (linkedOnly ? "linkedFiles" : "allVideos") : "search")
        self.screenKey = key
        _typeFilter = State(initialValue: TypeFilter.load(key))
    }

    private var filter: Binding<SourceFilter> {
        filterOverride ?? Binding(get: { SourceFilter(rawValue: settings.sourceFilterRaw) ?? .all }, set: { settings.sourceFilterRaw = $0.rawValue })
    }
    private var mode: SortMode { SortMode(rawValue: settings.sortRaw) ?? .date }

    private var base: [MediaItem] {
        guard linkedOnly else {
            guard settings.hideDuplicates else { return library.allItems }
            let ps = PlaybackStore.shared
            return LibraryQuery.dedupe(library.allItems) { $0.duration ?? ps.duration($0.url) }
        }
        let linked = Set(library.linkedFileEntries.compactMap { library.url(for: $0)?.standardizedFileURL })
        return library.allItems.filter { $0.url.isFileURL && linked.contains($0.url.standardizedFileURL) }
    }

    var body: some View {
        let all = base
        let bySource = LibraryQuery.filter(all, source: linkedOnly ? .all : filter.wrappedValue, search: search)
        let items = library.sorted(typeFilter.apply(bySource), by: mode, ascending: settings.sortAscending)
        VStack(alignment: .leading, spacing: 12) {
            if !linkedOnly && showChips {
                SourceChips(filter: filter) { f in typeFilter.apply(LibraryQuery.filter(all, source: f, search: search)).count }
            }
            HStack(spacing: 12) {
                Text(search.isEmpty ? "\(items.count) \(items.count == 1 ? "item" : "items")" : "\(items.count) results").font(.caption).foregroundColor(.secondary)
                    .accessibilityIdentifier("allVideosCount")
                Spacer()
                Menu {
                    SortPickerItems()
                } label: {
                    Label(headerLabel, systemImage: "arrow.up.arrow.down")
                        .font(.caption.weight(.semibold)).lineLimit(1)
                }
                .accessibilityIdentifier("sortMenu")
                TypeFilterMenu(filter: $typeFilter, items: bySource)
                Button { settings.gridMode.toggle() } label: { Image(systemName: settings.gridMode ? "list.bullet" : "square.grid.2x2") }
                    .accessibilityIdentifier("gridListToggle")
                    .accessibilityLabel(settings.gridMode ? "Show as list" : "Show as grid")
            }
            .padding(.horizontal, 16)
            if !linkedOnly && (filter.wrappedValue == .all || filter.wrappedValue == .photos) { PhotosAccessBanner() }
            if !linkedOnly && search.isEmpty && (filter.wrappedValue == .all || filter.wrappedValue == .files) {
                LinkFilesFolderCard(showHide: filter.wrappedValue != .files)
            }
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
                    Text(search.isEmpty ? (typeFilter.isActive ? "Nothing matches this file type" : "No videos here yet") : "No matches").font(.headline)
                    if typeFilter.isActive { Button("Clear type filter") { typeFilter = TypeFilter() }.font(.footnote) }
                    else if search.isEmpty {
                        Text("Allow Photos access, link a Files folder, download in Network, or use “Open in VPlayer” from any app.")
                            .font(.caption).foregroundColor(.secondary).multilineTextAlignment(.center)
                    }
                }.frame(maxWidth: .infinity).padding(30)
            }
            MediaCollection(items: items, grid: settings.gridMode, selecting: selecting, selection: $selection)
        }
        .onChange(of: typeFilter) { _, f in f.save(screenKey) }
    }

    private var headerLabel: String {
        ([mode.label, SortPickerItems.orderLabel(mode, ascending: settings.sortAscending)] + [typeFilter.label].compactMap { $0 }).joined(separator: " · ")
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
    @State private var addRequest: PlaylistAddRequest?
    @State private var deleting: DeleteRequest?

    init(route: AllVideosRoute) {
        self.route = route
        _filter = State(initialValue: route.filter)
    }

    private var screenKey: String { route.linkedOnly ? "linkedFiles" : (route.filter == .photos ? "photos" : "allVideosPage") }

    var body: some View {
        ScrollView {
            AllVideosContent(search: search, filterOverride: $filter, linkedOnly: route.linkedOnly, selecting: selecting,
                             showChips: false, screenKey: search.isEmpty ? screenKey : "search", selection: $selection)
                .id(search.isEmpty ? screenKey : "search")
                .padding(.vertical, 10).padding(.bottom, 30)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if !route.linkedOnly {
                SourceChips(filter: $filter) { f in LibraryQuery.filter(library.allItems, source: f, search: search).count }
                    .background(Color.bgVP)
            }
        }
        .background(Color.bgVP.ignoresSafeArea())
        .navigationTitle(route.linkedOnly ? "Linked files" : (route.filter == .photos ? "Photos" : "All Videos"))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: "Search all videos")
        .refreshable { await library.rescan() }
        .playlistPicker($addRequest) { selection = []; selecting = false }
        .deleteConfirmation($deleting) { selection = []; selecting = false }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { library.refreshAll() } label: { Image(systemName: "arrow.clockwise") }.accessibilityLabel("Refresh")
                Button(selecting ? "Done" : "Select") { selecting.toggle(); selection = [] }.accessibilityIdentifier("allVideosSelect")
            }
        }
        .safeAreaInset(edge: .bottom) {
            if selecting {
                HStack(spacing: 22) {
                    Text("\(selection.count) selected").font(.subheadline.weight(.semibold))
                    Spacer()
                    Button { presenter.play(Array(selection), index: 0) } label: { Image(systemName: "play.fill") }.disabled(selection.isEmpty)
                    Button { addRequest = PlaylistAddRequest(urls: library.allItems.map(\.url).filter { selection.contains($0) }) } label: { Image(systemName: "text.badge.plus") }
                        .disabled(selection.isEmpty).accessibilityIdentifier("selectionAddToPlaylist").accessibilityLabel("Add to playlist")
                    DeleteSelectionButton(selection: selection) { deleting = DeleteRequest(urls: library.allItems.map(\.url).filter { selection.contains($0) && DeletePlan.canDelete($0) }) }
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
