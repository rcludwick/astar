// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//
// watch() follows an @Observable value without Combine. It replaces the
// `$value.sink` subscriptions that ObservableObject's @Published offered.
//
// How it works: `withObservationTracking` runs `read()` and records which
// observable properties it touched. The first time any of them is about to
// change, it calls its `onChange` once and forgets the registration. That call
// comes in `willSet`, before the new value is stored, so reading there would
// see the old value. Instead the watcher schedules a job on the main actor;
// by the time that job runs, the write (and any further writes in the same
// turn) has finished. The job reads again inside a fresh
// `withObservationTracking`, which both fetches the latest value and re-arms
// the watch, then reports the value if it differs from the last one reported.
//
// So a burst of writes within one main-actor turn produces one report, of the
// final value. Combine reported every intermediate value; this does not.

import Observation

/// Keeps `onChange` informed of `read()`'s value for as long as the token lives.
@MainActor
public final class WatchToken {
    // The token is the only strong owner of the watcher. Observation's
    // callbacks hold it weakly, so dropping the token ends the watch.
    private var watcher: WatchTarget?

    fileprivate init(_ watcher: WatchTarget) {
        self.watcher = watcher
    }

    /// Stops all further calls and releases the `read` and `onChange`
    /// closures at once.
    public func cancel() {
        watcher = nil
    }
}

/// Calls `onChange` once now with the current value when `initial` is true,
/// and again after each change, with the latest value. Equal consecutive
/// values are not reported.
///
/// Meant for models whose state lives on the main actor: `read()` runs there,
/// and so does `onChange`, one main-actor turn after the write, with the
/// value as it stands then. Several writes in one turn are reported once, as
/// their final value.
///
/// An `onChange` that writes to something it watches is allowed, but the
/// writes must converge: each one schedules another report, so a callback
/// that always writes a new value loops forever, one turn at a time.
///
/// Cancelling, or releasing the token, stops reports and frees both closures
/// at once. One weak registration stays in the observed object's registrar
/// until the next write to a watched property, which removes it without
/// calling anything; Observation offers no way to remove it sooner.
@MainActor
public func watch<Value: Equatable>(
    initial: Bool = true,
    _ read: @escaping @MainActor () -> Value,
    onChange: @escaping @MainActor (Value) -> Void
) -> WatchToken {
    let watcher = Watcher(read: read, onChange: onChange)
    watcher.start(initial: initial)
    return WatchToken(watcher)
}

/// The non-generic face of a watcher. Observation's callback holds only this
/// type, so the callback captures no generic metatype, which keeps it clean
/// under complete concurrency checking.
@MainActor
private class WatchTarget {
    func changed() {}
}

@MainActor
private final class Watcher<Value: Equatable>: WatchTarget {
    private let read: @MainActor () -> Value
    private let onChange: @MainActor (Value) -> Void
    /// The last value reported, or, with `initial: false` before any report,
    /// the value read when the watch started.
    private var last: Value?

    init(read: @escaping @MainActor () -> Value, onChange: @escaping @MainActor (Value) -> Void) {
        self.read = read
        self.onChange = onChange
    }

    func start(initial: Bool) {
        let value = track()
        last = value
        if initial { onChange(value) }
    }

    /// Reads the value and arms a one-shot observation of what it touched.
    private func track() -> Value {
        let target: WatchTarget = self
        return withObservationTracking {
            read()
        } onChange: { [weak target] in
            // willSet: the new value is not stored yet. Re-read on the main
            // actor after the writer has finished.
            Task { @MainActor [weak target] in
                target?.changed()
            }
        }
    }

    override func changed() {
        let value = track()
        guard value != last else { return }
        last = value
        onChange(value)
    }
}
