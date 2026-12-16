import XCTest

/// Playlists add/remove, Sources › Linked Files (incl. "Remove from VPlayer"), folders create/move/rename,
/// delete by swipe, Settings toggles that must change playback, Network/Terabox screen.
final class LibraryFlowUITests: VPUITestCase {
    override var launchArgs: [String] { ["-uitest", "-reset", "-set.sort", "Name", "-set.sortAsc", "YES"] }

    // MARK: Playlists
    func testPlaylistAddFromPlayerAndRemove() {
        tab("Playlists")
        app.buttons["newPlaylistButton"].tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap(); field.typeText("Mix")
        app.alerts.buttons["Create"].tap()
        let row = app.buttons["playlist_Mix"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), "playlist not created")
        row.tap()
        app.buttons["playlistAddVideos"].tap()
        XCTAssertTrue(app.buttons["pick_sample.mp4"].waitForExistence(timeout: 10))
        app.buttons["pick_sample.mp4"].tap()
        app.buttons["pick_sample2.mp4"].tap()
        app.buttons["addPickedButton"].tap()
        XCTAssertTrue(app.staticTexts["2 VIDEOS"].waitForExistence(timeout: 5) || app.staticTexts["2 videos"].exists, "2 videos not added")
        // add a third from the player's ⋯ menu
        openVideo("sample.mkv", in: "Samples", waitForVideo: false)
        tapMenu(app.buttons["playerMoreMenu"])
        XCTAssertTrue(app.buttons["Add to playlist…"].waitForExistence(timeout: 5))
        app.buttons["Add to playlist…"].tap()
        let pick = app.buttons["pickPlaylist_Mix"]
        XCTAssertTrue(pick.waitForExistence(timeout: 6), "playlist picker did not open from the player")
        pick.tap()
        sleep(1)
        closePlayer()
        tab("Playlists")
        if !app.staticTexts["3 VIDEOS"].waitForExistence(timeout: 3) && !app.staticTexts["3 videos"].exists {
            if app.buttons["playlist_Mix"].waitForExistence(timeout: 3) { app.buttons["playlist_Mix"].tap() }
        }
        XCTAssertTrue(app.staticTexts["3 VIDEOS"].waitForExistence(timeout: 5) || app.staticTexts["3 videos"].exists, "add from player failed")
        shot("PL1_playlist_three")
        // remove one by swiping its row
        let item = app.staticTexts["sample2"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        item.swipeLeft()
        let del = app.buttons["Delete"].firstMatch
        XCTAssertTrue(del.waitForExistence(timeout: 4), "swipe did not reveal Delete")
        del.tap()
        XCTAssertTrue(app.staticTexts["2 VIDEOS"].waitForExistence(timeout: 5) || app.staticTexts["2 videos"].exists, "item not removed from playlist")
        XCTAssertFalse(app.staticTexts["sample2"].exists, "removed item still listed")
        // play the playlist
        app.buttons["playlistPlay"].tap()
        XCTAssertTrue(app.buttons["bottomPlayPause"].waitForExistence(timeout: 10))
        closePlayer()
        // delete the whole playlist (swipe on the Playlists list)
        back()
        let pl = app.buttons["playlist_Mix"]
        XCTAssertTrue(pl.waitForExistence(timeout: 5))
        pl.swipeLeft()
        XCTAssertTrue(app.buttons["Delete"].firstMatch.waitForExistence(timeout: 4))
        app.buttons["Delete"].firstMatch.tap()
        XCTAssertTrue(waitGone(app.buttons["playlist_Mix"], 5), "playlist not deleted")
    }

    // MARK: Sources › Linked Files
    func testLinkedFileOutsideAppPlaysAndRemoveFromVPlayerKeepsFile() {
        relaunch(["-uitest", "-reset", "-linkSeed"])
        tab("Sources")
        let btn = app.buttons["linkedFilesButton"]
        var tries = 0
        while !(btn.exists && btn.isHittable) && tries < 4 { app.swipeUp(); tries += 1 }
        XCTAssertTrue(btn.waitForExistence(timeout: 5), "Linked Files button missing")
        btn.tap()
        XCTAssertTrue(app.navigationBars["Linked Files"].waitForExistence(timeout: 5))
        let row = app.buttons["linked_linked_sample.mp4"]
        XCTAssertTrue(row.waitForExistence(timeout: 8), "linked file not listed")
        shot("LF1_linked_file")
        // plays in place
        row.tap()
        XCTAssertTrue(app.buttons["bottomPlayPause"].waitForExistence(timeout: 10), "linked file did not open")
        let d = waitDiag { self.diagValue($0, "video") == "ok" }
        XCTAssertEqual(diagValue(d, "video"), "ok", "linked file not rendering: \(d)")
        closePlayer()
        // Remove from VPlayer: the link goes, the file stays
        row.swipeLeft()
        let remove = app.buttons["Remove from VPlayer"]
        XCTAssertTrue(remove.waitForExistence(timeout: 4), "swipe did not reveal Remove from VPlayer")
        remove.tap()
        XCTAssertTrue(waitGone(row, 6), "row still listed after Remove from VPlayer")
        XCTAssertTrue(app.staticTexts["No linked files yet"].waitForExistence(timeout: 5), "empty state missing after removing")
        let p = probe()
        XCTAssertEqual(kv(p, "linkfile"), "1", "Remove from VPlayer deleted the file itself: \(p)")
        shot("LF2_removed")
    }

    // MARK: Folders
    func testFoldersCreateMoveRename() {
        openFolder("Samples")
        tapMenu(app.buttons["folderOptions"])
        let nf = app.buttons["newFolderMenuItem"]
        XCTAssertTrue(nf.waitForExistence(timeout: 5), "New folder missing")
        nf.tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap(); field.typeText("Season")
        app.alerts.buttons["Create"].tap()
        XCTAssertTrue(app.buttons["folder_Season"].waitForExistence(timeout: 8), "new folder not shown")
        // move sample2 into it (long-press › Move to folder)
        let cell = app.buttons["media_sample2.mp4"]
        XCTAssertTrue(cell.waitForExistence(timeout: 5))
        cell.press(forDuration: 1.2)
        let mv = app.buttons["Move to folder"]
        XCTAssertTrue(mv.waitForExistence(timeout: 5), "Move to folder missing from the context menu")
        mv.tap()
        let dest = app.buttons["moveDest_Season"]
        XCTAssertTrue(dest.waitForExistence(timeout: 5), "folder picker missing Season")
        dest.tap()
        XCTAssertTrue(waitGone(app.buttons["media_sample2.mp4"], 8), "moved video still in Samples")
        app.buttons["folder_Season"].tap()
        XCTAssertTrue(app.buttons["media_sample2.mp4"].waitForExistence(timeout: 8), "moved video not in Season")
        back()
        // rename the folder (long-press › Rename)
        let folder = app.buttons["folder_Season"]
        XCTAssertTrue(folder.waitForExistence(timeout: 5))
        folder.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Rename"].waitForExistence(timeout: 5))
        app.buttons["Rename"].tap()
        let rf = app.alerts.textFields.firstMatch
        XCTAssertTrue(rf.waitForExistence(timeout: 5))
        rf.tap()
        rf.typeText(" 1")
        app.alerts.buttons["Save"].tap()
        XCTAssertTrue(app.buttons["folder_Season 1"].waitForExistence(timeout: 8), "rename failed")
        app.buttons["folder_Season 1"].tap()
        XCTAssertTrue(app.buttons["media_sample2.mp4"].waitForExistence(timeout: 8), "video lost after rename")
        shot("FO1_renamed_folder")
    }

    // MARK: Delete by swipe (list view in All Videos)
    func testDeleteBySwipeInAllVideosList() {
        relaunch(["-uitest", "-reset", "-set.gridMode", "NO", "-set.sort", "Name", "-set.sortAsc", "YES"])
        openFolder("All Videos")
        let cell = app.buttons["media_sample2.mp4"]
        XCTAssertTrue(cell.waitForExistence(timeout: 10))
        cell.swipeLeft()
        let del = app.buttons["swipeDelete"]
        XCTAssertTrue(del.waitForExistence(timeout: 5), "swipe left did not reveal Delete")
        del.tap()
        let alert = app.alerts["Delete permanently?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "no confirmation")
        alert.buttons.matching(NSPredicate(format: "label == %@", "Delete")).firstMatch.tap()
        XCTAssertTrue(waitGone(app.buttons["media_sample2.mp4"], 10), "video not deleted")
        XCTAssertTrue(app.buttons["media_sample.mp4"].exists)
    }

    // MARK: Settings that must change playback
    private func settingsSwitch(_ id: String) -> XCUIElement {
        tab("Settings")
        let sw = app.switches[id]
        var tries = 0
        while !(sw.exists && sw.isHittable) && tries < 4 { app.swipeUp(); tries += 1 }
        XCTAssertTrue(sw.waitForExistence(timeout: 5), "\(id) missing")
        return sw
    }
    private func setSwitch(_ id: String, on: Bool) {
        let sw = settingsSwitch(id)
        let want = on ? "1" : "0"
        if (sw.value as? String) != want {
            sw.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
            if !waitValue(sw, want) { sw.tap() }
        }
        XCTAssertTrue(waitValue(sw, want), "\(id) did not switch to \(want)")
    }
    private func setHDR(_ on: Bool) {
        tab("Settings")
        let picker = app.buttons["hdrVideoPicker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5), "HDR picker missing")
        tapMenu(picker)
        let choice = app.buttons[on ? "On" : "Off (SDR tone-mapped)"].firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 5), "HDR choices missing")
        choice.tap()
        sleep(1)
    }
    private func playAndRead(_ file: String, folder: String, until: @escaping (String) -> Bool) -> String {
        openFolder(folder)
        let cell = app.buttons["media_\(file)"]
        XCTAssertTrue(cell.waitForExistence(timeout: 10))
        cell.tap()
        XCTAssertTrue(app.buttons["bottomPlayPause"].waitForExistence(timeout: 10))
        let d = waitDiag(timeout: 20, until)
        closePlayer()
        back()
        return d
    }

    func testSettingsTogglesChangePlayback() {
        relaunch(["-uitest", "-reset", "-bgSeed", "-hdrSeed"])
        // Picture in Picture for MKV off → VLC draws in its own view; on → PiP-capable sample-buffer layer
        setSwitch("vlcPiPToggle", on: false)
        var d = playAndRead("bgtest.mkv", folder: "BGTest") { self.diagValue($0, "video") == "ok" }
        XCTAssertEqual(diagValue(d, "render"), "view", "MKV PiP off should use VLC's own view: \(d)")
        setSwitch("vlcPiPToggle", on: true)
        d = playAndRead("bgtest.mkv", folder: "BGTest") { self.diagValue($0, "video") == "ok" }
        XCTAssertEqual(diagValue(d, "render"), "sb", "MKV PiP on should use the PiP layer: \(d)")
        // Auto PiP off → not armed; on → armed (where the simulator supports PiP)
        setSwitch("autoPiPToggle", on: false)
        d = playAndRead("bgtest.mp4", folder: "BGTest") { self.diagValue($0, "video") == "ok" }
        XCTAssertEqual(diagValue(d, "autopip"), "0", "Auto PiP off but still armed: \(d)")
        setSwitch("autoPiPToggle", on: true)
        d = playAndRead("bgtest.mp4", folder: "BGTest") { self.diagValue($0, "video") == "ok" && self.diagValue($0, "autopip") == self.diagValue($0, "pipsup") }
        XCTAssertEqual(diagValue(d, "autopip"), diagValue(d, "pipsup"), "Auto PiP on but not armed: \(d)")
        // HDR video Off → tone-mapped SDR; On → native HDR
        setHDR(false)
        d = playAndRead("hlg.mov", folder: "HDRTest") { !["", "none"].contains(self.diagValue($0, "hdr")) && self.diagValue($0, "video") == "ok" }
        XCTAssertEqual(diagValue(d, "hdr"), "sdr", "HDR Off should tone-map: \(d)")
        setHDR(true)
        d = playAndRead("hlg.mov", folder: "HDRTest") { !["", "none"].contains(self.diagValue($0, "hdr")) && self.diagValue($0, "video") == "ok" }
        XCTAssertEqual(diagValue(d, "hdr"), "hdr", "HDR On should show HDR natively: \(d)")
    }

    // MARK: Network / Terabox
    func testNetworkAndTeraboxScreensOpen() {
        tab("Network")
        XCTAssertTrue(app.textFields["streamURLField"].waitForExistence(timeout: 5), "Network screen missing")
        app.buttons["openTeraboxBrowser"].tap()
        XCTAssertTrue(app.textFields["teraboxLinkField"].waitForExistence(timeout: 10), "Terabox screen did not open")
        sleep(5)
        XCTAssertEqual(app.state, .runningForeground, "app crashed on the Terabox screen")
        assertMainThreadAliveNoPlayer()
        back()
        XCTAssertTrue(app.textFields["streamURLField"].waitForExistence(timeout: 5), "could not return from Terabox")
    }
    private func assertMainThreadAliveNoPlayer() {
        let start = Date()
        XCTAssertFalse(probe().isEmpty)
        XCTAssertLessThan(Date().timeIntervalSince(start), 10, "UI query too slow: app frozen?")
    }
}
