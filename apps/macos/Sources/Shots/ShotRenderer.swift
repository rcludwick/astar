// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(macOS)
    import AppKit
    import AstarCore
    import SwiftUI

    /// Draws every `ShotCatalog` state to a PNG, offscreen.
    ///
    /// Each picture is an `NSHostingView` sized to the state and drawn with
    /// `cacheDisplay(in:to:)` into a bitmap at twice its point size. Not
    /// `ImageRenderer`: that draws SwiftUI only, and leaves out the
    /// AppKit-backed controls (`Toggle`, `Slider`, segmented pickers) that
    /// make up half of Settings.
    ///
    /// The hosting view is the content of a window that is never shown. A
    /// SwiftUI `List` is an `NSTableView`, and with no window at all it
    /// measures its rows too short, so every open Settings section came out
    /// clipped. The window is borderless, created with `defer: true` (so the
    /// window server never gets a window for it), placed far beyond every
    /// screen, and never ordered in: nothing calls `orderFront`,
    /// `makeKey` or `display` on it. It exists only in render mode, after
    /// the activation policy is `.prohibited`. Nothing appears on screen;
    /// every picture and the self-test check `isVisible` is still false.
    @MainActor
    enum ShotRenderer {
        /// Pixels per point.
        static let scale: CGFloat = 2

        /// How long the main run loop turns before a picture is taken, so the
        /// view's `onAppear` work, its first timers and anything it hopped
        /// onto the main queue have all landed.
        static let settleTime: TimeInterval = 0.4

        /// Windows this run has made, and how many were ever found visible.
        private(set) static var windowsCreated = 0
        private(set) static var windowsFoundVisible = 0

        /// Render every state to `<directory>/<name>.png`, then run every
        /// change check. Prints what it did; returns false on any failure.
        static func renderAll(to directory: URL) -> Bool {
            do {
                try FileManager.default.createDirectory(
                    at: directory, withIntermediateDirectories: true)
            } catch {
                print("render-shots: cannot create \(directory.path): \(error)")
                return false
            }
            var ok = true
            let states = ShotCatalog.all
            for state in states {
                let env = ShotEnvironment()
                guard case (let host, let settled)? = show(state, in: env) else {
                    env.tearDown()
                    return false
                }
                if !settled {
                    print("render-shots: \(state.name): never held still")
                    ok = false
                }
                let url = directory.appendingPathComponent("\(state.name).png")
                if let data = png(of: host) {
                    do {
                        try data.write(to: url)
                    } catch {
                        print("render-shots: \(state.name): cannot write: \(error)")
                        ok = false
                    }
                } else {
                    print("render-shots: \(state.name): could not draw")
                    ok = false
                }
                if !release(host) {
                    print("render-shots: \(state.name): its window became visible")
                    ok = false
                }
                env.tearDown()
            }
            print("render-shots: \(states.count) pictures")

            for check in ShotCatalog.changeChecks {
                let outcome = run(check)
                print("change check \(check.name): \(outcome.line)")
                if outcome != .changed { ok = false }
            }

            if windowsFoundVisible > 0 {
                print("render-shots: \(windowsFoundVisible) window(s) became visible")
                ok = false
            }
            return ok
        }

        /// What one change check found.
        enum ChangeOutcome: Equatable {
            /// Moved, and landed exactly on the target state.
            case changed
            /// The live view did not move at all.
            case unchanged
            /// It moved, but not to what a fresh drawing of the target shows:
            /// part of the view did not follow the model.
            case wrong(target: String)
            /// The live view, or the target, never held still.
            case unsettled
            /// A picture could not be drawn, or a window became visible.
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
        static func run(_ check: ShotChangeCheck) -> ChangeOutcome {
            let liveEnv = ShotEnvironment()
            defer { liveEnv.tearDown() }
            guard case (let host, let settledBefore)? = show(check.before, in: liveEnv),
                let before = png(of: host)
            else { return .failed }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                check.mutate(liveEnv)
            }
            let settledAfter = settle(host, liveEnv)
            let after = png(of: host)
            let liveHidden = release(host)

            let targetEnv = ShotEnvironment()
            defer { targetEnv.tearDown() }
            guard case (let targetHost, let settledTarget)? = show(check.target, in: targetEnv)
            else {
                return .failed
            }
            let target = png(of: targetHost)
            let targetHidden = release(targetHost)

            guard liveHidden, targetHidden, let after, let target else { return .failed }
            guard settledBefore, settledAfter, settledTarget else { return .unsettled }
            if after == before { return .unchanged }
            if after != target { return .wrong(target: check.target.name) }
            return .changed
        }

        /// A hosting view for `state`, set up, laid out and settled, as the
        /// content of a never-shown window, and whether it held still. `nil`
        /// if the activation policy is not `.prohibited`: then no window is
        /// made at all.
        static func show(_ state: ShotState, in env: ShotEnvironment) -> (
            NSHostingView<AnyView>, Bool
        )? {
            guard NSApplication.shared.activationPolicy() == .prohibited else {
                print(
                    "render-shots: activation policy is not .prohibited; refusing to make a window")
                return nil
            }
            state.setup(env)
            let host = NSHostingView(rootView: env.wrap(state.view(env), scheme: state.scheme))
            host.appearance = NSAppearance(named: state.scheme == .dark ? .darkAqua : .aqua)
            let window = ShotWindow(
                contentRect: CGRect(origin: offScreenOrigin(), size: state.size),
                styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.initialFirstResponder = nil
            window.appearance = host.appearance
            window.contentView = host
            windowsCreated += 1
            host.frame = CGRect(origin: .zero, size: state.size)
            let settled = settle(host, env)
            return (host, settled)
        }

        /// A point beyond the top-right corner of every screen, so the
        /// window's frame overlaps none of them even if it were ordered in.
        static func offScreenOrigin() -> CGPoint {
            let all = NSScreen.screens.map(\.frame).reduce(CGRect.zero) { $0.union($1) }
            return CGPoint(x: all.maxX + 10_000, y: all.maxY + 10_000)
        }

        /// Detach `host` from its window and close the window. Returns false
        /// if the window was visible, which must never happen. Closing a
        /// window that was never ordered in does not show it.
        @discardableResult
        static func release(_ host: NSView) -> Bool {
            guard let window = host.window else { return true }
            let hidden = !window.isVisible
            if !hidden { windowsFoundVisible += 1 }
            window.contentView = nil
            window.close()
            return hidden
        }

        /// After `settleTime`, the picture must also hold still: two pictures
        /// `stableGap` apart must match. Work that lands late (a worker hop
        /// on a busy machine) then still makes it into the picture, rather
        /// than into one run's picture and not the next's.
        static let stableGap: TimeInterval = 0.15
        static let stableLimit: TimeInterval = 4

        /// Turn the run loop and lay out until `settleTime` has passed, the
        /// work `env` is waiting for has finished, and the view has stopped
        /// changing. False if it was still changing, or the work was still
        /// running, after `stableLimit`.
        @discardableResult
        static func settle(_ host: NSView, _ env: ShotEnvironment) -> Bool {
            turn(host, for: settleTime)
            let limit = Date().addingTimeInterval(stableLimit)
            while env.pendingWork > 0 {
                guard Date() < limit else { return false }
                turn(host, for: stableGap)
            }
            var last = png(of: host)
            while Date() < limit {
                turn(host, for: stableGap)
                let next = png(of: host)
                if next == last { return true }
                last = next
            }
            return false
        }

        /// Turn the run loop and lay out for `duration`.
        static func turn(_ host: NSView, for duration: TimeInterval) {
            let end = Date().addingTimeInterval(duration)
            repeat {
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            } while Date() < end
            // No text field keeps focus: a field editor's insertion point
            // blinks, and a picture taken mid-blink differs from the last.
            host.window?.makeFirstResponder(nil)
            host.layoutSubtreeIfNeeded()
        }

        /// The view drawn into a fresh bitmap at `scale`, as PNG.
        static func png(of view: NSView) -> Data? {
            let bounds = view.bounds
            guard
                let rep = NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * scale),
                    pixelsHigh: Int(bounds.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                    bitsPerPixel: 0)
            else { return nil }
            rep.size = bounds.size
            view.cacheDisplay(in: bounds, to: rep)
            return rep.representation(using: .png, properties: [:])
        }

        // MARK: - Self-test

        /// Build one environment and check that everything in it is the inert
        /// kind, then draw one picture and check its window never became
        /// visible. Prints each check; returns false if any failed.
        static func selfTest() -> Bool {
            let env = ShotEnvironment()
            defer { env.tearDown() }
            let central = env.bluetoothCentralFactory()
            var drewHidden = false
            if let first = ShotCatalog.all.first, case (let host, _)? = show(first, in: env) {
                _ = png(of: host)
                let window = host.window
                drewHidden = window != nil && window?.isVisible == false && release(host)
            }
            let checks: [(String, Bool)] = [
                ("session station is a ShotStation", env.session.isDriving(ShotStation.self)),
                ("Bluetooth central is the no-op one", central is ShotBLECentral),
                ("Bluetooth controller has built no central", !env.bluetooth.hasCentral),
                ("serial controller holds no open port", env.serial.openPortCount == 0),
                ("serial controller was built with no opener", !env.serial.canOpen),
                (
                    "preferences suite is astar.shots.*",
                    ProcessStorage.defaultsSuiteName?.hasPrefix("astar.shots.") == true
                        && env.suiteName.hasPrefix("astar.shots.")
                ),
                ("Keychain backend is the in-memory one", ProcessStorage.keychainIsInMemory),
                (
                    "activation policy is .prohibited",
                    NSApplication.shared.activationPolicy() == .prohibited
                ),
                (
                    "every window the renderer made stayed invisible",
                    drewHidden && windowsCreated > 0 && windowsFoundVisible == 0
                ),
            ]
            var ok = true
            for (name, passed) in checks + pictureSheetKeyChecks() {
                print("self-test: \(passed ? "ok" : "FAILED"): \(name)")
                if !passed { ok = false }
            }
            return ok
        }
    }

    extension ShotRenderer {
        /// Return and Escape on the Send Picture sheet, ready to send. Send
        /// keys a transmitter, so Return must not press it. Escape is here to
        /// show that a key given this way does reach the sheet's buttons.
        fileprivate static func pictureSheetKeyChecks() -> [(String, Bool)] {
            let env = ShotEnvironment()
            defer { env.tearDown() }
            guard
                let state = ShotCatalog.all.first(where: { $0.name == "sstv-sheet-ready-light" }),
                case (let host, _)? = show(state, in: env), let sheet = env.pictureSheet
            else { return [("the Send Picture sheet could be drawn", false)] }
            defer { release(host) }

            func press(_ characters: String, _ keyCode: UInt16) -> Bool {
                guard let window = host.window,
                    let event = NSEvent.keyEvent(
                        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                        windowNumber: window.windowNumber, context: nil, characters: characters,
                        charactersIgnoringModifiers: characters, isARepeat: false,
                        keyCode: keyCode)
                else { return false }
                let used = window.performKeyEquivalent(with: event)
                turn(host, for: 0.1)
                return used
            }
            let ready = sheet.canSend
            let returnUsed = press("\r", 36)
            let stillReady = sheet.canSend && env.session.sstvOutgoing == nil
            let escapeUsed = press("\u{1b}", 53)
            return [
                ("Return does not press Send Picture’s Send", ready && !returnUsed && stillReady),
                ("Escape cancels Send Picture", escapeUsed && !sheet.canSend),
            ]
        }
    }

    /// The never-shown window. It also refuses to hand focus to any view: a
    /// focused text field draws its bezel differently and blinks an
    /// insertion point, and whether a field had taken focus by the time of
    /// the picture changed from run to run.
    final class ShotWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }

        override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
            guard responder == nil || responder === self else { return false }
            return super.makeFirstResponder(responder)
        }
    }
#endif
