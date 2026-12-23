import Foundation

/// Measures delayed main-queue work while the app is active. One outstanding
/// sample prevents a stalled thread from accumulating diagnostic callbacks.
final class LoadingMonitor: @unchecked Sendable {
    static let shared = LoadingMonitor()
    private let lock = NSLock()
    private var active = true
    private var outstanding = false
    private var lastReport: UInt64 = 0
    private var action: (name: String, time: UInt64)?
    private var epoch = 0
    private let timer: DispatchSourceTimer
    private init() {
        timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "app.bitchord.BitChord.loading-monitor", qos: .utility))
        scheduleIdle(deadline: .now() + 1)
        timer.setEventHandler { [weak self] in self?.sample() }
        timer.resume()
    }
    func noteAction(_ name: StaticString) {
        lock.lock(); defer { lock.unlock() }
        guard active else { return }
        // Keep the finer probe cadence throughout the action attribution window.
        if action == nil {
            timer.schedule(deadline: .now(), repeating: .milliseconds(100), leeway: .milliseconds(20))
        }
        action = (name.description, DispatchTime.now().uptimeNanoseconds)
    }

    /// Inactive, the timer is suspended rather than left firing into the
    /// `active` check: a periodic wakeup for nothing.
    func setActive(_ value: Bool) {
        lock.lock()
        let changed = active != value
        if changed {
            epoch &+= 1
            action = nil
            if value { scheduleIdle() }
        }
        active = value
        lock.unlock()
        guard changed else { return }
        if value { timer.resume() } else { timer.suspend() }
    }
    private func scheduleIdle(deadline: DispatchTime = .now() + .milliseconds(200)) {
        timer.schedule(deadline: deadline, repeating: .milliseconds(200), leeway: .milliseconds(40))
    }

    private func sample() {
        lock.lock()
        guard active, !outstanding else { lock.unlock(); return }
        if let action, DispatchTime.now().uptimeNanoseconds > action.time + 5_000_000_000 {
            self.action = nil
            scheduleIdle()
        }
        let generation = epoch
        outstanding = true; lock.unlock()
        let start = DispatchTime.now().uptimeNanoseconds
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let now = DispatchTime.now().uptimeNanoseconds
            let ms = (now - start) / 1_000_000
            self.lock.lock()
            self.outstanding = false
            let report = self.active && generation == self.epoch && ms >= 300
                && (self.lastReport == 0 || now - self.lastReport >= 10_000_000_000)
            if report { self.lastReport = now }
            let action = self.action
            self.lock.unlock()
            guard report else { return }
            let recent = action.flatMap { $0.time + 5_000_000_000 >= start ? $0.name : nil }
            PlaybackDebugLog.shared.record("hang: \(ms)ms main queue delay action=\(recent ?? "unknown")")
        }
    }
}
