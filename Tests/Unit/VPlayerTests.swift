import XCTest
import AVKit
import CoreMedia
import UIKit
import AVFoundation
import MobileVLCKit
@testable import VPlayer

final class SubtitleTests: XCTestCase {
    func testSRT() {
        let srt = "1\n00:00:01,000 --> 00:00:02,500\nHello <i>world</i>\n\n2\n00:00:03,000 --> 00:00:04,000\nLine two\nsecond line\n"
        let cues = SubtitleParser.parseSRT(srt)
        XCTAssertEqual(cues.count, 2)
        XCTAssertEqual(cues[0].start, 1.0, accuracy: 0.001)
        XCTAssertEqual(cues[0].end, 2.5, accuracy: 0.001)
        XCTAssertEqual(cues[0].text, "Hello world")
        XCTAssertEqual(SubtitleParser.cue(at: 1.5, in: cues), "Hello world")
        XCTAssertNil(SubtitleParser.cue(at: 2.7, in: cues))
        XCTAssertEqual(SubtitleParser.cue(at: 3.5, in: cues), "Line two\nsecond line")
    }
    func testVTT() {
        let vtt = "WEBVTT\n\n00:00:00.500 --> 00:00:01.000 align:start\nHi\n"
        let cues = SubtitleParser.parseSRT(vtt)
        XCTAssertEqual(cues.count, 1)
        XCTAssertEqual(cues[0].start, 0.5, accuracy: 0.001)
    }
    func testASS() {
        let ass = "[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\nDialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,{\\b1}Bold, comma\\Nnext\n"
        let cues = SubtitleParser.parseASS(ass)
        XCTAssertEqual(cues.count, 1)
        XCTAssertEqual(cues[0].text, "Bold, comma\nnext")
        XCTAssertEqual(cues[0].end, 3.0, accuracy: 0.001)
    }
}

final class FormatAndPathTests: XCTestCase {
    func testMediaDetection() {
        XCTAssertTrue(MediaFormats.isMedia(URL(fileURLWithPath: "/a/b.MKV")))
        XCTAssertTrue(MediaFormats.isMedia(URL(fileURLWithPath: "/a/b.mp4")))
        XCTAssertTrue(MediaFormats.isMedia(URL(fileURLWithPath: "/a/b.flac")))
        XCTAssertFalse(MediaFormats.isMedia(URL(fileURLWithPath: "/a/b.txt")))
        XCTAssertTrue(MediaFormats.isSubtitle(URL(fileURLWithPath: "/a/b.srt")))
    }
    func testUniqueAndImport() throws {
        let dir = Paths.ensure(Paths.documents.appendingPathComponent("UT-\(UUID().uuidString)", isDirectory: true))
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = dir.appendingPathComponent("movie.mp4")
        try Data([1, 2, 3]).write(to: a)
        let u = Paths.unique(in: dir, name: "movie.mp4")
        XCTAssertEqual(u.lastPathComponent, "movie (2).mp4")
        // import from outside Documents copies in
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ext-\(UUID().uuidString).mkv")
        try Data([9, 9]).write(to: tmp)
        let imported = try Paths.importCopy(tmp, to: dir)
        XCTAssertTrue(FileManager.default.fileExists(atPath: imported.path))
        XCTAssertEqual(imported.deletingLastPathComponent().standardizedFileURL, dir.standardizedFileURL)
        // importing a file already in Documents returns it unchanged
        XCTAssertEqual(try Paths.importCopy(a, to: dir), a)
    }
    func testTimeFormat() {
        XCTAssertEqual(Fmt.time(65), "01:05")
        XCTAssertEqual(Fmt.time(3725), "1:02:05")
        XCTAssertEqual(Fmt.time(.nan), "--:--")
    }
}

final class PlaybackStoreTests: XCTestCase {
    func testResumePositionAndFinish() {
        let url = Paths.documents.appendingPathComponent("ut-resume-\(UUID().uuidString).mp4")
        let s = PlaybackStore.shared
        s.save(position: 42, duration: 100, for: url)
        XCTAssertEqual(s.position(url), 42, accuracy: 0.01)
        XCTAssertEqual(s.duration(url) ?? 0, 100, accuracy: 0.01)
        XCTAssertEqual(s.progress(url), 0.42, accuracy: 0.001)
        s.save(position: 98, duration: 100, for: url) // >95% = finished, resume resets
        XCTAssertEqual(s.position(url), 0, accuracy: 0.01)
    }
    func testRenameKeepsProgress() {
        let a = Paths.documents.appendingPathComponent("ut-a-\(UUID().uuidString).mp4")
        let b = Paths.documents.appendingPathComponent("ut-b-\(UUID().uuidString).mp4")
        PlaybackStore.shared.save(position: 10, duration: 50, for: a)
        PlaybackStore.shared.rename(from: a, to: b)
        XCTAssertEqual(PlaybackStore.shared.position(b), 10, accuracy: 0.01)
        XCTAssertEqual(PlaybackStore.shared.position(a), 0, accuracy: 0.01)
    }
    func testRemoteKey() {
        let u = URL(string: "https://example.com/v.m3u8")!
        XCTAssertEqual(PlaybackStore.key(u), u.absoluteString)
    }
}

final class LibraryTests: XCTestCase {
    var dir: URL!
    override func setUp() {
        dir = Paths.ensure(Paths.documents.appendingPathComponent("UTLib-\(UUID().uuidString)", isDirectory: true))
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func testPlaylistsCRUD() {
        let lib = LibraryStore.shared
        let u1 = dir.appendingPathComponent("one.mp4"), u2 = dir.appendingPathComponent("two.mkv"), u3 = dir.appendingPathComponent("three.avi")
        let p = lib.createPlaylist("UT List", with: [u1])
        lib.add([u2, u3, u1], toPlaylist: p.id) // u1 not duplicated
        var cur = lib.playlists.first { $0.id == p.id }!
        XCTAssertEqual(lib.urls(of: cur).map(\.lastPathComponent), ["one.mp4", "two.mkv", "three.avi"])
        lib.moveItems(from: IndexSet(integer: 2), to: 0, inPlaylist: p.id)
        cur = lib.playlists.first { $0.id == p.id }!
        XCTAssertEqual(lib.urls(of: cur).map(\.lastPathComponent), ["three.avi", "one.mp4", "two.mkv"])
        lib.removeItems(at: IndexSet(integer: 1), fromPlaylist: p.id)
        cur = lib.playlists.first { $0.id == p.id }!
        XCTAssertEqual(cur.items.count, 2)
        lib.renamePlaylist(p.id, to: "Renamed")
        XCTAssertEqual(lib.playlists.first { $0.id == p.id }?.name, "Renamed")
        lib.deletePlaylist(p.id)
        XCTAssertNil(lib.playlists.first { $0.id == p.id })
    }
    func testDefaultPlaylistName() {
        let lib = LibraryStore.shared
        let p = lib.createPlaylist("")
        XCTAssertTrue(p.name.hasPrefix("Playlist "))
        lib.deletePlaylist(p.id)
    }
    func testFolderContentsCreateMoveRename() throws {
        let lib = LibraryStore.shared
        try Data([1]).write(to: dir.appendingPathComponent("a.mp4"))
        try Data([1]).write(to: dir.appendingPathComponent("notes.txt"))
        lib.createFolder(named: "Sub", in: dir)
        var c = lib.contents(of: dir)
        XCTAssertEqual(c.files.map(\.fileName), ["a.mp4"])
        XCTAssertEqual(c.folders.map(\.name), ["Sub"])
        let sub = dir.appendingPathComponent("Sub")
        lib.move([dir.appendingPathComponent("a.mp4")], to: sub)
        c = lib.contents(of: dir)
        XCTAssertTrue(c.files.isEmpty)
        // videoCount reads the library scan (same numbers All Videos shows); the scan runs in the background,
        // so wait for it before asserting (the old test asserted before the scan finished).
        let scanned = expectation(description: "scan after move")
        lib.refresh { scanned.fulfill() }
        wait(for: [scanned], timeout: 10)
        XCTAssertEqual(lib.videoCount(in: dir), 1)
        XCTAssertEqual(lib.videoCount(in: sub), 1)
        XCTAssertEqual(lib.videoCountOnDisk(in: dir), 1)
        let item = MediaItem(url: sub.appendingPathComponent("a.mp4"))
        lib.rename(item, to: "Better Name")
        XCTAssertTrue(FileManager.default.fileExists(atPath: sub.appendingPathComponent("Better Name.mp4").path))
        lib.renameFolder(FolderItem(url: sub), to: "Season 1")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("Season 1/Better Name.mp4").path))
        lib.delete([dir.appendingPathComponent("Season 1")])
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("Season 1").path))
    }
    func testRefreshFindsVideosAndSorts() throws {
        let lib = LibraryStore.shared
        try Data(repeating: 0, count: 10).write(to: dir.appendingPathComponent("b.mp4"))
        try Data(repeating: 0, count: 30).write(to: dir.appendingPathComponent("a.mkv"))
        let exp = expectation(description: "refresh")
        lib.refresh { exp.fulfill() }
        wait(for: [exp], timeout: 30)
        let mine = lib.allItems.filter { $0.url.path.hasPrefix(self.dir.path) }
        XCTAssertEqual(mine.count, 2)
        XCTAssertEqual(lib.sorted(mine, by: .name).map(\.fileName), ["a.mkv", "b.mp4"])
        XCTAssertEqual(lib.sorted(mine, by: .size).map(\.fileName), ["a.mkv", "b.mp4"])
    }
    func testSpecialFoldersExist() {
        XCTAssertTrue(FileManager.default.fileExists(atPath: Paths.terabox.path))
        XCTAssertEqual(Paths.terabox.lastPathComponent, "Terabox Downloads")
        XCTAssertTrue(FileManager.default.fileExists(atPath: Paths.downloads.path))
    }
}

final class DownloadManagerTests: XCTestCase {
    func testContentDisposition() {
        XCTAssertEqual(DownloadManager.filename(fromContentDisposition: "attachment; filename=\"My Movie.mkv\""), "My Movie.mkv")
        XCTAssertEqual(DownloadManager.filename(fromContentDisposition: "attachment;filename*=UTF-8''%E0%A6%85%20show.mp4"), "অ show.mp4")
        XCTAssertNil(DownloadManager.filename(fromContentDisposition: "inline"))
        XCTAssertNil(DownloadManager.filename(fromContentDisposition: nil))
    }
    func testSanitizeAndDestination() {
        XCTAssertEqual(DownloadManager.sanitize("a/b:c?.mp4"), "a_b_c_.mp4")
        let d = DownloadManager.destinationDir(root: "terabox", subfolder: "Movies/../Show S1")
        XCTAssertEqual(d.lastPathComponent, "Show S1")
        XCTAssertEqual(d.deletingLastPathComponent().lastPathComponent, "Movies")
        XCTAssertTrue(d.path.hasPrefix(Paths.terabox.path))
        try? FileManager.default.removeItem(at: Paths.terabox.appendingPathComponent("Movies"))
    }
    func testFinalNameUsesHeadersWhenNeeded() {
        let url = URL(string: "https://d.terabox.com/file/abc123?fid=1")!
        let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Disposition": "attachment; filename=\"Episode 1.mkv\"", "Content-Type": "video/x-matroska"])
        XCTAssertEqual(DownloadManager.finalName(preferred: "abc123", response: resp), "Episode 1.mkv")
        // preferred name from Terabox page wins
        XCTAssertEqual(DownloadManager.finalName(preferred: "Original Name.mp4", response: resp), "Original Name.mp4")
        let resp2 = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "video/mp4"])
        XCTAssertEqual(DownloadManager.finalName(preferred: "clip", response: resp2), "clip.mp4")
    }
    func testPlaceIntoTeraboxSubfolder() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data([1, 2, 3]).write(to: tmp)
        let meta = DownloadMeta(id: UUID(), name: "Ep 2.mp4", subfolder: "UT Show", destRoot: "terabox", source: "https://x")
        let dest = try DownloadManager.place(tempFile: tmp, meta: meta, response: nil)
        XCTAssertEqual(dest.lastPathComponent, "Ep 2.mp4")
        XCTAssertEqual(dest.deletingLastPathComponent().lastPathComponent, "UT Show")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dest.path))
        try? FileManager.default.removeItem(at: Paths.terabox.appendingPathComponent("UT Show"))
    }
    func testRealDownloadFromLocalFile() throws {
        // Foreground manager downloading a file:// URL exercises the full delegate path.
        let src = FileManager.default.temporaryDirectory.appendingPathComponent("src-\(UUID().uuidString).mp4")
        try Data(repeating: 7, count: 4096).write(to: src)
        let dm = DownloadManager(background: false)
        let id = dm.start(url: src, suggestedName: "ut-download.mp4")
        let exp = expectation(description: "download done")
        var finalURL: URL?
        func poll() {
            if let it = dm.items.first(where: { $0.id == id }) {
                switch it.state {
                case .done: finalURL = it.fileURL; exp.fulfill(); return
                case .failed, .cancelled: exp.fulfill(); return
                default: break
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: poll)
        }
        poll()
        wait(for: [exp], timeout: 20)
        let f = try XCTUnwrap(finalURL, "download did not finish: \(String(describing: dm.items.first?.state))")
        XCTAssertEqual(try Data(contentsOf: f).count, 4096)
        XCTAssertTrue(f.path.hasPrefix(Paths.downloads.path))
        try? FileManager.default.removeItem(at: f)
    }
    func testTeraboxHostDetection() {
        XCTAssertTrue(TeraboxModel.looksLikeTeraboxFileHost(URL(string: "https://d.terabox.com/file/abc")!))
        XCTAssertTrue(TeraboxModel.looksLikeTeraboxFileHost(URL(string: "https://data.1024tera.com/file/xyz")!))
        XCTAssertFalse(TeraboxModel.looksLikeTeraboxFileHost(URL(string: "https://www.terabox.com/sharing/link?surl=1")!))
        XCTAssertTrue(TeraboxModel.isVideoName("Ep 1.mkv"))
        XCTAssertFalse(TeraboxModel.isVideoName("cover.jpg"))
    }
}

// MARK: - All Videos: merge / filter / sort / sources

final class LibraryQueryTests: XCTestCase {
    private func item(_ name: String, _ source: MediaSource, size: Int64 = 0, created: TimeInterval = 0, added: TimeInterval = 0, dur: Double? = nil) -> MediaItem {
        let url: URL
        switch source {
        case .photos: url = PhotoURL.make(id: "ID-\(name)/L0/001", name: name)
        case .linked: url = URL(fileURLWithPath: "/tmp/linked/\(name)")
        case .downloaded: url = Paths.downloads.appendingPathComponent(name)
        case .app: url = Paths.imported.appendingPathComponent(name)
        }
        return MediaItem(url: url, size: size, date: Date(timeIntervalSince1970: created), dateAdded: Date(timeIntervalSince1970: added), duration: dur, source: source)
    }

    func testMergeDropsDuplicates() {
        let a = item("a.mp4", .linked), b = item("b.mov", .photos), c = item("c.mkv", .downloaded)
        let merged = LibraryQuery.merge([[a, c], [b, a, c]])
        XCTAssertEqual(merged.map(\.fileName), ["a.mp4", "c.mkv", "b.mov"])
    }

    func testMergeTreatsPrivateVarPathsAsSame() {
        let a = MediaItem(url: URL(fileURLWithPath: "/var/mobile/x/v.mp4"), size: 1, date: .distantPast, dateAdded: .distantPast, duration: nil, source: .linked)
        let b = MediaItem(url: URL(fileURLWithPath: "/private/var/mobile/x/v.mp4"), size: 1, date: .distantPast, dateAdded: .distantPast, duration: nil, source: .linked)
        XCTAssertEqual(LibraryQuery.merge([[a], [b]]).count, 1)
    }

    func testFilterBySourceAndSearch() {
        let items = [item("Holiday.mov", .photos), item("Movie.mkv", .linked), item("Ep 1.mp4", .downloaded), item("Clip.mp4", .app)]
        XCTAssertEqual(LibraryQuery.filter(items).count, 4)
        XCTAssertEqual(LibraryQuery.filter(items, source: .photos).map(\.fileName), ["Holiday.mov"])
        XCTAssertEqual(Set(LibraryQuery.filter(items, source: .files).map(\.fileName)), ["Movie.mkv", "Clip.mp4"])
        XCTAssertEqual(LibraryQuery.filter(items, source: .downloaded).map(\.fileName), ["Ep 1.mp4"])
        XCTAssertEqual(LibraryQuery.filter(items, search: "mov").map(\.fileName), ["Holiday.mov", "Movie.mkv"])
        XCTAssertEqual(LibraryQuery.filter(items, source: .photos, search: "movie").count, 0)
    }

    func testSortAllModesBothDirections() {
        let a = item("Episode 2.mp4", .linked, size: 300, created: 10, added: 300, dur: 60)
        let b = item("episode 10.mp4", .photos, size: 100, created: 30, added: 100, dur: 600)
        let c = item("Alpha.mkv", .downloaded, size: 200, created: 20, added: 200, dur: 5)
        let all = [a, b, c]
        func names(_ m: SortMode, _ asc: Bool?) -> [String] { LibraryQuery.sort(all, by: m, ascending: asc).map(\.name) }
        // name: natural (2 before 10), case-insensitive, default A→Z
        XCTAssertEqual(names(.name, nil), ["Alpha", "Episode 2", "episode 10"])
        XCTAssertEqual(names(.name, false), ["episode 10", "Episode 2", "Alpha"])
        // date added: default newest first
        XCTAssertEqual(names(.date, nil), ["Episode 2", "Alpha", "episode 10"])
        XCTAssertEqual(names(.date, true), ["episode 10", "Alpha", "Episode 2"])
        // date created
        XCTAssertEqual(names(.created, false), ["episode 10", "Alpha", "Episode 2"])
        XCTAssertEqual(names(.created, true), ["Episode 2", "Alpha", "episode 10"])
        // size
        XCTAssertEqual(names(.size, nil), ["Episode 2", "Alpha", "episode 10"])
        XCTAssertEqual(names(.size, true), ["episode 10", "Alpha", "Episode 2"])
        // duration
        XCTAssertEqual(names(.duration, nil), ["episode 10", "Episode 2", "Alpha"])
        XCTAssertEqual(names(.duration, true), ["Alpha", "Episode 2", "episode 10"])
    }

    func testSortTiesFallBackToName() {
        let x = item("b.mp4", .app, size: 5), y = item("a.mp4", .app, size: 5)
        XCTAssertEqual(LibraryQuery.sort([x, y], by: .size).map(\.fileName), ["a.mp4", "b.mp4"])
    }

    func testDurationProviderIsUsed() {
        let x = item("x.mp4", .app), y = item("y.mp4", .app)
        let sorted = LibraryQuery.sort([x, y], by: .duration, ascending: false) { $0.fileName == "y.mp4" ? 99 : 1 }
        XCTAssertEqual(sorted.map(\.fileName), ["y.mp4", "x.mp4"])
    }

    func testSortModeDefaultsAndLegacyRawValue() {
        XCTAssertEqual(SortMode(rawValue: "Date"), .date) // old saved setting still decodes
        XCTAssertTrue(SortMode.name.defaultAscending)
        XCTAssertFalse(SortMode.size.defaultAscending)
        XCTAssertEqual(SortMode.allCases.count, 5)
    }

    func testMatchCopiesToPhotos() {
        let photos = [item("IMG_0001.MOV", .photos), item("IMG_0002.MOV", .photos)]
        let c1 = MediaItem(url: Paths.documents.appendingPathComponent("From Photos/IMG_0001.MOV"), size: 1, date: .distantPast, dateAdded: .distantPast, duration: nil, source: .app)
        let c2 = MediaItem(url: Paths.documents.appendingPathComponent("From Photos/img_0002 (2).mov"), size: 1, date: .distantPast, dateAdded: .distantPast, duration: nil, source: .app)
        let c3 = MediaItem(url: Paths.documents.appendingPathComponent("From Photos/other.mp4"), size: 1, date: .distantPast, dateAdded: .distantPast, duration: nil, source: .app)
        let m = LibraryQuery.matchCopies([c1, c2, c3], to: photos)
        XCTAssertEqual(m[c1.url], photos[0].url)
        XCTAssertEqual(m[c2.url], photos[1].url)
        XCTAssertNil(m[c3.url])
    }
}

final class PhotoURLAndSourceTests: XCTestCase {
    func testPhotoURLRoundTrip() {
        let id = "9F983DBA-EC35-42B8-8773-B597CF782EDD/L0/001"
        let u = PhotoURL.make(id: id, name: "My Clip #1.MOV")
        XCTAssertTrue(u.isPhotoAsset)
        XCTAssertTrue(u.isLocalMedia)
        XCTAssertFalse(u.isFileURL)
        XCTAssertEqual(PhotoURL.id(of: u), id)
        XCTAssertEqual(u.lastPathComponent, "My Clip #1.MOV")
        XCTAssertEqual(u.pathExtension, "MOV")
        XCTAssertEqual(MediaSource.classify(u), .photos)
        // survives a string round trip (how playlists / history store it)
        let again = URL(string: u.absoluteString)!
        XCTAssertEqual(PhotoURL.id(of: again), id)
        XCTAssertNil(PhotoURL.id(of: URL(fileURLWithPath: "/a.mp4")))
    }

    func testClassifyFileLocations() {
        XCTAssertEqual(MediaSource.classify(Paths.downloads.appendingPathComponent("a.mp4")), .downloaded)
        XCTAssertEqual(MediaSource.classify(Paths.terabox.appendingPathComponent("Show/a.mkv")), .downloaded)
        XCTAssertEqual(MediaSource.classify(Paths.imported.appendingPathComponent("a.mp4")), .app)
        XCTAssertEqual(MediaSource.classify(URL(fileURLWithPath: "/private/var/mobile/Library/Mobile Documents/x.mp4")), .linked)
        XCTAssertEqual(LibraryStore.storageKind(Paths.imported.appendingPathComponent("x.mp4")), .imported)
        XCTAssertEqual(LibraryStore.storageKind(Paths.documents.appendingPathComponent("From Photos/x.mp4")), .fromPhotos)
        XCTAssertEqual(LibraryStore.storageKind(Paths.terabox.appendingPathComponent("x.mp4")), .downloads)
        XCTAssertEqual(LibraryStore.storageKind(Paths.documents.appendingPathComponent("Samples/x.mp4")), .other)
    }

    func testProgressHistoryAndPlaylistsWithPhotoAsset() {
        let u = PhotoURL.make(id: "UT-\(UUID().uuidString)/L0/001", name: "IMG_9.MOV")
        PlaybackStore.shared.save(position: 30, duration: 100, for: u)
        XCTAssertEqual(PlaybackStore.shared.position(u), 30, accuracy: 0.01)
        XCTAssertTrue(PlaybackStore.shared.recentURLs().contains(u))
        let lib = LibraryStore.shared
        let p = lib.createPlaylist("UT Photos", with: [u])
        XCTAssertEqual(lib.urls(of: lib.playlists.first { $0.id == p.id }!), [u])
        lib.deletePlaylist(p.id)
        PlaybackStore.shared.removeRecent(u)
    }

    func testRemapPrefixKeepsProgress() {
        let old = "/tmp/UT-old-\(UUID().uuidString)", new = "/tmp/UT-new-\(UUID().uuidString)"
        let a = URL(fileURLWithPath: old + "/ep1.mkv")
        PlaybackStore.shared.save(position: 12, duration: 100, for: a)
        PlaybackStore.shared.remapPrefix(from: old, to: new)
        XCTAssertEqual(PlaybackStore.shared.position(URL(fileURLWithPath: new + "/ep1.mkv")), 12, accuracy: 0.01)
    }
}

final class LinkedAndStorageTests: XCTestCase {
    /// Runs a library scan and waits for that scan to publish (a fixed sleep races the scan on slow CI).
    private func waitRefresh() {
        let exp = expectation(description: "refresh")
        LibraryStore.shared.refresh { exp.fulfill() }
        wait(for: [exp], timeout: 30)
    }

    func testLinkFileInPlaceNoCopy() throws {
        let lib = LibraryStore.shared
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("UTLinked-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        let f = outside.appendingPathComponent("linked movie.mp4")
        try Data(repeating: 1, count: 2048).write(to: f)
        let before = lib.storage.total
        let played = lib.linkFiles([f])
        XCTAssertEqual(played.count, 1)
        XCTAssertEqual(lib.linkFiles([f]).count, 1) // linking twice doesn't duplicate
        XCTAssertEqual(lib.linkedFileEntries.filter { $0.name == "linked movie.mp4" }.count, 1)
        waitRefresh()
        let found = lib.allItems.filter { $0.fileName == "linked movie.mp4" }
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.source, .linked)
        XCTAssertEqual(lib.storage.total, before, "linking must not use app storage")
        // removing it from the library keeps the original
        lib.delete([found[0].url])
        XCTAssertTrue(FileManager.default.fileExists(atPath: f.path))
        XCTAssertTrue(lib.linkedFileEntries.filter { $0.name == "linked movie.mp4" }.isEmpty)
    }

    func testLinkedFolderScannedRecursively() throws {
        let lib = LibraryStore.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("UTFolder-\(UUID().uuidString)", isDirectory: true)
        let deep = root.appendingPathComponent("Season 1/Extras", isDirectory: true)
        try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data([1]).write(to: root.appendingPathComponent("top.mkv"))
        try Data([1]).write(to: deep.appendingPathComponent("deep.mp4"))
        lib.addLinkedFolder(root)
        waitRefresh()
        let names = Set(lib.allItems.filter { $0.source == .linked }.map(\.fileName))
        XCTAssertTrue(names.isSuperset(of: ["top.mkv", "deep.mp4"]))
        if let lf = lib.linkedFolderEntries.first(where: { $0.name == root.lastPathComponent }) { lib.removeLinked(lf) }
    }

    func testStorageCountsImportedCopiesSeparately() throws {
        let lib = LibraryStore.shared
        let f = Paths.imported.appendingPathComponent("UT-copy-\(UUID().uuidString).mp4")
        try Data(repeating: 0, count: 5000).write(to: f)
        defer { try? FileManager.default.removeItem(at: f) }
        waitRefresh()
        let withCopy = lib.storage
        XCTAssertGreaterThanOrEqual(withCopy.imported, 5000)
        XCTAssertGreaterThanOrEqual(withCopy.importedCount, 1)
        XCTAssertEqual(lib.allItems.first { $0.url.lastPathComponent == f.lastPathComponent }?.source, .app)
        try FileManager.default.removeItem(at: f)
        waitRefresh()
        XCTAssertEqual(lib.storage.imported, withCopy.imported - 5000)
    }
}

// MARK: - This batch: display names, type filter, dedupe, Add videos sources, playlists, Terabox auth

final class BatchFixTests: XCTestCase {
    private func m(_ path: String, _ source: MediaSource = .linked, size: Int64 = 0, dur: Double? = nil, date: Date = Date(timeIntervalSince1970: 1_700_000_000)) -> MediaItem {
        MediaItem(url: URL(fileURLWithPath: path), size: size, date: date, dateAdded: date, duration: dur, source: source)
    }

    func testUUIDNamesGetDateTitle() {
        XCTAssertTrue(DisplayName.looksLikeID("0B0F4E90-02C1-4C5B-9A1E-3D2F1A2B3C4D"))
        XCTAssertTrue(DisplayName.looksLikeID("0b0f4e90-02c1-4c5b-9a1e-3d2f1a2b3c4d_1"))
        XCTAssertTrue(DisplayName.looksLikeID("a3f9c0d1e2b34c5d6e7f8a9b"))
        XCTAssertFalse(DisplayName.looksLikeID("IMG_1234"))
        XCTAssertFalse(DisplayName.looksLikeID("cid-memes ep 1"))
        let d = Date(timeIntervalSince1970: 1_700_000_000)
        let t = DisplayName.title(name: "0B0F4E90-02C1-4C5B-9A1E-3D2F1A2B3C4D", date: d)
        XCTAssertTrue(t.hasPrefix("Video · "))
        XCTAssertEqual(t, "Video · " + DisplayName.formatter.string(from: d))
        XCTAssertEqual(DisplayName.title(name: "Holiday", date: d), "Holiday")
        XCTAssertEqual(m("/tmp/0B0F4E90-02C1-4C5B-9A1E-3D2F1A2B3C4D.MOV").displayName, t)
    }

    func testTypeFilter() {
        let items = [m("/t/a.mp4"), m("/t/b.mkv"), m("/t/c.MKV"), m("/t/d.mp3"), m("/t/e.m4a")]
        XCTAssertEqual(TypeFilter().apply(items).count, 5)
        XCTAssertEqual(TypeFilter(kind: .video).apply(items).count, 3)
        XCTAssertEqual(TypeFilter(kind: .audio).apply(items).count, 2)
        XCTAssertEqual(TypeFilter(kind: .all, formats: ["mkv"]).apply(items).count, 2)
        XCTAssertEqual(TypeFilter(kind: .all, formats: ["mkv", "mp3"]).apply(items).count, 3)
        let f = TypeFilter(kind: .video).availableFormats(in: items)
        XCTAssertEqual(f.first?.ext, "mkv"); XCTAssertEqual(f.first?.count, 2)
        XCTAssertFalse(f.contains { $0.ext == "mp3" })
        XCTAssertNil(TypeFilter().label)
        XCTAssertEqual(TypeFilter(kind: .all, formats: ["mkv"]).label, "MKV")
        XCTAssertEqual(TypeFilter(kind: .audio).label, "Audio")
        // persists per screen
        let key = "test.\(UUID().uuidString)"
        TypeFilter(kind: .video, formats: ["mp4"]).save(key)
        XCTAssertEqual(TypeFilter.load(key), TypeFilter(kind: .video, formats: ["mp4"]))
        XCTAssertEqual(TypeFilter.load("missing.\(UUID().uuidString)"), TypeFilter())
    }

    func testDedupeAcrossSources() {
        let file = m("/t/cid-memes.mp4", .linked, size: 100, dur: 30)
        let photo = MediaItem(url: PhotoURL.make(id: "X/L0/001", name: "cid-memes.MP4"), size: 100, date: .distantPast, dateAdded: .distantPast, duration: 30.4, source: .photos)
        let other = m("/t/cid-memes.mkv", .linked, size: 999, dur: 30)
        let out = LibraryQuery.dedupe([file, photo, other])
        XCTAssertEqual(out.count, 2)
        XCTAssertEqual(out.first?.source, .linked)
    }

    func testAddSourceTabs() {
        let id = UUID()
        let items = [m("/root/Downloads/a.mkv"), m("/root/Downloads/sub/b.mp4"), m("/root/Other/c.mp4"), m("/x/linked.mp4"),
                     m(Paths.downloads.appendingPathComponent("d.mp4").path, .downloaded),
                     MediaItem(url: PhotoURL.make(id: "P/L0/001", name: "IMG_1.MOV"), size: 0, date: .distantPast, dateAdded: .distantPast, duration: nil, source: .photos)]
        let roots = [id: "/root/Downloads"]
        XCTAssertEqual(AddSource.filter(items, .all, roots: roots, linkedFilePaths: []).count, 6)
        XCTAssertEqual(AddSource.filter(items, .photos, roots: roots, linkedFilePaths: []).count, 1)
        XCTAssertEqual(Set(AddSource.filter(items, .folder(id), roots: roots, linkedFilePaths: []).map(\.fileName)), ["a.mkv", "b.mp4"])
        XCTAssertEqual(AddSource.filter(items, .linkedFiles, roots: roots, linkedFilePaths: ["/x/linked.mp4"]).map(\.fileName), ["linked.mp4"])
        XCTAssertEqual(AddSource.filter(items, .inApp, roots: roots, linkedFilePaths: []).map(\.fileName), ["d.mp4"])
        XCTAssertTrue(AddSource.filter(items, .folder(UUID()), roots: roots, linkedFilePaths: []).isEmpty)
    }

    func testAddToPlaylistReportsCountAndSkipsDuplicates() {
        let lib = LibraryStore.shared
        let p = lib.createPlaylist("Batch \(UUID().uuidString.prefix(4))")
        let a = URL(fileURLWithPath: "/tmp/a.mp4"), b = PhotoURL.make(id: "Q/L0/001", name: "IMG_2.MOV")
        XCTAssertEqual(lib.add([a, b], toPlaylist: p.id), 2)
        XCTAssertEqual(lib.add([a], toPlaylist: p.id), 0)
        let saved = lib.playlists.first { $0.id == p.id }!
        XCTAssertTrue(lib.contains([a, b], inPlaylist: saved))
        // Photos items persist by their PHAsset id and come back as the same URL
        XCTAssertEqual(PhotoURL.id(of: lib.urls(of: saved)[1]), "Q/L0/001")
        lib.deletePlaylist(p.id)
    }

    func testMediaFilesWalkIsRecursive() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("walk-\(UUID().uuidString)")
        let sub = root.appendingPathComponent("a/b")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        for p in ["x.mkv", "a/y.mp4", "a/b/z.mp3", "a/b/readme.txt", ".hidden.mp4"] { try Data([0]).write(to: root.appendingPathComponent(p)) }
        let names = Set(LibraryStore.mediaFiles(under: root).map(\.lastPathComponent))
        XCTAssertEqual(names, ["x.mkv", "y.mp4", "z.mp3"])
        try? FileManager.default.removeItem(at: root)
    }

    func testTeraboxAuthHostsAreNeverIntercepted() {
        XCTAssertTrue(TeraboxModel.isAuthHost(URL(string: "https://accounts.google.com/o/oauth2/v2/auth?x=1")!))
        XCTAssertTrue(TeraboxModel.isAuthHost(URL(string: "https://appleid.apple.com/auth/authorize")!))
        XCTAssertFalse(TeraboxModel.isAuthHost(URL(string: "https://www.terabox.com/login")!))
        XCTAssertTrue(TeraboxModel.isAllowedScheme("javascript"))
        XCTAssertTrue(TeraboxModel.isAllowedScheme("about"))
        XCTAssertFalse(TeraboxModel.isAllowedScheme("itms-apps"))
        XCTAssertTrue(TeraboxModel.isTeraboxOrAuthDomain(".terabox.com"))
        XCTAssertFalse(TeraboxModel.isTeraboxOrAuthDomain("example.com"))
    }

    func testOrientationLockDefaultsToPortraitAndLandscape() {
        XCTAssertEqual(Orientation.lock, .allButUpsideDown)
    }

    // MARK: Background → foreground re-binds the picture (AVPlayer layer / VLC video track)
    private func waitUntil(_ timeout: TimeInterval, _ cond: () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while !cond() && Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
    }
    private func hostWindow(_ v: UIView) -> UIWindow {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let w = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: UIScreen.main.bounds)
        w.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        let root = UIViewController(); w.rootViewController = root
        v.frame = CGRect(x: 0, y: 0, width: 390, height: 220)
        root.view.addSubview(v)
        w.isHidden = false
        return w
    }

    func testBackgroundForegroundRebindsAVPlayerLayer() throws {
        guard let url = Bundle.main.url(forResource: "bgtest", withExtension: "mp4") else { throw XCTSkip("no bgtest.mp4") }
        AppSettings.shared.backgroundAudio = true
        let c = PlayerController(request: PlaybackRequest(urls: [url], index: 0, forceEngine: .av))
        let w = hostWindow(c.container)
        c.start()
        waitUntil(10) { c.av?.currentItem?.status == .readyToPlay }
        XCTAssertTrue(c.container.avLayer.player === c.av)
        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        waitUntil(1) { c.container.avLayer.player == nil }
        XCTAssertNil(c.container.avLayer.player, "layer should be detached for background audio")
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        waitUntil(3) { c.container.avLayer.player === c.av }
        XCTAssertTrue(c.container.avLayer.player === c.av, "AVPlayer not re-attached to its layer on foreground")
        // play() after returning must also leave the picture attached
        c.pause(); c.play()
        XCTAssertTrue(c.container.avLayer.player === c.av)
        c.close(); w.isHidden = true
    }

    func testBackgroundForegroundRestoresVLCVideoTrack() throws {
        guard let url = Bundle.main.url(forResource: "bgtest", withExtension: "mkv") else { throw XCTSkip("no bgtest.mkv") }
        AppSettings.shared.backgroundAudio = true
        let c = PlayerController(request: PlaybackRequest(urls: [url], index: 0, forceEngine: .vlc))
        let w = hostWindow(c.container)
        c.start()
        waitUntil(15) { (c.vlc?.numberOfVideoTracks ?? 0) > 0 && (c.vlc?.currentVideoTrackIndex ?? -1) != -1 }
        guard let v = c.vlc, v.currentVideoTrackIndex != -1 else { c.close(); throw XCTSkip("VLC did not open a video track in this simulator") }
        let before = v.currentVideoTrackIndex   // MKV video is often track id 0 (the old code never restored id 0)
        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        waitUntil(3) { v.currentVideoTrackIndex == -1 }
        XCTAssertEqual(v.currentVideoTrackIndex, -1, "video track should be off in background")
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        waitUntil(5) { v.currentVideoTrackIndex == before }
        XCTAssertEqual(v.currentVideoTrackIndex, before, "VLC video track not restored on foreground")
        if c.vlcUsesSampleBuffer {
            let f0 = c.frameSink?.framesDisplayed ?? 0
            waitUntil(5) { (c.frameSink?.framesDisplayed ?? 0) > f0 }
            XCTAssertGreaterThan(c.frameSink?.framesDisplayed ?? 0, f0, "no VLC frames reach the PiP layer after foreground")
        } else {
            XCTAssertTrue((v.drawable as? UIView) === c.container.vlcView, "VLC drawable not the video view")
        }
        c.close(); w.isHidden = true
    }

    // MARK: Controls auto-hide (YouTube-style)
    func testOverlayHidesAfterDelayEvenWhenIdle() {
        let o = OverlayAutoHide(visible: true, delay: 1.0)
        XCTAssertTrue(o.visible)
        waitUntil(0.3) { false }
        XCTAssertTrue(o.visible, "hid too early")
        waitUntil(3) { !o.visible }
        XCTAssertFalse(o.visible, "controls did not auto-hide")
    }
    func testOverlayPokeRestartsCountdownAndTapToggles() {
        let o = OverlayAutoHide(visible: true, delay: 1.2)
        waitUntil(0.6) { false }
        o.poke()
        waitUntil(0.6) { false }
        XCTAssertTrue(o.visible, "interaction must restart the 3 s countdown")
        waitUntil(3) { !o.visible }
        XCTAssertFalse(o.visible)
        o.toggle()
        XCTAssertTrue(o.visible, "tap shows controls")
        o.toggle()
        XCTAssertFalse(o.visible, "tap hides controls")
        o.poke()
        XCTAssertFalse(o.visible, "poke must not bring hidden controls back")
    }
    func testOverlayStaysWhileHeldAndHidesAfterRelease() {
        let o = OverlayAutoHide(visible: true, delay: 0.2)
        o.setHold("scrub", true)
        o.setHold("sheet", true)
        waitUntil(0.5) { !o.visible }
        XCTAssertTrue(o.visible, "must not hide while scrubbing / a sheet is open")
        o.setHold("scrub", false)
        waitUntil(0.5) { !o.visible }
        XCTAssertTrue(o.visible, "still one hold (sheet) left")
        o.setHold("sheet", false)
        waitUntil(1) { !o.visible }
        XCTAssertFalse(o.visible, "should hide after the last hold is released")
    }
    func testOverlayHoldExpires() {
        let o = OverlayAutoHide(visible: true, delay: 0.5)
        o.setHold("menu", true, expiresAfter: 1.0)
        waitUntil(0.6) { false }
        XCTAssertTrue(o.visible)
        waitUntil(4) { !o.visible }
        XCTAssertFalse(o.visible, "menu hold should expire and the controls hide")
    }
    func testOverlayAutoHideDisabledKeepsControls() {
        let o = OverlayAutoHide(visible: true, delay: 0.1, autoHideEnabled: false)
        waitUntil(0.4) { !o.visible }
        XCTAssertTrue(o.visible)
    }

    // MARK: Picture in Picture wiring
    func testAutoPiPDefaultsOn() {
        UserDefaults.standard.removeObject(forKey: "set.autoPiP.v2")
        XCTAssertTrue(AppSettings.shared.autoPiP)
        UserDefaults.standard.removeObject(forKey: "set.vlcPiP")
        XCTAssertTrue(AppSettings.shared.vlcPiP)
    }
    func testPiPTimeRangeMath() {
        let now = CMTime(seconds: 1000, preferredTimescale: 1000)
        let r = PlayerController.pipTimeRange(position: 100, duration: 6251, now: now)
        XCTAssertEqual(CMTimeGetSeconds(r.start), 900, accuracy: 0.01)
        XCTAssertEqual(CMTimeGetSeconds(r.duration), 6251, accuracy: 0.01)
        let live = PlayerController.pipTimeRange(position: 5, duration: 0, now: now)
        XCTAssertTrue(live.duration.isPositiveInfinity)
    }
    func testAVPlayerPiPUsesOnScreenLayer() throws {
        guard AVPictureInPictureController.isPictureInPictureSupported() else { throw XCTSkip("PiP not supported on this simulator") }
        guard let url = Bundle.main.url(forResource: "bgtest", withExtension: "mp4") else { throw XCTSkip("no bgtest.mp4") }
        AppSettings.shared.autoPiP = true
        XCTAssertEqual(AVAudioSession.sharedInstance().category, .playback)
        let c = PlayerController(request: PlaybackRequest(urls: [url], index: 0, forceEngine: .av))
        let w = hostWindow(c.container)
        c.start()
        waitUntil(10) { c.av?.currentItem?.status == .readyToPlay }
        let p = try XCTUnwrap(c.pip, "AVPlayer PiP controller not created")
        XCTAssertTrue(p.playerLayer === c.container.avLayer, "PiP must use the on-screen AVPlayerLayer")
        XCTAssertTrue(p.canStartPictureInPictureAutomaticallyFromInline, "auto PiP when leaving the app")
        XCTAssertTrue(c.activePiP === p)
        XCTAssertEqual(AVAudioSession.sharedInstance().mode, .moviePlayback)
        c.close(); w.isHidden = true
    }
    func testVLCRendersIntoPiPSampleBufferLayer() throws {
        XCTAssertTrue(VLCVideoCallbacks.available, "libvlc video callbacks not found in MobileVLCKit")
        guard let url = Bundle.main.url(forResource: "bgtest", withExtension: "mkv") else { throw XCTSkip("no bgtest.mkv") }
        AppSettings.shared.vlcPiP = true
        AppSettings.shared.autoPiP = true
        PlaybackStore.shared.save(position: 0, duration: 45, for: url) // no resume-seek in the middle of the test
        let c = PlayerController(request: PlaybackRequest(urls: [url], index: 0, forceEngine: .vlc))
        let w = hostWindow(c.container)
        c.start()
        XCTAssertNotNil(c.vlc.flatMap { VLCVideoCallbacks.libvlcPlayer($0) }, "no libvlc player pointer")
        XCTAssertTrue(c.vlcUsesSampleBuffer, "VLC should render through the PiP layer")
        XCTAssertTrue(c.container.usingSampleBuffer)
        XCTAssertFalse(c.container.sbLayer.isHidden)
        waitUntil(15) { (c.frameSink?.framesDisplayed ?? 0) > 5 }
        XCTAssertGreaterThan(c.frameSink?.framesDisplayed ?? 0, 5, "VLC frames never reached the sample-buffer layer")
        XCTAssertGreaterThan(c.container.videoSize.width, 0)
        XCTAssertNotNil(c.frameSink?.snapshot(), "no frame for screenshots")
        if AVPictureInPictureController.isPictureInPictureSupported() {
            let p = try XCTUnwrap(c.vlcPiP, "VLC PiP controller not created")
            XCTAssertTrue(p.contentSource?.sampleBufferDisplayLayer === c.container.sbLayer)
            XCTAssertTrue(p.contentSource?.sampleBufferPlaybackDelegate === c)
            XCTAssertTrue(p.canStartPictureInPictureAutomaticallyFromInline)
            XCTAssertTrue(c.activePiP === p)
        }
        // PiP window controls drive VLC (simulators often report PiP unsupported, so test the handlers directly)
        waitUntil(5) { c.duration > 0 && c.isPlaying }
        XCTAssertFalse(c.pipIsPaused)
        XCTAssertEqual(CMTimeGetSeconds(c.pipTimeRange().duration), c.duration, accuracy: 0.5)
        c.pipSetPlaying(false)
        XCTAssertTrue(c.pipIsPaused)
        waitUntil(3) { c.vlc?.state == .paused }
        XCTAssertEqual(c.vlc?.state, .paused, "PiP pause must pause VLC")
        let before = c.position
        c.pipSkip(CMTime(seconds: 10, preferredTimescale: 1))
        XCTAssertEqual(c.position, min(before + 10, c.duration - 0.5), accuracy: 1.0)
        c.pipSetPlaying(true)
        XCTAssertFalse(c.pipIsPaused)
        waitUntil(3) { c.vlc?.isPlaying == true }
        XCTAssertEqual(c.vlc?.isPlaying, true, "PiP play must resume VLC")
        waitUntil(3) { (c.vlc.map { Double($0.time.intValue) / 1000 } ?? 0) > before + 5 }
        XCTAssertGreaterThan(c.vlc.map { Double($0.time.intValue) / 1000 } ?? 0, before + 5, "PiP skip must move VLC")
        c.close(); w.isHidden = true
    }
}

// MARK: Permanent delete bookkeeping (Dec 2026)
final class DeleteTests: XCTestCase {
    func testDeletePlanSplitsBySource() {
        let photo = PhotoURL.make(id: "ABC/L0/001", name: "IMG_1.MOV")
        let file = URL(fileURLWithPath: "/tmp/a.mp4")
        let web = URL(string: "https://example.com/v.mp4")!
        let p = DeletePlan([photo, file, web])
        XCTAssertEqual(p.photos, [photo])
        XCTAssertEqual(p.files, [file])
        XCTAssertEqual(p.unsupported, [web])
        XCTAssertTrue(DeletePlan.canDelete(photo)); XCTAssertTrue(DeletePlan.canDelete(file)); XCTAssertFalse(DeletePlan.canDelete(web))
        XCTAssertTrue(DeletePlan.message(for: [photo]).contains("Recently Deleted"))
        XCTAssertTrue(DeletePlan.message(for: [photo]).contains("not just VPlayer"))
        XCTAssertTrue(DeletePlan.message(for: [file, file]).contains("2 videos"))
        XCTAssertFalse(DeletePlan.message(for: [file]).contains("Recently Deleted"))
    }

    func testPlayerQueueRemoval() {
        let u = (0..<5).map { URL(fileURLWithPath: "/tmp/q\($0).mp4") }
        // remove one before the current: index shifts down, current stays
        var r = PlayerQueue.removing([u[1]], from: u, current: 3)
        XCTAssertEqual(r.playlist, [u[0], u[2], u[3], u[4]]); XCTAssertEqual(r.index, 2); XCTAssertFalse(r.currentRemoved)
        XCTAssertEqual(r.playlist[r.index], u[3])
        // remove one after the current
        r = PlayerQueue.removing([u[4]], from: u, current: 3)
        XCTAssertEqual(r.index, 3); XCTAssertFalse(r.currentRemoved)
        // remove the current one
        r = PlayerQueue.removing([u[3]], from: u, current: 3)
        XCTAssertTrue(r.currentRemoved)
        // unrelated URL: unchanged
        r = PlayerQueue.removing([URL(fileURLWithPath: "/tmp/other.mp4")], from: u, current: 2)
        XCTAssertEqual(r.playlist, u); XCTAssertEqual(r.index, 2)
    }

    func testForgetDeletedCleansPlaylistsResumeAndLibrary() {
        let lib = LibraryStore.shared
        let photo = PhotoURL.make(id: "DEL-TEST/L0/001", name: "IMG_9.MOV")
        let file = Paths.documents.appendingPathComponent("UnitDel/keep-ref.mp4")
        let keep = URL(fileURLWithPath: "/tmp/keep-me.mp4")
        PlaybackStore.shared.save(position: 30, duration: 100, for: photo)
        PlaybackStore.shared.save(position: 40, duration: 100, for: file)
        PlaybackStore.shared.save(position: 50, duration: 100, for: keep)
        let pl = lib.createPlaylist("Del test", with: [photo, file, keep])
        lib.allItems.append(MediaItem(url: photo, size: 1, date: Date(), dateAdded: Date(), duration: 10, source: .photos))
        var gotNote = false
        let obs = NotificationCenter.default.addObserver(forName: .vpMediaDeleted, object: nil, queue: nil) { n in
            gotNote = (n.userInfo?["urls"] as? [URL])?.contains(photo) ?? false
        }
        defer { NotificationCenter.default.removeObserver(obs); lib.deletePlaylist(pl.id) }

        lib.forgetDeleted([photo, file])

        let p = lib.playlists.first { $0.id == pl.id }!
        XCTAssertEqual(p.items, [PlaybackStore.key(keep)])
        XCTAssertEqual(PlaybackStore.shared.position(photo), 0)
        XCTAssertNil(PlaybackStore.shared.duration(file))
        XCTAssertFalse(PlaybackStore.shared.hasRecord(photo))
        XCTAssertFalse(PlaybackStore.shared.hasRecord(file))
        XCTAssertEqual(PlaybackStore.shared.position(keep), 50, accuracy: 0.01)
        XCTAssertFalse(PlaybackStore.shared.recentURLs().contains(photo))
        XCTAssertNil(lib.item(for: photo))
        XCTAssertTrue(gotNote)
    }

    func testDeleteFilesPermanentlyRemovesFileAndRecords() throws {
        let lib = LibraryStore.shared
        let dir = Paths.ensure(Paths.documents.appendingPathComponent("UnitDel", isDirectory: true))
        let f = dir.appendingPathComponent("gone-\(UUID().uuidString.prefix(6)).mp4")
        try Data(repeating: 1, count: 2048).write(to: f)
        PlaybackStore.shared.save(position: 12, duration: 60, for: f)
        let pl = lib.createPlaylist("File del", with: [f])
        defer { lib.deletePlaylist(pl.id); try? FileManager.default.removeItem(at: dir) }

        let r = lib.deleteFilesPermanently([f])
        XCTAssertEqual(r.deleted, [f]); XCTAssertTrue(r.failed.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.path))
        XCTAssertFalse(PlaybackStore.shared.hasRecord(f))
        XCTAssertEqual(lib.playlists.first { $0.id == pl.id }?.items, [])
    }

    func testDeleteMissingFileCountsAsGone() {
        let f = Paths.documents.appendingPathComponent("UnitDel/never-existed.mp4")
        // a file that doesn't exist counts as gone (nothing to delete), never as an error
        let r = LibraryStore.shared.deleteFilesPermanently([f])
        XCTAssertEqual(r.deleted, [f])
        XCTAssertTrue(r.failed.isEmpty)
    }
}

// MARK: HDR (iPhone HLG video)
final class HDRTests: XCTestCase {
    func testHLGClipIsDetectedAndSDRCompositionIsBT709() async throws {
        guard let url = Bundle.main.url(forResource: "hlg", withExtension: "mov") else { throw XCTSkip("no hlg.mov") }
        let asset = AVURLAsset(url: url)
        let isHDR = await HDRVideo.isHDR(asset)
        XCTAssertTrue(isHDR, "10-bit HLG clip should report containsHDRVideo")
        let comp = await HDRVideo.sdrComposition(for: asset)
        XCTAssertNotNil(comp)
        XCTAssertEqual(comp?.colorPrimaries, AVVideoColorPrimaries_ITU_R_709_2)
        XCTAssertEqual(comp?.colorTransferFunction, AVVideoTransferFunction_ITU_R_709_2)
        XCTAssertEqual(comp?.colorYCbCrMatrix, AVVideoYCbCrMatrix_ITU_R_709_2)
    }
    func testSDRClipIsNotHDR() async throws {
        guard let url = Bundle.main.url(forResource: "sample", withExtension: "mp4") else { throw XCTSkip("no sample.mp4") }
        let isHDR = await HDRVideo.isHDR(AVURLAsset(url: url))
        XCTAssertFalse(isHDR)
    }
    func testHDRSettingDefaultsOn() {
        UserDefaults.standard.removeObject(forKey: "set.hdrVideo")
        XCTAssertTrue(AppSettings.shared.hdrVideo)
    }
}

/// Regression: two video holders on screen at once (animated switch to fullscreen / mini player) must not fight
/// over the shared container. They used to re-claim it from layoutSubviews, an endless layout loop that froze the
/// main thread (buttons dead, no PiP, black screen after returning to the app).
final class VideoHolderTests: XCTestCase {
    private func window() -> UIWindow {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let w = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: UIScreen.main.bounds)
        w.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        w.rootViewController = UIViewController()
        w.isHidden = false
        return w
    }

    func testArbiterNewestHolderWinsAndOwnerLeavingHandsBack() {
        let content = UIView()
        let a = VideoHolderArbiter(content: content)
        let w = window()
        let h1 = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 220))
        let h2 = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        w.rootViewController!.view.addSubview(h1)
        a.holderAppeared(h1)
        XCTAssertTrue(content.superview === h1)
        XCTAssertEqual(content.frame, h1.bounds)
        w.rootViewController!.view.addSubview(h2)
        a.holderAppeared(h2)
        XCTAssertTrue(content.superview === h2, "newest holder must own the video")
        XCTAssertEqual(content.frame, h2.bounds)
        // the old holder leaving does not move it
        h1.removeFromSuperview(); a.holderDisappeared(h1)
        XCTAssertTrue(content.superview === h2)
        // the owner leaving while another holder is still on screen hands it over
        w.rootViewController!.view.addSubview(h1); a.holderAppeared(h1)
        XCTAssertTrue(content.superview === h1)
        h1.removeFromSuperview(); a.holderDisappeared(h1)
        XCTAssertTrue(content.superview === h2, "video must go back to the holder still on screen")
        w.isHidden = true
    }

    func testTwoHoldersOnScreenDoNotLoopOverTheContainer() throws {
        guard let url = Bundle.main.url(forResource: "sample", withExtension: "mp4") else { throw XCTSkip("no sample.mp4") }
        let c = PlayerController(request: PlaybackRequest(urls: [url], index: 0, forceEngine: .av))
        let w = window()
        let root = w.rootViewController!.view!
        let portrait = VideoHolderView(frame: CGRect(x: 0, y: 0, width: 390, height: 220))
        portrait.controller = c
        root.addSubview(portrait)
        let fullscreen = VideoHolderView(frame: root.bounds)
        fullscreen.controller = c
        root.addSubview(fullscreen)   // both on screen, like SwiftUI's fade between layouts
        let movesBefore = c.holders.moves
        let started = Date()
        for i in 0..<200 {
            // animation frames: both holders change size and lay out again and again
            portrait.frame.size.height = 220 + CGFloat(i % 3)
            fullscreen.frame.size.height = root.bounds.height - CGFloat(i % 3)
            portrait.setNeedsLayout(); fullscreen.setNeedsLayout()
            root.layoutIfNeeded()
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 2, "layout passes took too long (layout loop?)")
        XCTAssertEqual(c.holders.moves, movesBefore, "holders must not steal the container from layoutSubviews")
        XCTAssertTrue(c.container.superview === fullscreen, "the newest holder shows the video")
        XCTAssertEqual(c.container.frame, fullscreen.bounds)
        XCTAssertTrue(fullscreen.ownsContainer && !portrait.ownsContainer)
        // fade finished: the old layout leaves
        portrait.removeFromSuperview()
        XCTAssertTrue(c.container.superview === fullscreen)
        // and back: the portrait layout returns while fullscreen fades out
        root.addSubview(portrait)
        XCTAssertTrue(c.container.superview === portrait)
        fullscreen.removeFromSuperview()
        XCTAssertTrue(c.container.superview === portrait)
        XCTAssertEqual(c.container.frame, portrait.bounds)
        c.close(); w.isHidden = true
    }
}
