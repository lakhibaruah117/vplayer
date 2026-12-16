import XCTest

/// Shared setup + helpers for every VPlayer UI test class.
///
/// tearDown reads the app's test-only probe (`testProbe`): the main-thread watchdog must have seen no stall
/// longer than 2 s (launch and background time excluded). A frozen main thread is how the app "stopped
/// responding" after fullscreen/minimise, so every UI test checks it.
class VPUITestCase: XCTestCase {
    var app: XCUIApplication!

    /// Launch arguments for setUp; subclasses override.
    var launchArgs: [String] { ["-uitest", "-reset"] }

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = launchArgs
        // Register before launch so a permission alert shown at startup is handled too.
        addUIInterruptionMonitor(withDescription: "alerts") { a in
            for b in ["Allow", "OK", "Allow Full Access", "Allow While Using App"] where a.buttons[b].exists { a.buttons[b].tap(); return true }
            return false
        }
        app.launch()
    }

    override func tearDown() {
        if let app, app.state == .runningForeground {
            let p = probe(timeout: 5)
            if p.isEmpty {
                XCTFail("test probe label (testProbe) not found: watchdog result unknown")
            } else {
                let hangs = probeInt(p, "hangs")
                if hangs != 0 {
                    let st = app.staticTexts["testProbeStalls"]
                    let stacks = st.exists ? st.label : "(no stacks)"
                    let att = XCTAttachment(string: stacks)
                    att.name = "main-thread stall stacks"; att.lifetime = .keepAlways
                    add(att)
                    print("STALLSTACKS \(name): \(stacks)")
                }
                XCTAssertEqual(hangs, 0, "main thread was blocked for more than 2 s during this test: \(p)")
            }
        }
        super.tearDown()
    }

    func relaunch(_ args: [String]) {
        app.terminate()
        app.launchArguments = args
        app.launch()
    }

    // MARK: Probe (live PlayerControllers, main-thread hangs)
    func probe(timeout: TimeInterval = 3) -> String {
        let e = app.staticTexts["testProbe"]
        guard e.waitForExistence(timeout: timeout) else { return "" }
        return e.label
    }
    func probeInt(_ p: String, _ key: String) -> Int { Int(kv(p, key)) ?? -1 }
    /// Polls the probe until no PlayerController is alive (the closed player and its engines were freed).
    @discardableResult
    func assertNoLivePlayers(_ context: String, timeout: TimeInterval = 15, file: StaticString = #filePath, line: UInt = #line) -> String {
        let end = Date().addingTimeInterval(timeout)
        var p = probe()
        while probeInt(p, "players") != 0 && Date() < end { Thread.sleep(forTimeInterval: 0.7); p = probe() }
        XCTAssertEqual(probeInt(p, "players"), 0, "PlayerController leaked (\(context)): \(p)", file: file, line: line)
        return p
    }

    // MARK: Generic helpers
    func kv(_ d: String, _ key: String) -> String {
        d.split(separator: ";").first(where: { $0.hasPrefix(key + "=") }).map { String($0.dropFirst(key.count + 1)) } ?? ""
    }
    func shot(_ name: String) {
        let s = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: s)
        a.name = name; a.lifetime = .keepAlways
        add(a)
    }
    func tab(_ label: String) {
        let b = app.tabBars.buttons[label]
        XCTAssertTrue(b.waitForExistence(timeout: 10), "tab \(label) missing")
        b.tap()
    }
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
    func waitGone(_ e: XCUIElement, _ t: TimeInterval) -> Bool {
        let exp = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: e)
        return XCTWaiter().wait(for: [exp], timeout: t) == .completed
    }
    func waitLabel(_ e: XCUIElement, _ label: String, timeout: TimeInterval = 4) -> Bool {
        let exp = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", label), object: e)
        return XCTWaiter().wait(for: [exp], timeout: timeout) == .completed
    }
    func waitValue(_ e: XCUIElement, _ value: String, timeout: TimeInterval = 4) -> Bool {
        let exp = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: e)
        return XCTWaiter().wait(for: [exp], timeout: timeout) == .completed
    }
    func openFolder(_ name: String) {
        tab("Library")
        let folder = app.buttons["folder_\(name)"]
        var tries = 0
        while !folder.waitForExistence(timeout: tries == 0 ? 10 : 2) && tries < 3 { app.swipeUp(); tries += 1 }
        XCTAssertTrue(folder.exists, "\(name) folder not shown")
        folder.tap()
    }
    /// Dismisses a sheet: its Done / Cancel button, else a swipe down.
    func dismissSheet() {
        for b in ["Done", "Cancel"] {
            let e = app.navigationBars.buttons[b].firstMatch
            if e.exists && e.isHittable { e.tap(); sleep(1); return }
        }
        app.swipeDown(velocity: .fast)
        sleep(1)
    }

    // MARK: Player diagnostics ("videoDiag" readout, UI-test builds only)
    func readDiag() -> String {
        let e = app.staticTexts["videoDiag"]
        return e.waitForExistence(timeout: 5) ? e.label : ""
    }
    func diagValue(_ d: String, _ key: String) -> String { kv(d, key) }
    func diagInt(_ d: String, _ key: String) -> Int { Int(kv(d, key)) ?? -1 }
    /// Polls the diagnostics readout until `cond` holds or the deadline passes; returns the last readout.
    func waitDiag(timeout: TimeInterval = 20, _ cond: (String) -> Bool) -> String {
        let end = Date().addingTimeInterval(timeout)
        var d = readDiag()
        while !cond(d) && Date() < end {
            Thread.sleep(forTimeInterval: 0.5)
            d = readDiag()
        }
        return d
    }
    /// The app answers within a few seconds and its 0.5 s diagnostics timer keeps running (main thread alive).
    /// (Reads the always-present probe label: the video readout does not exist while the mini player is shown.)
    func assertMainThreadAlive(_ context: String, file: StaticString = #filePath, line: UInt = #line) {
        let start = Date()
        let p = probe(timeout: 5)
        XCTAssertLessThan(Date().timeIntervalSince(start), 15, "UI query took too long (\(context)): app frozen?", file: file, line: line)
        XCTAssertFalse(p.isEmpty, "no probe readout (\(context))", file: file, line: line)
        XCTAssertEqual(probeInt(p, "hangs"), 0, "main thread stalled > 2 s (\(context)): \(p)", file: file, line: line)
    }
    /// SwiftUI Menu buttons report isHittable = false on the iOS 18 simulator even when fully visible, so XCUITest
    /// refuses .tap() ("Failed to scroll to visible"). Tap their centre point instead (a real touch there).
    func tapMenu(_ e: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(e.waitForExistence(timeout: 5), "menu \(e) missing", file: file, line: line)
        if e.isHittable { e.tap() } else { e.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
    }
    /// The element lies fully inside the app window (not pushed off screen).
    func assertOnScreen(_ e: XCUIElement, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        let w = app.windows.firstMatch.frame, f = e.frame
        XCTAssertTrue(w.insetBy(dx: -1, dy: -1).contains(f), "\(what) off screen: \(f) not inside \(w)", file: file, line: line)
    }
    func assertPlayPauseResponds(_ context: String, button id: String = "bottomPlayPause", file: StaticString = #filePath, line: UInt = #line) {
        let b = app.buttons[id]
        XCTAssertTrue(b.waitForExistence(timeout: 8), "\(id) missing (\(context))", file: file, line: line)
        let before = b.label
        let expected = before == "Pause" ? "Play" : "Pause"
        b.tap()
        XCTAssertTrue(waitLabel(b, expected), "\(id) did not respond (\(context)): still \(b.label)", file: file, line: line)
        b.tap()
        XCTAssertTrue(waitLabel(b, before), "\(id) did not respond to the second tap (\(context))", file: file, line: line)
    }
    /// Opens a video from a library folder and waits until its picture is rendering.
    @discardableResult
    func openVideo(_ file: String, in folder: String, waitForVideo: Bool = true, file sf: StaticString = #filePath, line: UInt = #line) -> String {
        openFolder(folder)
        let cell = app.buttons["media_\(file)"]
        XCTAssertTrue(cell.waitForExistence(timeout: 10), "\(file) not listed", file: sf, line: line)
        cell.tap()
        XCTAssertTrue(app.buttons["bottomPlayPause"].waitForExistence(timeout: 10), "player did not open for \(file)", file: sf, line: line)
        guard waitForVideo else { return readDiag() }
        let d = waitDiag(timeout: 25) { self.diagValue($0, "video") == "ok" }
        XCTAssertEqual(diagValue(d, "video"), "ok", "\(file): video not rendering: \(d)", file: sf, line: line)
        return d
    }
    /// Shows the overlay controls if they are faded out (tap on the bare video).
    func ensureOverlay(fullscreen: Bool) {
        if app.buttons["playerPlayPause"].waitForExistence(timeout: 2) { return }
        app.windows.firstMatch.coordinate(withNormalizedOffset: fullscreen ? CGVector(dx: 0.3, dy: 0.35) : CGVector(dx: 0.12, dy: 0.2)).tap()
        _ = app.buttons["playerPlayPause"].waitForExistence(timeout: 4)
    }
    func closePlayer() {
        if app.buttons["playerCloseBottom"].exists { app.buttons["playerCloseBottom"].tap() }
        else if app.buttons["miniClose"].exists { app.buttons["miniClose"].tap() }
        else if app.buttons["playerClose"].exists { app.buttons["playerClose"].tap() }
        XCTAssertTrue(waitGone(app.buttons["bottomPlayPause"], 8), "player did not close")
    }
}
