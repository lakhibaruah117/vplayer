import XCTest

/// Repeats the transitions that froze the app (fullscreen / minimise) and opening/closing the player,
/// then checks the app still responds, the main thread never stalled (tearDown) and no PlayerController leaked.
final class StressUITests: VPUITestCase {
    override var launchArgs: [String] { ["-uitest", "-reset", "-longSeed", "-flowSeed", "-set.sort", "Name", "-set.sortAsc", "YES"] }

    override func setUp() {
        super.setUp()
        executionTimeAllowance = 1500
    }

    func testFullscreenAndMinimiseTwentyTimes() {
        openVideo("long.mov", in: "LongTest")
        let exitFS = app.buttons["exitFullscreenButton"]
        for i in 1...20 {
            let t0 = Date()
            app.buttons["fullscreenButton"].tap()
            if !exitFS.waitForExistence(timeout: 10) { ensureOverlay(fullscreen: true) }
            XCTAssertTrue(exitFS.waitForExistence(timeout: 5), "cycle \(i): fullscreen did not open / app froze")
            exitFS.tap()
            XCTAssertTrue(app.buttons["bottomPlayPause"].waitForExistence(timeout: 10), "cycle \(i): did not leave fullscreen")
            XCUIDevice.shared.orientation = .portrait
            app.buttons["minimizeButton"].tap()
            XCTAssertTrue(app.buttons["miniExpand"].waitForExistence(timeout: 8), "cycle \(i): mini player did not open")
            app.buttons["miniExpand"].tap()
            XCTAssertTrue(app.buttons["bottomPlayPause"].waitForExistence(timeout: 8), "cycle \(i): mini player did not expand")
            XCTAssertLessThan(Date().timeIntervalSince(t0), 60, "cycle \(i) took over a minute: app sluggish")
            if i % 5 == 0 { shot("S1_cycle_\(i)") }
        }
        assertMainThreadAlive("after 20 fullscreen/minimise cycles")
        assertPlayPauseResponds("after 20 fullscreen/minimise cycles")
        let p0 = diagInt(readDiag(), "pos")
        app.buttons["forwardButton"].tap()
        let d = waitDiag(timeout: 10) { self.diagInt($0, "pos") >= p0 + 70 }
        XCTAssertGreaterThanOrEqual(diagInt(d, "pos"), p0 + 70, "+10 dead after cycles: \(d)")
        closePlayer()
        assertNoLivePlayers("after fullscreen/minimise cycles")
    }

    func testOpenAndClosePlayerTwentyTimesNoLeak() {
        openFolder("Flow")
        let files = ["a_clip.mp4", "c_clip.mkv", "d_clip.mov", "b_clip.mp4"]
        for i in 1...20 {
            let f = files[i % files.count]
            let cell = app.buttons["media_\(f)"]
            XCTAssertTrue(cell.waitForExistence(timeout: 10), "cycle \(i): \(f) not listed")
            let t0 = Date()
            cell.tap()
            XCTAssertTrue(app.buttons["bottomPlayPause"].waitForExistence(timeout: 10), "cycle \(i): player did not open (\(f))")
            if i % 4 == 0 { _ = waitDiag(timeout: 10) { self.diagValue($0, "video") == "ok" } }
            app.buttons["playerCloseBottom"].tap()
            XCTAssertTrue(waitGone(app.buttons["bottomPlayPause"], 8), "cycle \(i): player did not close (\(f))")
            XCTAssertLessThan(Date().timeIntervalSince(t0), 45, "cycle \(i) took too long: app sluggish")
        }
        let p = assertNoLivePlayers("after 20 open/close cycles", timeout: 20)
        XCTAssertGreaterThanOrEqual(probeInt(p, "created"), 20, "players were not created as expected: \(p)")
        // still responsive
        let cell = app.buttons["media_a_clip.mp4"]
        cell.tap()
        assertPlayPauseResponds("after 20 open/close cycles")
        closePlayer()
    }
}
