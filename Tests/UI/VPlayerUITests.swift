import XCTest

final class VPlayerUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-uitest", "-reset"]
        // Register before launch so a permission alert shown at startup is handled too.
        addUIInterruptionMonitor(withDescription: "alerts") { a in
            for b in ["Allow", "OK", "Allow Full Access", "Allow While Using App"] where a.buttons[b].exists { a.buttons[b].tap(); return true }
            return false
        }
        app.launch()
    }

    func shot(_ name: String) {
        let s = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: s)
        a.name = name; a.lifetime = .keepAlways
        add(a)
        if let dir = ProcessInfo.processInfo.environment["SCREENSHOT_DIR"], !dir.isEmpty {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? s.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }

    func tab(_ label: String) {
        let b = app.tabBars.buttons[label]
        XCTAssertTrue(b.waitForExistence(timeout: 10), "tab \(label) missing")
        b.tap()
    }

    func openSamples() {
        tab("Library")
        let folder = app.buttons["folder_Samples"]
        XCTAssertTrue(folder.waitForExistence(timeout: 10), "Samples folder not shown")
        folder.tap()
    }

    func tapVideoArea() {
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
    }

    func testAllTabsAndScreenshots() {
        tab("Library"); sleep(2); shot("01_library_folders")
        app.buttons["folderViewToggle"].tap(); sleep(2); shot("02_library_all_videos")
        XCTAssertTrue(app.staticTexts["All videos"].waitForExistence(timeout: 5))
        app.buttons["folderViewToggle"].tap()
        XCTAssertTrue(app.staticTexts["Folders"].waitForExistence(timeout: 5))
        tab("Playlists"); sleep(1); shot("03_playlists")
        tab("Sources"); sleep(1); shot("04_sources")
        XCTAssertTrue(app.buttons["photosSource"].exists || app.otherElements["photosSource"].exists || app.staticTexts["Photos"].exists)
        tab("Network"); sleep(1); shot("05_network")
        tab("Settings"); sleep(1); shot("06_settings")
        XCTAssertTrue(app.staticTexts["Swap swipe sides"].exists || app.switches["swapGesturesToggle"].exists)
    }

    func testPlayMP4ControlsMiniPlayer() {
        openSamples()
        sleep(1); shot("07_samples_folder")
        let cell = app.buttons["media_sample.mp4"]
        XCTAssertTrue(cell.waitForExistence(timeout: 10))
        cell.tap()
        let playPause = app.buttons["bottomPlayPause"]
        XCTAssertTrue(playPause.waitForExistence(timeout: 10), "player did not open")
        sleep(3)
        shot("08_player_portrait")
        XCTAssertTrue(app.buttons["nextButton"].exists)
        XCTAssertTrue(app.buttons["prevButton"].exists)
        XCTAssertTrue(app.buttons["backButton"].exists)
        XCTAssertTrue(app.buttons["forwardButton"].exists)
        // overlay controls
        if !app.buttons["playerPlayPause"].isHittable { tapVideoArea() }
        XCTAssertTrue(app.buttons["playerPlayPause"].waitForExistence(timeout: 3))
        shot("09_player_overlay")
        app.buttons["playerPlayPause"].tap()  // pause
        sleep(1)
        playPause.tap() // play
        app.buttons["forwardButton"].tap()
        app.buttons["nextButton"].tap()       // -> sample2.mp4
        sleep(2)
        shot("10_player_next_video")
        // settings sheet
        if !app.buttons["playerSettingsButton"].isHittable { tapVideoArea() }
        if app.buttons["playerSettingsButton"].waitForExistence(timeout: 3) {
            app.buttons["playerSettingsButton"].tap()
            XCTAssertTrue(app.navigationBars["Playback settings"].waitForExistence(timeout: 5))
            shot("11_player_settings")
            app.buttons["Done"].tap()
        }
        // minimise and restore
        app.buttons["minimizeButton"].tap()
        XCTAssertTrue(app.buttons["miniPlayPause"].waitForExistence(timeout: 5), "mini player missing")
        sleep(1); shot("12_mini_player")
        app.buttons["miniPlayPause"].tap()
        app.buttons["miniExpand"].tap()
        XCTAssertTrue(playPause.waitForExistence(timeout: 5))
        app.buttons["playerCloseBottom"].tap()
        XCTAssertFalse(playPause.waitForExistence(timeout: 2))
    }

    func testPlayMKVWithVLC() {
        openSamples()
        let cell = app.buttons["media_sample.mkv"]
        XCTAssertTrue(cell.waitForExistence(timeout: 10))
        cell.tap()
        XCTAssertTrue(app.buttons["bottomPlayPause"].waitForExistence(timeout: 10))
        sleep(5)
        shot("13_player_mkv_vlc")
        XCTAssertFalse(app.staticTexts["This file could not be played."].exists, "MKV failed to play")
        app.buttons["playerCloseBottom"].tap()
    }

    func testLandscapeFullscreen() {
        openSamples()
        app.buttons["media_sample.mp4"].tap()
        XCTAssertTrue(app.buttons["bottomPlayPause"].waitForExistence(timeout: 10))
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(3)
        if !app.buttons["playerPlayPause"].isHittable { app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
        sleep(1)
        shot("14_player_landscape")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        app.buttons["playerCloseBottom"].tap()
    }

    func testPlaylistCreateAddPlay() {
        tab("Playlists")
        app.buttons["newPlaylistButton"].tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("Road Trip")
        app.alerts.buttons["Create"].tap()
        let row = app.buttons["playlist_Road Trip"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        app.buttons["playlistAddVideos"].tap()
        let pick = app.buttons["pick_sample.mp4"]
        XCTAssertTrue(pick.waitForExistence(timeout: 10))
        pick.tap()
        app.buttons["pick_sample2.mp4"].tap()
        app.buttons["addPickedButton"].tap()
        sleep(1); shot("15_playlist_detail")
        XCTAssertTrue(app.staticTexts["2 VIDEOS"].exists || app.staticTexts["2 videos"].exists)
        app.buttons["playlistPlay"].tap()
        XCTAssertTrue(app.buttons["bottomPlayPause"].waitForExistence(timeout: 10))
        sleep(2)
        app.buttons["playerCloseBottom"].tap()
    }

    func testAddToPlaylistViaMultiSelect() {
        openSamples()
        app.navigationBars.buttons["Select"].tap()
        app.buttons["media_sample.mp4"].tap()
        app.buttons["media_sample.mkv"].tap()
        sleep(1); shot("16_multiselect")
        let add = app.buttons["selectionAddToPlaylist"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
        let field = app.textFields["newPlaylistInlineField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "playlist picker did not open")
        field.tap(); field.typeText("Picked")
        app.buttons["createPlaylistInline"].tap()
        sleep(2)
        tab("Playlists")
        XCTAssertTrue(app.buttons["playlist_Picked"].waitForExistence(timeout: 5), "playlist not created from selection")
    }

    func testNetworkAndTeraboxBrowser() {
        tab("Network")
        XCTAssertTrue(app.textFields["streamURLField"].waitForExistence(timeout: 5))
        app.buttons["openTeraboxBrowser"].tap()
        XCTAssertTrue(app.textFields["teraboxLinkField"].waitForExistence(timeout: 10))
        sleep(6)
        shot("17_terabox_browser")
        app.buttons["teraboxCaught"].tap()
        XCTAssertTrue(app.navigationBars["Caught videos"].waitForExistence(timeout: 5))
        shot("18_terabox_caught")
    }

    // MARK: Layout audit — screenshots of every screen with portrait / landscape / audio / UUID-named media
    func tapIf(_ e: XCUIElement, _ t: TimeInterval = 5) -> Bool {
        guard e.waitForExistence(timeout: t) else { return false }
        if e.isHittable { e.tap(); return true }
        return false
    }
    func back() {
        let b = app.navigationBars.buttons.element(boundBy: 0)
        if b.exists && b.isHittable { b.tap() }
        sleep(1)
    }

    func testLayoutAuditScreens() {
        continueAfterFailure = true
        app.terminate()
        app.launchArguments = ["-uitest", "-reset", "-auditSeed"]
        app.launch()
        sleep(3)
        tab("Library"); sleep(2); shot("A01_library")
        app.swipeUp(); sleep(1); shot("A02_library_scrolled"); app.swipeDown(); app.swipeDown()

        if tapIf(app.buttons["folder_All Videos"]) {
            sleep(3); shot("A03_allvideos_current")
            if tapIf(app.buttons["gridListToggle"]) { sleep(2); shot("A04_allvideos_toggled") }
            app.swipeUp(); sleep(1); shot("A05_allvideos_toggled_scrolled")
            app.swipeDown(); app.swipeDown(); sleep(1)
            if tapIf(app.buttons["gridListToggle"]) { sleep(2); shot("A06_allvideos_back") }
            if tapIf(app.buttons["typeFilterMenu"]) { sleep(1); shot("A07_type_filter_menu"); app.tap() ; sleep(1) }
            back()
        }
        if tapIf(app.buttons["folder_Photos"]) { sleep(2); shot("A08_photos"); back() }
        if tapIf(app.buttons["folder_Audit Mix"]) {
            sleep(3); shot("A09_audit_folder")
            if tapIf(app.buttons["gridListToggle"]) { sleep(2); shot("A10_audit_folder_toggled") }
            app.swipeUp(); sleep(1); shot("A11_audit_folder_scrolled")
            app.swipeDown(); sleep(1)
            // long-press → context menu with Add to playlist
            let cell = app.buttons["media_landscape_wide.mp4"]
            if cell.waitForExistence(timeout: 5) {
                cell.press(forDuration: 1.2); sleep(1); shot("A12_context_menu")
                if tapIf(app.buttons["addToPlaylist"], 3) { sleep(2); shot("A13_add_to_playlist_sheet"); if app.buttons["Cancel"].exists { app.buttons["Cancel"].tap() } }
                else { app.tap() }
                sleep(1)
            }
            // player
            if tapIf(app.buttons["media_portrait.mp4"]) {
                sleep(4); shot("A14_player_portrait_video")
                if tapIf(app.buttons["playerMoreMenu"], 3) { sleep(1); shot("A15_player_more_menu")
                    if tapIf(app.buttons["Add to playlist…"], 2) { sleep(2); shot("A16_player_add_to_playlist"); if app.buttons["Cancel"].exists { app.buttons["Cancel"].tap() } }
                    else { app.tap() }
                }
                sleep(1)
                if app.buttons["nextButton"].exists { app.buttons["nextButton"].tap(); sleep(3); shot("A17_player_next") }
                if tapIf(app.buttons["fullscreenButton"], 3) { sleep(3); shot("A18_player_fullscreen")
                    if tapIf(app.buttons["queueButton"], 2) { sleep(2); shot("A19_up_next_sheet"); app.swipeDown(); sleep(1) }
                    if !tapIf(app.buttons["exitFullscreenButton"], 2) { _ = tapIf(app.buttons["exitFullscreen"], 2) }
                    sleep(2); shot("A20_player_after_fullscreen")
                }
                app.swipeUp(); sleep(1); shot("A21_player_upnext_scrolled")
                if app.buttons["playerCloseBottom"].exists { app.buttons["playerCloseBottom"].tap() }
            }
            back()
        }
        tab("Playlists"); sleep(2); shot("A22_playlists")
        if tapIf(app.buttons["playlist_Audit Mix"]) {
            sleep(2); shot("A23_playlist_detail")
            if tapIf(app.buttons["playlistAddVideos"]) {
                sleep(3); shot("A24_add_videos_sheet")
                if tapIf(app.buttons["addVideosSelectAll"], 2) { sleep(1); shot("A25_add_videos_selected") }
                if app.buttons["Cancel"].exists { app.buttons["Cancel"].tap() }
            }
            back()
        }
        tab("Sources"); sleep(2); shot("A26_sources")
        app.swipeUp(); sleep(1); shot("A27_sources_scrolled")
        tab("Network"); sleep(1); shot("A28_network")
        if tapIf(app.buttons["openTeraboxBrowser"]) { sleep(6); shot("A29_terabox"); back() }
        tab("Settings"); sleep(1); shot("A30_settings")
        app.swipeUp(); sleep(1); shot("A31_settings_scrolled")
    }

    // MARK: Background → foreground keeps the picture (bug: only audio after returning to the app)
    private func diagValue(_ d: String, _ key: String) -> String {
        d.split(separator: ";").first(where: { $0.hasPrefix(key + "=") }).map { String($0.dropFirst(key.count + 1)) } ?? ""
    }
    private func readDiag() -> String {
        let e = app.staticTexts["videoDiag"]
        return e.waitForExistence(timeout: 5) ? e.label : ""
    }
    /// Polls the diagnostics readout until `cond` holds or the deadline passes; returns the last readout.
    private func waitDiag(timeout: TimeInterval = 20, _ cond: (String) -> Bool) -> String {
        let end = Date().addingTimeInterval(timeout)
        var d = readDiag()
        while !cond(d) && Date() < end {
            Thread.sleep(forTimeInterval: 0.5)
            d = readDiag()
        }
        return d
    }

    private func backgroundRoundTrip(file: String, engine: String) {
        app.terminate()
        app.launchArguments = ["-uitest", "-reset", "-bgSeed"]
        app.launch()
        tab("Library")
        let folder = app.buttons["folder_BGTest"]
        XCTAssertTrue(folder.waitForExistence(timeout: 10), "BGTest folder not shown")
        folder.tap()
        let cell = app.buttons["media_\(file)"]
        XCTAssertTrue(cell.waitForExistence(timeout: 10))
        cell.tap()
        XCTAssertTrue(app.buttons["bottomPlayPause"].waitForExistence(timeout: 10), "player did not open")
        let d0 = waitDiag { self.diagValue($0, "video") == "ok" }
        XCTAssertEqual(diagValue(d0, "engine"), engine, d0)
        XCTAssertEqual(diagValue(d0, "video"), "ok", "video not rendering before background: \(d0)")
        shot("bg_\(engine)_1_before")

        XCUIDevice.shared.press(.home)
        sleep(5)
        app.activate()
        XCTAssertTrue(app.buttons["bottomPlayPause"].waitForExistence(timeout: 10), "player gone after returning")
        var d1 = waitDiag { self.diagValue($0, "video") == "ok" }
        // If playback was paused by the system, press play like the user did.
        sleep(2)
        if diagValue(readDiag(), "pos") == diagValue(d1, "pos") {
            app.buttons["bottomPlayPause"].tap()
            sleep(1)
        }
        d1 = readDiag()
        let pos1 = Int(diagValue(d1, "pos")) ?? 0
        let frames1 = Int(diagValue(d1, "frames")) ?? 0
        let d2 = waitDiag(timeout: 15) {
            self.diagValue($0, "video") == "ok"
                && (Int(self.diagValue($0, "pos")) ?? 0) > pos1
                && (Int(self.diagValue($0, "frames")) ?? 0) > frames1
        }
        shot("bg_\(engine)_2_after")
        XCTAssertEqual(diagValue(d2, "video"), "ok", "picture not back after foreground: \(d2)")
        XCTAssertGreaterThan(Int(diagValue(d2, "pos")) ?? 0, Int(diagValue(d1, "pos")) ?? 0, "playback not advancing: \(d1) -> \(d2)")
        XCTAssertGreaterThan(Int(diagValue(d2, "frames")) ?? 0, Int(diagValue(d1, "frames")) ?? 0, "no new video frames after foreground: \(d1) -> \(d2)")
        app.buttons["playerCloseBottom"].tap()
    }

    // MARK: Controls auto-hide (YouTube-style), one control set in fullscreen
    private func waitGone(_ e: XCUIElement, _ t: TimeInterval) -> Bool {
        let exp = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: e)
        return XCTWaiter().wait(for: [exp], timeout: t) == .completed
    }
    private func tapBareVideo(fullscreen: Bool) {
        app.windows.firstMatch.coordinate(withNormalizedOffset: fullscreen ? CGVector(dx: 0.3, dy: 0.35) : CGVector(dx: 0.12, dy: 0.2)).tap()
    }

    func testControlsAutoHideAndSingleControlSetInFullscreen() {
        app.terminate()
        // -autohideSlow: 8 s instead of 3 s so the slow CI simulator can tap a control before it fades
        // (the 3 s timing itself is covered by the OverlayAutoHide unit tests).
        app.launchArguments = ["-uitest", "-reset", "-bgSeed", "-autohide", "-autohideSlow"]
        app.launch()
        tab("Library")
        let folder = app.buttons["folder_BGTest"]
        XCTAssertTrue(folder.waitForExistence(timeout: 10))
        folder.tap()
        let cell = app.buttons["media_bgtest.mp4"]
        XCTAssertTrue(cell.waitForExistence(timeout: 10))
        cell.tap()
        let bottomPlay = app.buttons["bottomPlayPause"]
        XCTAssertTrue(bottomPlay.waitForExistence(timeout: 10), "player did not open")
        let overlayPlay = app.buttons["playerPlayPause"]
        // Portrait: controls fade on their own while playing
        XCTAssertTrue(waitGone(overlayPlay, 15), "portrait controls did not auto-hide while playing")
        tapBareVideo(fullscreen: false)
        XCTAssertTrue(overlayPlay.waitForExistence(timeout: 4), "tap did not bring the controls back")
        bottomPlay.tap() // pause (panel below the video)
        XCTAssertTrue(waitGone(overlayPlay, 15), "controls must also hide while paused")
        bottomPlay.tap() // play again
        // Fullscreen
        tapBareVideo(fullscreen: false)
        let fs = app.buttons["fullscreenButton"]
        XCTAssertTrue(fs.waitForExistence(timeout: 4))
        fs.tap()
        sleep(2)
        if !overlayPlay.exists { tapBareVideo(fullscreen: true) }
        XCTAssertTrue(overlayPlay.waitForExistence(timeout: 4), "no controls in fullscreen")
        XCTAssertFalse(bottomPlay.exists, "duplicate bottom control row in fullscreen")
        XCTAssertEqual(app.buttons.matching(identifier: "playerPlayPause").count, 1, "more than one play button")
        XCTAssertTrue(app.buttons["centerPrev"].exists && app.buttons["centerNext"].exists, "prev/next missing")
        XCTAssertTrue(app.buttons["pipButton"].exists, "PiP button missing from the top bar")
        shot("20_fullscreen_controls")
        XCTAssertTrue(waitGone(overlayPlay, 15), "fullscreen controls did not auto-hide")
        shot("21_fullscreen_controls_hidden")
        tapBareVideo(fullscreen: true)
        XCTAssertTrue(overlayPlay.waitForExistence(timeout: 4), "tap did not show fullscreen controls")
        overlayPlay.tap() // pause in fullscreen
        XCTAssertTrue(waitGone(overlayPlay, 15), "fullscreen controls must hide while paused")
        XCUIDevice.shared.orientation = .portrait
    }

    func testVLCRendersThroughPiPLayer() {
        app.terminate()
        app.launchArguments = ["-uitest", "-reset", "-bgSeed"]
        app.launch()
        tab("Library")
        let folder = app.buttons["folder_BGTest"]
        XCTAssertTrue(folder.waitForExistence(timeout: 10))
        folder.tap()
        app.buttons["media_bgtest.mkv"].tap()
        XCTAssertTrue(app.buttons["bottomPlayPause"].waitForExistence(timeout: 10))
        sleep(5)
        let d = readDiag()
        shot("22_vlc_pip_layer")
        XCTAssertEqual(diagValue(d, "render"), "sb", "VLC is not using the PiP-capable layer: \(d)")
        XCTAssertEqual(diagValue(d, "video"), "ok", d)
        XCTAssertTrue(app.buttons["pipButton"].exists, "PiP button missing in portrait top bar")
        app.buttons["playerCloseBottom"].tap()
    }

    func testBackgroundForegroundVideoAVPlayer() { backgroundRoundTrip(file: "bgtest.mp4", engine: "av") }
    func testBackgroundForegroundVideoVLC() { backgroundRoundTrip(file: "bgtest.mkv", engine: "vlc") }

    // MARK: Sources › Linked Files (separate screen, Dec 2026)
    func testSourcesLinkedFilesScreen() {
        tab("Sources")
        let btn = app.buttons["linkedFilesButton"]
        var tries = 0
        while !(btn.exists && btn.isHittable) && tries < 4 { app.swipeUp(); tries += 1 }
        XCTAssertTrue(btn.waitForExistence(timeout: 5), "Linked Files button missing in Sources")
        XCTAssertFalse(app.staticTexts["LINKED FILES"].exists, "old inline Linked files section still shown")
        shot("L1_sources_linked_files_button")
        btn.tap()
        XCTAssertTrue(app.navigationBars["Linked Files"].waitForExistence(timeout: 5), "Linked Files screen did not open")
        XCTAssertTrue(app.staticTexts["No linked files yet"].waitForExistence(timeout: 5), "empty state missing")
        XCTAssertTrue(app.buttons["linkedFilesAdd"].exists, "Add files button missing")
        shot("L2_linked_files_empty")
    }

    // MARK: Delete from All Videos (permanent, with confirmation)
    private func openAllVideosPage() {
        tab("Library")
        let all = app.buttons["folder_All Videos"]
        XCTAssertTrue(all.waitForExistence(timeout: 10), "All Videos folder missing")
        all.tap()
    }

    func testDeleteFromAllVideosContextMenu() {
        openAllVideosPage()
        let cell = app.buttons["media_sample2.mp4"]
        XCTAssertTrue(cell.waitForExistence(timeout: 10))
        cell.press(forDuration: 1.2)
        let del = app.buttons["Delete"].firstMatch
        XCTAssertTrue(del.waitForExistence(timeout: 5), "Delete missing from context menu")
        shot("D1_context_menu_delete")
        del.tap()
        let alert = app.alerts["Delete permanently?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "no confirmation alert")
        XCTAssertTrue(alert.staticTexts.containing(NSPredicate(format: "label CONTAINS 'not just VPlayer'")).firstMatch.exists)
        shot("D2_delete_confirm")
        alert.buttons.matching(NSPredicate(format: "label == %@", "Delete")).firstMatch.tap()
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: app.buttons["media_sample2.mp4"])
        waitForExpectations(timeout: 10)
        XCTAssertTrue(app.buttons["media_sample.mp4"].exists, "other videos should stay")
    }

    func testDeleteMultiSelectInAllVideos() {
        openAllVideosPage()
        XCTAssertTrue(app.buttons["media_sample.mp4"].waitForExistence(timeout: 10))
        app.buttons["allVideosSelect"].tap()
        app.buttons["media_sample.mp4"].tap()
        app.buttons["media_sample.mkv"].tap()
        let del = app.buttons["selectionDelete"]
        XCTAssertTrue(del.waitForExistence(timeout: 5))
        XCTAssertTrue(del.label.contains("2"), "expected Delete 2, got \(del.label)")
        del.tap()
        let alert = app.alerts["Delete permanently?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons.matching(NSPredicate(format: "label == %@", "Delete")).firstMatch.tap()
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: app.buttons["media_sample.mkv"])
        waitForExpectations(timeout: 10)
        XCTAssertFalse(app.buttons["media_sample.mp4"].exists)
        XCTAssertTrue(app.buttons["media_sample2.mp4"].exists)
    }

    // MARK: HDR (10-bit HEVC HLG clip, like an iPhone camera video)
    private func playHDRClip(extraArgs: [String]) -> String {
        app.terminate()
        app.launchArguments = ["-uitest", "-reset", "-hdrSeed"] + extraArgs
        app.launch()
        tab("Library")
        let folder = app.buttons["folder_HDRTest"]
        XCTAssertTrue(folder.waitForExistence(timeout: 10), "HDRTest folder not shown")
        folder.tap()
        let cell = app.buttons["media_hlg.mov"]
        XCTAssertTrue(cell.waitForExistence(timeout: 10))
        cell.tap()
        XCTAssertTrue(app.buttons["bottomPlayPause"].waitForExistence(timeout: 10), "player did not open")
        // The HLG clip is only 4 s long: read the readout as soon as HDR state is known, not after it ends.
        return waitDiag(timeout: 15) { !["", "none"].contains(self.diagValue($0, "hdr")) && self.diagValue($0, "video") == "ok" }
    }

    func testHDRClipPlaysThroughAVPlayerInHDR() {
        let d = playHDRClip(extraArgs: [])
        shot("H1_hlg_hdr_on")
        XCTAssertEqual(diagValue(d, "engine"), "av", d)
        XCTAssertEqual(diagValue(d, "video"), "ok", d)
        XCTAssertEqual(diagValue(d, "hdr"), "hdr", "HLG clip should be detected as HDR and shown natively: \(d)")
    }

    func testHDRClipToneMappedWhenHDROff() {
        let d = playHDRClip(extraArgs: ["-set.hdrVideo", "NO"])
        shot("H2_hlg_sdr_tonemapped")
        XCTAssertEqual(diagValue(d, "engine"), "av", d)
        XCTAssertEqual(diagValue(d, "video"), "ok", d)
        XCTAssertEqual(diagValue(d, "hdr"), "sdr", "HDR off should tone-map via a BT.709 composition: \(d)")
    }

    // MARK: Regression: buttons dead / no PiP / black screen after fullscreen or minimise (main-thread layout loop)
    private func waitLabel(_ e: XCUIElement, _ label: String, timeout: TimeInterval = 4) -> Bool {
        let exp = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", label), object: e)
        return XCTWaiter().wait(for: [exp], timeout: timeout) == .completed
    }
    /// The app answers within a few seconds and its 0.5 s diagnostics timer keeps running (main thread alive).
    private func assertMainThreadAlive(_ context: String, file: StaticString = #filePath, line: UInt = #line) {
        let start = Date()
        let d0 = readDiag()
        XCTAssertLessThan(Date().timeIntervalSince(start), 15, "UI query took too long (\(context)): app frozen?", file: file, line: line)
        XCTAssertFalse(d0.isEmpty, "no diagnostics readout (\(context))", file: file, line: line)
    }
    private func assertPlayPauseResponds(_ context: String, file: StaticString = #filePath, line: UInt = #line) {
        let b = app.buttons["bottomPlayPause"]
        XCTAssertTrue(b.waitForExistence(timeout: 8), "bottom play/pause missing (\(context))", file: file, line: line)
        let before = b.label
        let expected = before == "Pause" ? "Play" : "Pause"
        b.tap()
        XCTAssertTrue(waitLabel(b, expected), "play/pause did not respond (\(context)): still \(b.label)", file: file, line: line)
        b.tap()
        XCTAssertTrue(waitLabel(b, before), "play/pause did not respond to the second tap (\(context))", file: file, line: line)
    }

    func testLongVideoResumeThenButtonsFullscreenMinimiseBackground() {
        app.terminate()
        app.launchArguments = ["-uitest", "-reset", "-longSeed"]
        app.launch()
        tab("Library")
        let folder = app.buttons["folder_LongTest"]
        XCTAssertTrue(folder.waitForExistence(timeout: 10), "LongTest folder not shown")
        folder.tap()
        let cell = app.buttons["media_long.mov"]
        XCTAssertTrue(cell.waitForExistence(timeout: 10))
        cell.tap()
        XCTAssertTrue(app.buttons["bottomPlayPause"].waitForExistence(timeout: 10), "player did not open")
        let d0 = waitDiag(timeout: 30) { (Int(self.diagValue($0, "pos")) ?? 0) >= 23700 }
        XCTAssertGreaterThanOrEqual(Int(diagValue(d0, "pos")) ?? 0, 23700, "did not resume at 39:33: \(d0)")
        shot("R1_long_resumed")
        assertPlayPauseResponds("after resume")
        // −10 s responds
        let p1 = Int(diagValue(readDiag(), "pos")) ?? 0
        app.buttons["backButton"].tap()
        let p2 = Int(diagValue(waitDiag(timeout: 10) { (Int(self.diagValue($0, "pos")) ?? Int.max) < p1 }, "pos")) ?? 0
        XCTAssertLessThan(p2, p1, "-10 s did not respond (\(p1) -> \(p2))")

        // Fullscreen button, then everything must still respond
        app.buttons["fullscreenButton"].tap()
        let exitFS = app.buttons["exitFullscreenButton"]
        XCTAssertTrue(exitFS.waitForExistence(timeout: 10), "fullscreen did not open / app froze")
        assertMainThreadAlive("in fullscreen")
        shot("R2_long_fullscreen")
        exitFS.tap()
        XCTAssertTrue(app.buttons["bottomPlayPause"].waitForExistence(timeout: 10), "portrait layout did not come back")
        XCUIDevice.shared.orientation = .portrait
        sleep(1)
        assertPlayPauseResponds("after leaving fullscreen")

        // Minimise chevron + expand
        app.buttons["minimizeButton"].tap()
        XCTAssertTrue(app.buttons["miniPlayPause"].waitForExistence(timeout: 8), "mini player did not open / app froze")
        assertMainThreadAlive("mini player")
        app.buttons["miniExpand"].tap()
        XCTAssertTrue(app.buttons["bottomPlayPause"].waitForExistence(timeout: 8))

        // Home screen and back: UI must be there and respond
        XCUIDevice.shared.press(.home)
        sleep(4)
        app.activate()
        XCTAssertTrue(app.buttons["bottomPlayPause"].waitForExistence(timeout: 10), "player UI gone after returning (black screen)")
        XCTAssertTrue(app.buttons["bottomPlayPause"].isHittable, "player UI not hittable after returning")
        assertMainThreadAlive("after returning from Home")
        shot("R3_long_after_home")
        assertPlayPauseResponds("after returning from Home")

        // Close X responds
        app.buttons["playerCloseBottom"].tap()
        XCTAssertFalse(app.buttons["bottomPlayPause"].waitForExistence(timeout: 3), "close X did not respond")
    }

    /// Portrait video: the fullscreen button animates between two layouts (this froze the app in CI before).
    func testPortraitVideoFullscreenButtonAndChevronDoNotFreeze() {
        app.terminate()
        app.launchArguments = ["-uitest", "-reset", "-auditSeed"]
        app.launch()
        tab("Library")
        let folder = app.buttons["folder_Audit Mix"]
        XCTAssertTrue(folder.waitForExistence(timeout: 10), "Audit Mix folder not shown")
        folder.tap()
        let cell = app.buttons["media_portrait.mp4"]
        XCTAssertTrue(cell.waitForExistence(timeout: 10))
        cell.tap()
        XCTAssertTrue(app.buttons["bottomPlayPause"].waitForExistence(timeout: 10), "player did not open")
        // portrait.mp4 is only 4 s: pause at once so playback cannot end (and flip play/pause state)
        // halfway through the fullscreen/minimise checks on a slow CI simulator.
        if app.buttons["bottomPlayPause"].label == "Pause" { app.buttons["bottomPlayPause"].tap() }
        sleep(1)
        app.buttons["fullscreenButton"].tap()
        let exitFS = app.buttons["exitFullscreenButton"]
        XCTAssertTrue(exitFS.waitForExistence(timeout: 10), "portrait fullscreen did not open / app froze")
        assertMainThreadAlive("portrait fullscreen")
        shot("R4_portrait_fullscreen")
        exitFS.tap()
        XCTAssertTrue(app.buttons["bottomPlayPause"].waitForExistence(timeout: 10))
        assertPlayPauseResponds("after portrait fullscreen")
        app.buttons["minimizeButton"].tap()
        XCTAssertTrue(app.buttons["miniPlayPause"].waitForExistence(timeout: 8), "mini player did not open / app froze")
        app.buttons["miniClose"].tap()
        XCTAssertFalse(app.buttons["miniPlayPause"].waitForExistence(timeout: 3), "mini close did not respond")
    }
}
