// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import Foundation
import os

#if canImport(IOKit)
    import IOKit.hid
#endif

/// Reads a button's extra keys (the M600's + / − / ← →) as raw HID report
/// bytes. The controller talks to this protocol, so its tests use a fake and
/// no test ever opens a HID device.
public protocol RemoteKeysReader: AnyObject {
    /// One input report's key byte. On the main thread.
    var onReport: ((UInt8) -> Void)? { get set }
    /// The device appeared (true) or went away (false). On the main thread.
    var onPresence: ((Bool) -> Void)? { get set }
    /// Watch for a consumer-control device whose product name starts with
    /// `namePrefix`, and take it over while it is there.
    func start(namePrefix: String)
    /// Let the device go and stop watching.
    func stop()
}

/// A reader that watches for no device and opens none: what a phone, which
/// has no HID remote keys, and the picture renderer hand the controller. It is
/// a class because `RemoteKeysReader` is class-bound.
public final class NoRemoteKeysReader: RemoteKeysReader {
    public var onReport: ((UInt8) -> Void)?
    public var onPresence: ((Bool) -> Void)?
    public init() {}
    public func start(namePrefix: String) {}
    public func stop() {}
}

/// Whether astar may read HID input from other devices: macOS calls this
/// Input Monitoring.
public enum RemoteKeysAccess: Equatable, Sendable {
    case granted, denied, unknown

    /// The current answer. Asking never shows a prompt.
    public static func access() -> RemoteKeysAccess {
        #if canImport(IOKit)
            let answer = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)
            if answer == kIOHIDAccessTypeGranted { return .granted }
            if answer == kIOHIDAccessTypeDenied { return .denied }
        #endif
        return .unknown
    }

    /// Asks macOS for Input Monitoring. The first time, macOS shows its
    /// prompt; after that it only reports the answer. Returns whether access
    /// is granted.
    @discardableResult
    public static func requestAccess() -> Bool {
        #if canImport(IOKit)
            return IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        #else
            return false
        #endif
    }
}

#if canImport(IOKit)
    /// The production reader, over IOKit's HID manager.
    ///
    /// It matches consumer-control devices (usage page 0x0C, usage 1), and of
    /// those opens only the one whose product name starts with the prefix. It
    /// opens that device *seized*, so macOS stops turning its keys into
    /// system volume and play/pause while astar has it. Nothing else is
    /// opened: the manager itself is never opened, so no other device, and no
    /// keyboard, is touched. `stop()` closes the device, which hands its keys
    /// back to macOS.
    ///
    /// Constructing it does nothing. The manager exists only between `start`
    /// and `stop`, and the app calls `start` only for a config whose PTT
    /// button has extra keys.
    public final class IOHIDRemoteKeysReader: RemoteKeysReader {
        private static let logger = Logger(subsystem: "com.aj7hr.astar", category: "remote-keys")
        private static let reportCapacity = 64

        public var onReport: ((UInt8) -> Void)?
        public var onPresence: ((Bool) -> Void)?

        private var manager: IOHIDManager?
        private var device: IOHIDDevice?
        private var buffer: UnsafeMutablePointer<UInt8>?
        private var namePrefix = ""

        public init() {}

        deinit { stop() }

        public func start(namePrefix: String) {
            stop()
            self.namePrefix = namePrefix
            let manager = IOHIDManagerCreate(
                kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
            let matching: [String: Any] = [
                kIOHIDDeviceUsagePageKey as String: 0x0C, kIOHIDDeviceUsageKey as String: 0x01,
            ]
            IOHIDManagerSetDeviceMatching(manager, matching as CFDictionary)
            let context = Unmanaged.passUnretained(self).toOpaque()
            IOHIDManagerRegisterDeviceMatchingCallback(
                manager,
                { context, _, _, device in
                    guard let context else { return }
                    Unmanaged<IOHIDRemoteKeysReader>.fromOpaque(context).takeUnretainedValue()
                        .matched(device)
                }, context)
            IOHIDManagerRegisterDeviceRemovalCallback(
                manager,
                { context, _, _, device in
                    guard let context else { return }
                    Unmanaged<IOHIDRemoteKeysReader>.fromOpaque(context).takeUnretainedValue()
                        .removed(device)
                }, context)
            IOHIDManagerScheduleWithRunLoop(
                manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            self.manager = manager
            // The manager is never opened (that would open every consumer
            // control unseized), so do not rely on the matching callback alone
            // for a device that is already there: look at the present ones
            // now. One that also arrives through the callback is skipped by
            // `matched`, which holds at most one device.
            if let present = IOHIDManagerCopyDevices(manager) as NSSet? {
                for object in present.allObjects {
                    matched(object as! IOHIDDevice)
                }
            }
        }

        public func stop() {
            closeDevice()
            if let manager {
                IOHIDManagerRegisterDeviceMatchingCallback(manager, nil, nil)
                IOHIDManagerRegisterDeviceRemovalCallback(manager, nil, nil)
                IOHIDManagerUnscheduleFromRunLoop(
                    manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            }
            manager = nil
        }

        private func matched(_ candidate: IOHIDDevice) {
            // Already holding a device (this one, from the other discovery
            // path, or another unit): leave it.
            guard device == nil,
                let name = IOHIDDeviceGetProperty(candidate, kIOHIDProductKey as CFString)
                    as? String,
                name.hasPrefix(namePrefix)
            else { return }
            let result = IOHIDDeviceOpen(candidate, IOOptionBits(kIOHIDOptionsTypeSeizeDevice))
            guard result == kIOReturnSuccess else {
                Self.logger.error(
                    "could not take over \(name, privacy: .public): IOReturn \(result)")
                return
            }
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: Self.reportCapacity)
            let context = Unmanaged.passUnretained(self).toOpaque()
            IOHIDDeviceRegisterInputReportCallback(
                candidate, buffer, Self.reportCapacity,
                { context, _, _, _, reportID, report, length in
                    guard let context else { return }
                    Unmanaged<IOHIDRemoteKeysReader>.fromOpaque(context).takeUnretainedValue()
                        .received(reportID: reportID, report: report, length: length)
                }, context)
            IOHIDDeviceScheduleWithRunLoop(
                candidate, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            device = candidate
            self.buffer = buffer
            onPresence?(true)
        }

        private func removed(_ gone: IOHIDDevice) {
            guard let device, CFEqual(device, gone) else { return }
            closeDevice()
            onPresence?(false)
        }

        /// The M600 sends report ID 0 and one byte. A device with numbered
        /// reports puts the ID first, so the key byte follows it.
        private func received(reportID: UInt32, report: UnsafeMutablePointer<UInt8>, length: Int) {
            let index = reportID == 0 ? 0 : 1
            guard length > index else { return }
            onReport?(report[index])
        }

        private func closeDevice() {
            guard let device else { return }
            if let buffer {
                IOHIDDeviceRegisterInputReportCallback(
                    device, buffer, Self.reportCapacity, nil, nil)
            }
            IOHIDDeviceUnscheduleFromRunLoop(
                device, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
            self.device = nil
            buffer?.deallocate()
            buffer = nil
        }
    }
#endif
