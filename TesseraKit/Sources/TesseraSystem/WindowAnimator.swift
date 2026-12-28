import AppKit
import ApplicationServices
import TesseraKit

/// Glides windows to new frames through the Accessibility API.
///
/// Setting a frame waits for the app that owns the window, and some apps need
/// longer than a display refresh for it. So each app gets its own queue, and
/// always the newest frame: a slow one shows fewer frames, but arrives on time
/// and never holds up the others.
///
/// All state belongs to `queue`; `stop` and `glide` may be called from any thread
/// but not from it.
public final class WindowAnimator: @unchecked Sendable {
    /// Where the windows of a finished glide ended up. An app may have refused
    /// the size it was given.
    public typealias Landing = @Sendable ([WindowHandle: CGRect]) -> Void

    private struct Glide {
        let pid: pid_t
        var motion: WindowMotion
    }

    private struct Step: Sendable {
        let frame: Rect
        let isLast: Bool
    }

    private final class App: @unchecked Sendable {
        let queue: DispatchQueue
        /// Newest frames not handed to the app yet.
        var waiting: [WindowHandle: Step] = [:]
        var isBusy = false
        /// What each window was last set to. Belongs to the app's `queue`.
        var current: [WindowHandle: Rect] = [:]

        init(pid: pid_t) {
            queue = DispatchQueue(label: "tessera.glide.\(pid)", qos: .userInteractive)
        }
    }

    private let queue = DispatchQueue(label: "tessera.glide", qos: .userInteractive)
    private var timer: DispatchSourceTimer?
    private var glides: [WindowHandle: Glide] = [:]
    private var apps: [pid_t: App] = [:]
    private var landed: [WindowHandle: CGRect] = [:]
    /// The newest frame of every window of this run, also after it arrived.
    private var shown: [WindowHandle: Rect] = [:]
    /// The time of the last frame, which is what a redirected window continues from.
    private var lastTick: TimeInterval = 0
    /// Lets work of a stopped run find out that it is outdated.
    private var run = 0
    private var onLanding: Landing?

    public init() {}

    /// Glide each window to its target. Windows already on their way are
    /// redirected without losing speed.
    ///
    /// - Parameter replacing: forget windows still gliding that are not in `targets`.
    /// - Parameter stagger: delay between windows, from left to right.
    /// - Parameter onLanding: called on the main queue once every window has
    ///   arrived. Not called when `stop` or another `glide` comes first.
    /// - Returns: false when every window is at its target already.
    public func glide(_ targets: [(window: MacWindow, frame: CGRect)], replacing: Bool,
                      duration: TimeInterval, stagger: TimeInterval, curve: AnimationCurve,
                      framesPerSecond: Int, onLanding: @escaping Landing) -> Bool {
        let ordered = targets.sorted { ($0.frame.minX, $0.frame.minY) < ($1.frame.minX, $1.frame.minY) }
        return queue.sync {
            let now = Self.now
            if replacing {
                let kept = Set(targets.map(\.window.ref))
                glides = glides.filter { kept.contains($0.key) }
                for app in apps.values { app.waiting = app.waiting.filter { kept.contains($0.key) } }
            }
            var started = 0
            for (window, frame) in ordered {
                let target = Rect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height)
                let ref = window.ref
                if let glide = glides[ref] {
                    guard glide.motion.to != target else { continue }
                    glides[ref]?.motion = glide.motion.redirected(to: target, at: max(lastTick, glide.motion.start),
                                                                  duration: duration)
                } else {
                    let origin = shown[ref] ?? Rect(x: window.position.x, y: window.position.y,
                                                    width: window.size.width, height: window.size.height)
                    guard !origin.isWithinAPoint(of: target) else { continue }
                    glides[ref] = Glide(pid: window.appPID, motion: WindowMotion(
                        from: origin, to: target, start: now + stagger * Double(started),
                        duration: duration, curve: curve))
                    started += 1
                }
                landed[ref] = nil
            }
            guard !glides.isEmpty || apps.values.contains(where: \.isBusy) else {
                reset()
                return false
            }
            self.onLanding = onLanding
            startTimer(framesPerSecond: framesPerSecond)
            return true
        }
    }

    /// Leave every window where it is. Returns once no app is being told to move
    /// a window any more, so the caller can place windows itself.
    public func stop() {
        let busy = queue.sync {
            let busy = apps.values.filter(\.isBusy).map(\.queue)
            reset()
            return busy
        }
        for app in busy { app.sync {} }
    }

    // MARK: - On `queue`

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func reset() {
        timer?.cancel()
        timer = nil
        glides = [:]
        apps = [:]
        landed = [:]
        shown = [:]
        onLanding = nil
        run += 1
    }

    private func startTimer(framesPerSecond: Int) {
        guard timer == nil else { return }
        lastTick = Self.now
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        timer.schedule(deadline: .now(), repeating: 1 / Double(max(30, framesPerSecond)), leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in self?.tick() }
        self.timer = timer
        timer.resume()
    }

    private func tick() {
        lastTick = Self.now
        for (ref, glide) in glides where lastTick >= glide.motion.start {
            let isLast = glide.motion.isFinished(at: lastTick)
            let app = apps[glide.pid] ?? App(pid: glide.pid)
            apps[glide.pid] = app
            let frame = isLast ? glide.motion.to : glide.motion.frame(at: lastTick).roundedEdges
            app.waiting[ref] = Step(frame: frame, isLast: isLast)
            shown[ref] = frame
            if isLast { glides[ref] = nil }
            send(to: app)
        }
    }

    private func send(to app: App) {
        guard !app.isBusy, !app.waiting.isEmpty else { return }
        let steps = app.waiting
        let run = run
        app.waiting = [:]
        app.isBusy = true
        app.queue.async { [self] in
            var arrived: [WindowHandle: CGRect] = [:]
            for (ref, step) in steps {
                Self.set(step.frame, on: ref, from: app.current[ref], isLast: step.isLast)
                app.current[ref] = step.frame
                if step.isLast { arrived[ref] = Self.frame(of: ref) ?? CGRect(
                    x: step.frame.x, y: step.frame.y, width: step.frame.width, height: step.frame.height) }
            }
            queue.async { [self, arrived] in
                guard self.run == run else { return }
                app.isBusy = false
                // A window redirected in the meantime has not arrived after all.
                landed.merge(arrived.filter { glides[$0.key] == nil }) { $1 }
                send(to: app)
                finishIfDone()
            }
        }
    }

    private func finishIfDone() {
        guard glides.isEmpty, !apps.values.contains(where: \.isBusy) else { return }
        let landed = landed, onLanding = onLanding
        reset()
        let finished = run
        DispatchQueue.main.async { [self] in
            // Something else may have started before the main queue got here.
            guard queue.sync(execute: { run == finished && timer == nil }) else { return }
            onLanding?(landed)
        }
    }

    // MARK: - On an app's queue

    private static func set(_ frame: Rect, on ref: WindowHandle, from old: Rect?, isLast: Bool) {
        let move = { setPoint(CGPoint(x: frame.x, y: frame.y), on: ref) }
        let resize = { setSize(CGSize(width: frame.width, height: frame.height), on: ref) }
        guard !isLast, let old else {
            // macOS limits a size to what fits on the screen from where the window
            // is, so set it on both sides of the move.
            resize(); move(); resize()
            return
        }
        let moves = old.x != frame.x || old.y != frame.y
        // Shrink before moving and grow after, to stay inside the old and new frames.
        if frame.width < old.width || frame.height < old.height {
            resize()
            if moves { move() }
        } else {
            if moves { move() }
            if frame.width != old.width || frame.height != old.height { resize() }
        }
    }

    private static func setPoint(_ point: CGPoint, on ref: WindowHandle) {
        var point = point
        guard let value = AXValueCreate(.cgPoint, &point) else { return }
        AXUIElementSetAttributeValue(ref.element, kAXPositionAttribute as CFString, value)
    }

    private static func setSize(_ size: CGSize, on ref: WindowHandle) {
        var size = size
        guard let value = AXValueCreate(.cgSize, &size) else { return }
        AXUIElementSetAttributeValue(ref.element, kAXSizeAttribute as CFString, value)
    }

    private static func frame(of ref: WindowHandle) -> CGRect? {
        var positionRef: CFTypeRef?, sizeRef: CFTypeRef?
        var origin = CGPoint.zero, size = CGSize.zero
        guard AXUIElementCopyAttributeValue(ref.element, kAXPositionAttribute as CFString, &positionRef) == .success,
              AXUIElementCopyAttributeValue(ref.element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let positionRef, let sizeRef,
              AXValueGetValue(positionRef as! AXValue, .cgPoint, &origin),
              AXValueGetValue(sizeRef as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }
}
