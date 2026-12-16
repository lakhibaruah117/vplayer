import XCTest

/// Every player button in portrait and fullscreen, seek scrub, resume toast, Up Next, mini player,
/// background → foreground, AVPlayer (MP4/MOV) and VLC (MKV).
/// Flow folder (Name sort, A→Z): 0 a_clip.mp4 · 1 b_clip.mp4 · 2 c_clip.mkv · 3 d_clip.mov
final class PlayerFlowUITests: VPUITestCase {
    override var launchArgs: [String] { ["-uitest", "-reset", "-flowSeed", "-set.sort", "Name", "-set.sortAsc", "YES", "-set.autoNext", "NO"] }

    private func pos(_ d: String) -> Int { diagInt(d, "pos") }   // tenths of a second

    /// Taps a button and waits until the readout satisfies `cond` (proves the tap reached the player).
    private func tapExpect(_ id: String, _ what: String, timeout: TimeInterval = 10, _ cond: @escaping (String) -> Bool,
                           file: StaticString = #filePath, line: UInt = #line) {
        let b = app.buttons[id]
        XCTAssertTrue(b.waitForExistence(timeout: 5), "\(id) missing (\(what))", file: file, line: line)
        b.tap()
        let d = waitDiag(timeout: timeout, cond)
        XCTAssertTrue(cond(d), "\(id) did not work (\(what)): \(d)", file: file, line: line)
    }

    func testPortraitTransportButtons() {
        let d0 = openVideo("b_clip.mp4", in: "Flow")
        XCTAssertEqual(diagValue(d0, "engine"), "av", d0)
        XCTAssertEqual(diagInt(d0, "idx"), 1, d0)
        shot("P1_portrait")
        // Work paused so the 45 s clip cannot end during the checks on a slow simulator (seek works paused too).
        if app.buttons["bottomPlayPause"].label == "Pause" { app.buttons["bottomPlayPause"].tap() }
        // play / pause (panel below the video and the overlay button)
        assertPlayPauseResponds("bottom play/pause")
        ensureOverlay(fullscreen: false)
        assertPlayPauseResponds("overlay play/pause", button: "playerPlayPause")
        // +10 / −10 (panel) and ⟲ / ⟳ (overlay)
        var p = pos(readDiag())
        tapExpect("forwardButton", "+10 panel") { self.pos($0) >= p + 70 }
        p = pos(readDiag())
        tapExpect("backButton", "-10 panel") { self.pos($0) <= p - 70 }
        ensureOverlay(fullscreen: false)
        p = pos(readDiag())
        tapExpect("centerForward", "+10 overlay") { self.pos($0) >= p + 70 }
        ensureOverlay(fullscreen: false)
        p = pos(readDiag())
        tapExpect("centerBack", "-10 overlay") { self.pos($0) <= p - 70 }
        // next → c_clip.mkv (VLC), previous → back to b_clip.mp4
        tapExpect("nextButton", "next", timeout: 15) { self.diagInt($0, "idx") == 2 && self.diagValue($0, "engine") == "vlc" }
        _ = waitDiag(timeout: 20) { self.diagValue($0, "video") == "ok" }
        shot("P2_next_mkv")
        // ⏮ restarts the current video when more than 5 s in (like YouTube/Music); a second press goes back.
        app.buttons["prevButton"].tap()
        var dp = waitDiag(timeout: 6) { self.diagInt($0, "idx") == 1 || self.pos($0) < 40 }
        if diagInt(dp, "idx") != 1 { app.buttons["prevButton"].tap() }
        dp = waitDiag(timeout: 15) { self.diagInt($0, "idx") == 1 && self.diagValue($0, "engine") == "av" }
        XCTAssertEqual(diagInt(dp, "idx"), 1, "previous did not go back: \(dp)")
        closePlayer()
        assertNoLivePlayers("after closing from portrait")
    }

    func testPortraitMenuSheetsSpeedPiPAndMiniPlayer() {
        openVideo("a_clip.mp4", in: "Flow")
        // ⋯ menu
        tapMenu(app.buttons["playerMoreMenu"])
        XCTAssertTrue(app.buttons["Add to playlist…"].waitForExistence(timeout: 5), "⋯ menu did not open")
        shot("P3_more_menu")
        app.buttons["Playback settings"].tap()
        XCTAssertTrue(app.navigationBars["Playback settings"].waitForExistence(timeout: 6), "settings sheet from ⋯ menu did not open")
        dismissSheet()
        // gear → settings sheet
        ensureOverlay(fullscreen: false)
        app.buttons["playerSettingsButton"].tap()
        XCTAssertTrue(app.navigationBars["Playback settings"].waitForExistence(timeout: 6), "gear did not open the settings sheet")
        shot("P4_settings_sheet")
        dismissSheet()
        XCTAssertTrue(waitGone(app.navigationBars["Playback settings"], 5))
        // subtitles / audio sheet
        ensureOverlay(fullscreen: false)
        app.buttons["tracksButton"].tap()
        XCTAssertTrue(app.navigationBars["Audio & Subtitles"].waitForExistence(timeout: 6), "subtitles button did not open its sheet")
        dismissSheet()
        // speed menu
        ensureOverlay(fullscreen: false)
        tapMenu(app.buttons["speedMenu"])
        let r15 = app.buttons["1.5x"]
        XCTAssertTrue(r15.waitForExistence(timeout: 5), "speed menu did not open")
        r15.tap()
        let ds = waitDiag(timeout: 8) { self.diagValue($0, "rate") == "1.5" }
        XCTAssertEqual(diagValue(ds, "rate"), "1.5", "speed not applied: \(ds)")
        // PiP button: starts PiP (if the simulator supports it) or explains why not — never freezes
        ensureOverlay(fullscreen: false)
        app.buttons["pipButton"].tap()
        let dp = waitDiag(timeout: 8) { self.diagValue($0, "pipon") == "1" || self.app.staticTexts["playerToast"].exists }
        XCTAssertTrue(diagValue(dp, "pipon") == "1" || app.staticTexts["playerToast"].exists || diagValue(dp, "pipsup") == "0",
                      "PiP button did nothing: \(dp)")
        if diagValue(waitDiag(timeout: 2) { _ in true }, "pipon") == "1" {
            // return from PiP
            ensureOverlay(fullscreen: false)
            if app.buttons["pipButton"].exists { app.buttons["pipButton"].tap() }
            _ = waitDiag(timeout: 8) { self.diagValue($0, "pipon") == "0" }
        }
        assertMainThreadAlive("after PiP")
        // minimise (panel chevron) → mini player → play/pause → expand
        app.buttons["minimizeButton"].tap()
        XCTAssertTrue(app.buttons["miniPlayPause"].waitForExistence(timeout: 8), "mini player did not open")
        shot("P5_mini")
        assertPlayPauseResponds("mini play/pause", button: "miniPlayPause")
        app.buttons["miniExpand"].tap()
        XCTAssertTrue(app.buttons["bottomPlayPause"].waitForExistence(timeout: 8), "mini expand did not restore the player")
        // minimise (top chevron on the video) → close from the mini player
        ensureOverlay(fullscreen: false)
        app.buttons["playerMinimizeTop"].tap()
        XCTAssertTrue(app.buttons["miniClose"].waitForExistence(timeout: 8), "top chevron did not minimise")
        app.buttons["miniClose"].tap()
        XCTAssertTrue(waitGone(app.buttons["miniPlayPause"], 6), "mini close did not close")
        assertNoLivePlayers("after mini close")
    }

    func testFullscreenButtons() {
        openVideo("a_clip.mp4", in: "Flow")
        app.buttons["fullscreenButton"].tap()
        let exitFS = app.buttons["exitFullscreenButton"]
        if !exitFS.waitForExistence(timeout: 8) { ensureOverlay(fullscreen: true) }
        XCTAssertTrue(exitFS.waitForExistence(timeout: 5), "fullscreen did not open")
        XCTAssertFalse(app.buttons["bottomPlayPause"].exists, "portrait panel still shown in fullscreen")
        shot("F1_fullscreen")
        // every visible control must be on screen and tappable
        for id in ["exitFullscreen", "tracksButton", "speedMenu", "pipButton", "playerSettingsButton", "playerClose",
                   "centerPrev", "centerBack", "playerPlayPause", "centerForward", "centerNext", "exitFullscreenButton", "lockButton", "queueButton"] {
            ensureOverlay(fullscreen: true)
            let e = app.buttons[id]
            XCTAssertTrue(e.exists, "\(id) missing in fullscreen")
            assertOnScreen(e, "\(id) in fullscreen")
            if id != "speedMenu" { XCTAssertTrue(e.isHittable, "\(id) not hittable in fullscreen frame=\(e.frame)") }
        }
        ensureOverlay(fullscreen: true)
        assertPlayPauseResponds("fullscreen play/pause", button: "playerPlayPause")
        ensureOverlay(fullscreen: true)
        var p = pos(readDiag())
        tapExpect("centerForward", "fullscreen +10") { self.pos($0) >= p + 70 }
        ensureOverlay(fullscreen: true)
        p = pos(readDiag())
        tapExpect("centerBack", "fullscreen -10") { self.pos($0) <= p - 70 }
        // sheets from fullscreen
        ensureOverlay(fullscreen: true)
        app.buttons["playerSettingsButton"].tap()
        XCTAssertTrue(app.navigationBars["Playback settings"].waitForExistence(timeout: 6), "fullscreen gear did not open settings")
        dismissSheet()
        ensureOverlay(fullscreen: true)
        app.buttons["tracksButton"].tap()
        XCTAssertTrue(app.navigationBars["Audio & Subtitles"].waitForExistence(timeout: 6), "fullscreen subtitles button did nothing")
        dismissSheet()
        ensureOverlay(fullscreen: true)
        app.buttons["queueButton"].tap()
        XCTAssertTrue(app.navigationBars["Up next"].waitForExistence(timeout: 6), "fullscreen Up Next sheet did not open")
        dismissSheet()
        ensureOverlay(fullscreen: true)
        tapMenu(app.buttons["speedMenu"])
        XCTAssertTrue(app.buttons["2x"].waitForExistence(timeout: 5), "fullscreen speed menu did not open")
        app.buttons["2x"].tap()
        XCTAssertEqual(diagValue(waitDiag(timeout: 8) { self.diagValue($0, "rate") == "2" }, "rate"), "2")
        // lock / unlock
        ensureOverlay(fullscreen: true)
        app.buttons["lockButton"].tap()
        let unlock = app.buttons["unlockButton"]
        XCTAssertTrue(unlock.waitForExistence(timeout: 5), "lock did not lock")
        unlock.tap()
        // next / previous in fullscreen
        ensureOverlay(fullscreen: true)
        tapExpect("centerNext", "fullscreen next", timeout: 15) { self.diagInt($0, "idx") == 1 }
        ensureOverlay(fullscreen: true)
        app.buttons["centerPrev"].tap()
        var dq = waitDiag(timeout: 6) { self.diagInt($0, "idx") == 0 || self.pos($0) < 40 }
        if diagInt(dq, "idx") != 0 { ensureOverlay(fullscreen: true); app.buttons["centerPrev"].tap() }
        dq = waitDiag(timeout: 15) { self.diagInt($0, "idx") == 0 }
        XCTAssertEqual(diagInt(dq, "idx"), 0, "fullscreen previous did not go back: \(dq)")
        // exit with the chevron, then fullscreen again and exit with the corner button
        ensureOverlay(fullscreen: true)
        app.buttons["exitFullscreen"].tap()
        XCTAssertTrue(app.buttons["bottomPlayPause"].waitForExistence(timeout: 10), "chevron did not exit fullscreen")
        XCUIDevice.shared.orientation = .portrait
        app.buttons["fullscreenButton"].tap()
        if !exitFS.waitForExistence(timeout: 8) { ensureOverlay(fullscreen: true) }
        exitFS.tap()
        XCTAssertTrue(app.buttons["bottomPlayPause"].waitForExistence(timeout: 10), "exit button did not exit fullscreen")
        XCUIDevice.shared.orientation = .portrait
        // close from fullscreen (X)
        app.buttons["fullscreenButton"].tap()
        if !app.buttons["playerClose"].waitForExistence(timeout: 8) { ensureOverlay(fullscreen: true) }
        app.buttons["playerClose"].tap()
        XCTAssertTrue(waitGone(app.buttons["playerPlayPause"], 8), "X did not close the player from fullscreen")
        XCUIDevice.shared.orientation = .portrait
        assertNoLivePlayers("after closing from fullscreen")
    }

    func testSeekScrub() {
        let d0 = openVideo("a_clip.mp4", in: "Flow")
        let dur = max(1, diagInt(waitDiag { self.diagInt($0, "dur") > 0 }, "dur"))
        XCTAssertGreaterThan(dur, 30, d0)
        ensureOverlay(fullscreen: false)
        let bar = app.sliders["seekBar"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        bar.adjust(toNormalizedSliderPosition: 0.6)
        let target = dur * 6   // tenths
        let d1 = waitDiag(timeout: 10) { abs(self.pos($0) - target) < 60 }
        XCTAssertLessThan(abs(pos(d1) - target), 60, "scrub to 60% failed (dur \(dur)s): \(d1)")
        ensureOverlay(fullscreen: false)
        bar.adjust(toNormalizedSliderPosition: 0.1)
        let d2 = waitDiag(timeout: 10) { self.pos($0) < dur * 2 + 40 }
        XCTAssertLessThan(pos(d2), dur * 2 + 40, "scrub back to 10% failed: \(d2)")
        closePlayer()
    }

    func testResumeToastAndUpNextTap() {
        openVideo("a_clip.mp4", in: "Flow")
        ensureOverlay(fullscreen: false)
        app.sliders["seekBar"].adjust(toNormalizedSliderPosition: 0.5)
        let d1 = waitDiag(timeout: 10) { self.pos($0) > 150 }
        XCTAssertGreaterThan(pos(d1), 150, "seek before resume test failed: \(d1)")
        sleep(1)
        closePlayer()   // saves the position
        let cell = app.buttons["media_a_clip.mp4"]
        XCTAssertTrue(cell.waitForExistence(timeout: 5))
        cell.tap()
        let toast = app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH 'Resumed at'")).firstMatch
        XCTAssertTrue(toast.waitForExistence(timeout: 10), "no 'Resumed at' toast")
        shot("P6_resume_toast")
        let d2 = waitDiag(timeout: 10) { self.pos($0) > 150 }
        XCTAssertGreaterThan(pos(d2), 150, "did not resume: \(d2)")
        // Up Next: tap the MOV (row 3) → AVPlayer, index 3
        app.swipeUp()
        let row = app.descendants(matching: .any)["upNext_3"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), "Up Next row missing")
        row.tap()
        let d3 = waitDiag(timeout: 15) { self.diagInt($0, "idx") == 3 && self.diagValue($0, "video") == "ok" }
        XCTAssertEqual(diagInt(d3, "idx"), 3, "Up Next tap did not switch video: \(d3)")
        XCTAssertEqual(diagValue(d3, "engine"), "av", "MOV should play with AVPlayer: \(d3)")
        closePlayer()
    }

    func testMKVInVLCMiniPlayerAndBackgroundForeground() {
        let d0 = openVideo("c_clip.mkv", in: "Flow")
        XCTAssertEqual(diagValue(d0, "engine"), "vlc", d0)
        app.buttons["minimizeButton"].tap()
        XCTAssertTrue(app.buttons["miniExpand"].waitForExistence(timeout: 8), "mini player did not open")
        XCUIDevice.shared.press(.home)
        sleep(4)
        app.activate()
        XCTAssertTrue(app.buttons["miniExpand"].waitForExistence(timeout: 10), "mini player gone after returning")
        app.buttons["miniExpand"].tap()
        XCTAssertTrue(app.buttons["bottomPlayPause"].waitForExistence(timeout: 8))
        var d1 = waitDiag { self.diagValue($0, "video") == "ok" }
        if diagValue(d1, "playing") == "0" { app.buttons["bottomPlayPause"].tap(); sleep(1) }
        d1 = readDiag()
        let f1 = diagInt(d1, "frames"), p1 = pos(d1)
        let d2 = waitDiag(timeout: 15) { self.diagValue($0, "video") == "ok" && self.diagInt($0, "frames") > f1 && self.pos($0) > p1 }
        shot("P7_vlc_after_background")
        XCTAssertEqual(diagValue(d2, "video"), "ok", "black video after returning (VLC): \(d2)")
        XCTAssertGreaterThan(diagInt(d2, "frames"), f1, "no new frames after returning (VLC): \(d1) -> \(d2)")
        closePlayer()
        assertNoLivePlayers("after VLC background round trip")
    }

    func testMOVWithAVPlayerAndMKVWithVLC() {
        let dm = openVideo("d_clip.mov", in: "Flow")
        XCTAssertEqual(diagValue(dm, "engine"), "av", "MOV must use AVPlayer: \(dm)")
        let p = pos(dm)
        XCTAssertGreaterThan(pos(waitDiag(timeout: 10) { self.pos($0) > p }), p, "MOV not advancing")
        closePlayer()
        back()
        let dk = openVideo("c_clip.mkv", in: "Flow")
        XCTAssertEqual(diagValue(dk, "engine"), "vlc", "MKV must use VLC: \(dk)")
        let q = pos(dk)
        XCTAssertGreaterThan(pos(waitDiag(timeout: 10) { self.pos($0) > q }), q, "MKV not advancing")
        closePlayer()
    }
}
