// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(iOS)
    import AstarCore
    import AstarUI
    import SwiftUI
    import UIKit

    /// Draws every `.phone` state of `ShotCatalog` to a PNG, in the iPhone
    /// simulator, the way `ShotRenderer` does it on the Mac.
    ///
    /// Each picture is a `UIHostingController` that is the root of a `UIWindow`
    /// on the app's connected scene, sized to the state's `phoneSize`, laid out,
    /// and drawn with `drawHierarchy(in:afterScreenUpdates:)` into a bitmap at
    /// three times its point size (an iPhone 17's scale). Nothing here reaches
    /// outside the process: the environment is the same inert one the Mac
    /// check uses, with its own throwaway preferences and in-memory Keychain.
    @MainActor
    enum PhoneShotRenderer {
        /// Pixels per point on an iPhone 17.
        static let scale: CGFloat = 3

        /// How long the main run loop turns before a picture is taken.
        static let settleTime: TimeInterval = 0.4
        static let stableGap: TimeInterval = 0.15
        static let stableLimit: TimeInterval = 4

        /// Everything the run said, also written to `report.txt` beside the
        /// pictures: a console on a pseudo-terminal can lose its last lines
        /// when the process exits, and the script reads the file instead.
        private(set) static var report = ""

        static func say(_ line: String) {
            print(line)
            report += line + "\n"
        }

        /// Render every phone state to `<directory>/<name>.png`, then run
        /// every phone change check. Prints what it did; false on any failure.
        static func renderAll(to directory: URL, scene: UIWindowScene) -> Bool {
            let ok = draw(to: directory, scene: scene)
            say("render-shots: \(ok ? "ok" : "FAILED")")
            try? report.write(
                to: directory.appendingPathComponent("report.txt"), atomically: true,
                encoding: .utf8)
            return ok
        }

        private static func draw(to directory: URL, scene: UIWindowScene) -> Bool {
            do {
                try FileManager.default.createDirectory(
                    at: directory, withIntermediateDirectories: true)
            } catch {
                say("render-shots: cannot create \(directory.path): \(error)")
                return false
            }
            var ok = true

            let probe = ShotEnvironment()
            for (name, passed) in probe.inertnessChecks() {
                say("inert: \(passed ? "ok" : "FAILED"): \(name)")
                if !passed { ok = false }
            }
            let inert =
                ProcessStorage.keychainIsInMemory && probe.suiteIsShots
            say("inert: \(inert ? "ok" : "FAILED"): in-memory Keychain, throwaway preferences")
            if !inert { ok = false }
            probe.tearDown()
            if !ok { return false }

            let states = ShotCatalog.phone
            for state in states {
                let env = ShotEnvironment()
                let (window, settled) = show(state, in: env, scene: scene)
                if !settled {
                    say(
                        "render-shots: \(state.name): never held still "
                            + "(work pending: \(env.pendingWork))")
                    ok = false
                }
                let url = directory.appendingPathComponent("\(state.name).png")
                if let data = png(of: window, size: state.phoneSize) {
                    do {
                        try data.write(to: url)
                    } catch {
                        say("render-shots: \(state.name): cannot write: \(error)")
                        ok = false
                    }
                } else {
                    say("render-shots: \(state.name): could not draw")
                    ok = false
                }
                release(window)
                env.tearDown()
            }
            var scrolled = 0
            for state in states where state.name.hasPrefix("phone-landscape") {
                let name = state.name.replacingOccurrences(
                    of: "phone-landscape", with: "phone-landscape-scrolled")
                let outcome = scrollCheck(state, name: name, to: directory, scene: scene)
                let check = name.replacingOccurrences(of: "-scrolled", with: "-scrolls")
                say("change check \(check): \(outcome.line)")
                if outcome != .changed { ok = false }
                scrolled += 1
            }
            say("render-shots: \(states.count + scrolled) pictures")

            for check in ShotCatalog.phoneChangeChecks {
                let outcome = run(check, scene: scene)
                say("change check \(check.name): \(outcome.line)")
                if outcome != .changed { ok = false }
            }
            return ok
        }

        /// What one change check found; the same five answers as the Mac's.
        enum ChangeOutcome: Equatable {
            case changed
            case unchanged
            case wrong(target: String)
            case unsettled
            case failed

            var line: String {
                switch self {
                case .changed: return "changed"
                case .unchanged: return "UNCHANGED"
                case .wrong(let target): return "WRONG: moved, but does not match \(target)"
                case .unsettled: return "FAILED: never held still"
                case .failed: return "FAILED: could not draw"
                }
            }
        }

        /// Draw `check.before`, mutate the same live view, draw again, and
        /// compare with a fresh drawing of `check.target`.
        static func run(_ check: ShotChangeCheck, scene: UIWindowScene) -> ChangeOutcome {
            let liveEnv = ShotEnvironment()
            defer { liveEnv.tearDown() }
            let (window, settledBefore) = show(check.before, in: liveEnv, scene: scene)
            guard let before = png(of: window, size: check.before.phoneSize) else {
                release(window)
                return .failed
            }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                check.mutate(liveEnv)
            }
            let settledAfter = settle(window, liveEnv)
            let after = png(of: window, size: check.before.phoneSize)
            release(window)

            let targetEnv = ShotEnvironment()
            defer { targetEnv.tearDown() }
            let (targetWindow, settledTarget) = show(check.target, in: targetEnv, scene: scene)
            let target = png(of: targetWindow, size: check.target.phoneSize)
            release(targetWindow)

            guard let after, let target else { return .failed }
            guard settledBefore, settledAfter, settledTarget else { return .unsettled }
            if after == before { return .unchanged }
            if after != target { return .wrong(target: check.target.name) }
            return .changed
        }

        /// Draw `state`, scroll its scroll view to the bottom the way a swipe
        /// would, draw again into `<name>.png`. It must scroll at all (its
        /// content taller than its frame), and the picture must change.
        /// Proves the content below the first screenful is reachable, which a
        /// still of the first screenful cannot.
        static func scrollCheck(
            _ state: ShotState, name: String, to directory: URL, scene: UIWindowScene
        ) -> ChangeOutcome {
            let env = ShotEnvironment()
            defer { env.tearDown() }
            let (window, settledBefore) = show(state, in: env, scene: scene)
            defer { release(window) }
            guard let before = png(of: window, size: state.phoneSize),
                let scroll = tallestScrollView(in: window)
            else { return .failed }
            let room =
                scroll.contentSize.height + scroll.adjustedContentInset.bottom
                - scroll.bounds.height
            say(
                "scroll: \(name): content \(Int(scroll.contentSize.height)) pt "
                    + "in a \(Int(scroll.bounds.height)) pt view")
            guard room > 1 else { return .unchanged }
            scroll.setContentOffset(
                CGPoint(x: 0, y: room - scroll.adjustedContentInset.top), animated: false)
            let settledAfter = settle(window, env)
            guard let after = png(of: window, size: state.phoneSize) else { return .failed }
            do {
                try after.write(to: directory.appendingPathComponent("\(name).png"))
            } catch {
                return .failed
            }
            guard settledBefore, settledAfter else { return .unsettled }
            return after == before ? .unchanged : .changed
        }

        static func tallestScrollView(in view: UIView) -> UIScrollView? {
            var best: UIScrollView?
            func visit(_ v: UIView) {
                if let s = v as? UIScrollView,
                    s.contentSize.height > (best?.contentSize.height ?? 0)
                {
                    best = s
                }
                v.subviews.forEach(visit)
            }
            visit(view)
            return best
        }

        /// A window for `state`, set up, laid out and settled, and whether it
        /// held still.
        static func show(
            _ state: ShotState, in env: ShotEnvironment, scene: UIWindowScene
        ) -> (UIWindow, Bool) {
            state.setup(env)
            let host = UIHostingController(
                rootView: env.wrap(state.view(env), scheme: state.scheme))
            host.overrideUserInterfaceStyle = state.scheme == .dark ? .dark : .light
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(origin: .zero, size: state.phoneSize)
            window.overrideUserInterfaceStyle = host.overrideUserInterfaceStyle
            window.rootViewController = host
            window.isHidden = false
            if state.phoneSize.width > state.phoneSize.height {
                // Turned on its side an iPhone 17 has no top inset, 62 pt
                // beside the sensor housing and 21 pt at the home bar; the
                // scene here is upright, so say so.
                window.layoutIfNeeded()
                let now = window.safeAreaInsets
                host.additionalSafeAreaInsets = UIEdgeInsets(
                    top: -now.top, left: 62 - now.left, bottom: 21 - now.bottom,
                    right: 62 - now.right)
            }
            let settled = settle(window, env)
            return (window, settled)
        }

        static func release(_ window: UIWindow) {
            window.isHidden = true
            window.rootViewController = nil
        }

        /// After `settleTime`, the work `env` waits for must be done and two
        /// pictures `stableGap` apart must match.
        @discardableResult
        static func settle(_ window: UIWindow, _ env: ShotEnvironment) -> Bool {
            let size = window.bounds.size
            turn(window, for: settleTime)
            let limit = Date().addingTimeInterval(stableLimit)
            while env.pendingWork > 0 {
                guard Date() < limit else { return false }
                turn(window, for: stableGap)
            }
            var last = png(of: window, size: size)
            while Date() < limit {
                turn(window, for: stableGap)
                let next = png(of: window, size: size)
                if next == last { return true }
                last = next
            }
            return false
        }

        static func turn(_ window: UIWindow, for duration: TimeInterval) {
            let end = Date().addingTimeInterval(duration)
            repeat {
                window.layoutIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            } while Date() < end
            window.endEditing(true)
            window.layoutIfNeeded()
        }

        /// The window drawn into a fresh bitmap at `scale`, as PNG.
        static func png(of window: UIWindow, size: CGSize) -> Data? {
            let format = UIGraphicsImageRendererFormat()
            format.scale = scale
            format.opaque = true
            let renderer = UIGraphicsImageRenderer(size: size, format: format)
            return renderer.pngData { _ in
                window.drawHierarchy(
                    in: CGRect(origin: .zero, size: size), afterScreenUpdates: true)
            }
        }
    }

    /// Runs the picture check inside a real application, because a window
    /// needs a connected scene and only `UIApplicationMain` makes one. Started
    /// by `AppEntry` for `--render-shots <directory>`; exits the process.
    final class PhoneShotAppDelegate: UIResponder, UIApplicationDelegate {
        static var directory = URL(fileURLWithPath: NSTemporaryDirectory())

        func application(
            _ application: UIApplication,
            didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil
        ) -> Bool {
            Self.drawWhenSceneConnects(tries: 0)
            return true
        }

        /// The default scene connects a moment after launch; wait for it.
        ///
        /// A `Timer`, not `DispatchQueue.main.async`: the pictures turn the
        /// run loop themselves, and work that hops to the main actor only
        /// runs while no other block is running on the main queue. A timer
        /// is fired by the run loop directly, so the hop can still land.
        private static func drawWhenSceneConnects(tries: Int) {
            var tries = tries
            Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { timer in
                let scene = UIApplication.shared.connectedScenes
                    .compactMap { $0 as? UIWindowScene }.first
                guard let scene else {
                    tries += 1
                    if tries > 80 {
                        print("render-shots: no window scene connected")
                        exit(1)
                    }
                    return
                }
                timer.invalidate()
                let ok = MainActor.assumeIsolated {
                    PhoneShotRenderer.renderAll(to: directory, scene: scene)
                }
                fflush(stdout)
                exit(ok ? 0 : 1)
            }
        }
    }
#endif
