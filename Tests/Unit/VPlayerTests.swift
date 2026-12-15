import XCTest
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
        XCTAssertEqual(lib.videoCount(in: dir), 1)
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
        lib.refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { exp.fulfill() }
        wait(for: [exp], timeout: 5)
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
