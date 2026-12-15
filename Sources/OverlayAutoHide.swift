import Foundation
import Combine

/// YouTube-style player controls visibility.
/// - Controls fade out after `delay` seconds without interaction, whether the video is playing or paused.
/// - A tap on the video toggles them; any interaction (`poke`) restarts the countdown.
/// - While something is "held" (a menu or sheet is open, the user is scrubbing or dragging) they never hide;
///   the countdown restarts when the last hold is released. A hold can expire on its own (for menus whose
///   dismissal can't be observed).
final class OverlayAutoHide: ObservableObject {
    @Published private(set) var visible: Bool
    let delay: TimeInterval
    /// False keeps the controls on screen (UI tests that need every button).
    var autoHideEnabled: Bool
    private(set) var holds: Set<String> = []
    private var work: DispatchWorkItem?
    private var holdExpiry: [String: DispatchWorkItem] = [:]

    init(visible: Bool = true, delay: TimeInterval = 3, autoHideEnabled: Bool = true) {
        self.visible = visible
        self.delay = delay
        self.autoHideEnabled = autoHideEnabled
        if visible { schedule() }
    }

    /// Is a hide countdown running right now?
    var isCountingDown: Bool { work != nil }

    func show() {
        if !visible { visible = true }
        schedule()
    }
    func hide() {
        cancel()
        if visible { visible = false }
    }
    func toggle() { visible ? hide() : show() }
    /// Any interaction with the controls: keep them up for another `delay`.
    func poke() { if visible { schedule() } }

    func setHold(_ key: String, _ on: Bool, expiresAfter: TimeInterval? = nil) {
        holdExpiry[key]?.cancel(); holdExpiry[key] = nil
        if on {
            holds.insert(key)
            cancel()
            if let t = expiresAfter {
                let w = DispatchWorkItem { [weak self] in self?.setHold(key, false) }
                holdExpiry[key] = w
                DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: w)
            }
        } else if holds.remove(key) != nil {
            schedule()
        }
    }

    private func cancel() { work?.cancel(); work = nil }
    private func schedule() {
        cancel()
        guard autoHideEnabled, visible, holds.isEmpty else { return }
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.work = nil
            if self.holds.isEmpty && self.autoHideEnabled { self.visible = false }
        }
        work = w
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: w)
    }
}
