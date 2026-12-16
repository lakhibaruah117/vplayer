import UIKit

/// UI-test-only health probe (launched with `-uitest`). Never active in normal use.
///
/// - `livePlayers`: PlayerController instances alive right now (init +1, deinit -1). UI tests assert it falls
///   back to 0 after closing the player, so a controller (with its AVPlayer / VLC instance) never leaks.
/// - Main-thread watchdog: a background thread pings the main thread; any time the main thread does not answer
///   for more than 2 s (ignoring the first seconds after launch and any time the app is in the background) is
///   counted as a hang. The app froze like this after fullscreen/minimise before (endless layout loop).
///
/// The values are shown in a tiny label in its own non-interactive window (`testProbe`), so the test can read it
/// even while a sheet, alert or fullscreen player covers the main window.
enum TestProbe {
    private static let lock = NSLock()
    private static var _livePlayers = 0
    private static var _created = 0
    static var livePlayers: Int { lock.lock(); defer { lock.unlock() }; return _livePlayers }
    static var createdPlayers: Int { lock.lock(); defer { lock.unlock() }; return _created }

    static func playerCreated() { lock.lock(); _livePlayers += 1; _created += 1; lock.unlock() }
    static func playerDestroyed() { lock.lock(); _livePlayers -= 1; lock.unlock() }

    private static var window: UIWindow?
    private static var label: UILabel?
    private static var timer: Timer?

    /// Call on the main thread once a window scene exists.
    static func installIfNeeded() {
        guard TestSupport.isUITest, window == nil else { return }
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { installIfNeeded() }
            return
        }
        MainThreadWatchdog.shared.start()
        // No root view controller on purpose: this window must never take part in orientation or status-bar
        // decisions (the player forces landscape / hides the status bar from the main window).
        let w = PassthroughWindow(windowScene: scene)
        let h = scene.screen.bounds.height
        w.frame = CGRect(x: 0, y: h - 10, width: 160, height: 8)
        w.windowLevel = .normal + 1
        w.isUserInteractionEnabled = false
        w.backgroundColor = .clear
        let l = UILabel(frame: CGRect(x: 0, y: 0, width: 160, height: 8))
        l.font = .systemFont(ofSize: 4)
        l.textColor = UIColor.white.withAlphaComponent(0.25)
        l.isAccessibilityElement = true
        l.accessibilityIdentifier = "testProbe"
        l.accessibilityTraits = .staticText
        w.addSubview(l)
        w.isHidden = false
        window = w
        label = l
        update()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in update() }
    }

    static var summary: String {
        let wd = MainThreadWatchdog.shared
        var out = "players=\(livePlayers);created=\(createdPlayers);hangs=\(wd.hangCount);maxHang=\(String(format: "%.1f", wd.maxHang))"
        if ProcessInfo.processInfo.arguments.contains("-linkSeed") { out += ";linkfile=\(TestSupport.linkSeedFileExists ? 1 : 0)" }
        return out
    }
    private static func update() {
        let s = summary
        label?.text = s
        label?.accessibilityLabel = s
    }
}

private final class PassthroughWindow: UIWindow {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }
}

/// Counts main-thread stalls longer than `threshold` seconds (UI-test builds only).
final class MainThreadWatchdog {
    static let shared = MainThreadWatchdog()
    let threshold: CFTimeInterval = 2.0
    private let lock = NSLock()
    private var started = false
    private var pingSent: CFAbsoluteTime?
    private var countedThisPing = false
    private var paused = false
    private var graceUntil: CFAbsoluteTime = 0
    private var _hangs = 0
    private var _maxHang: CFTimeInterval = 0

    var hangCount: Int { lock.lock(); defer { lock.unlock() }; return _hangs }
    var maxHang: CFTimeInterval { lock.lock(); defer { lock.unlock() }; return _maxHang }

    func start() {
        lock.lock()
        guard !started else { lock.unlock(); return }
        started = true
        graceUntil = CFAbsoluteTimeGetCurrent() + 8   // ignore launch
        lock.unlock()
        let nc = NotificationCenter.default
        nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { [weak self] _ in self?.setPaused(true) }
        nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil) { [weak self] _ in self?.setPaused(false) }
        let t = Thread { [weak self] in self?.loop() }
        t.name = "vp.watchdog"
        t.qualityOfService = .userInteractive
        t.start()
    }

    private func setPaused(_ p: Bool) {
        lock.lock()
        paused = p
        pingSent = nil
        countedThisPing = false
        if !p { graceUntil = CFAbsoluteTimeGetCurrent() + 3 }   // returning from background is not a hang
        lock.unlock()
    }

    private func loop() {
        while true {
            Thread.sleep(forTimeInterval: 0.2)
            let now = CFAbsoluteTimeGetCurrent()
            lock.lock()
            if paused || now < graceUntil {
                pingSent = nil; countedThisPing = false
                lock.unlock(); continue
            }
            if let sent = pingSent {
                let waited = now - sent
                if waited > threshold && !countedThisPing { _hangs += 1; countedThisPing = true }
                if countedThisPing { _maxHang = max(_maxHang, waited) }
                lock.unlock()
                continue
            }
            pingSent = now
            countedThisPing = false
            lock.unlock()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.lock.lock()
                if let s = self.pingSent, s == now {
                    let waited = CFAbsoluteTimeGetCurrent() - s
                    if waited > self.threshold && !self.paused && CFAbsoluteTimeGetCurrent() >= self.graceUntil {
                        if !self.countedThisPing { self._hangs += 1 }
                        self._maxHang = max(self._maxHang, waited)
                    }
                    self.pingSent = nil
                    self.countedThisPing = false
                }
                self.lock.unlock()
            }
        }
    }
}
