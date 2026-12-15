import XCTest

final class VPlayerUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-uitest", "-reset"]
        app.launch()
        addUIInterruptionMonitor(withDescription: "alerts") { a in
            for b in ["Allow", "OK", "Allow Full Access", "Allow While Using App"] where a.buttons[b].exists { a.buttons[b].tap(); return true }
            return false
        }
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
}
