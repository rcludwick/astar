// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
// StationPicture.swift — sending a still picture over SSTV, as the C-ABI
// offers it (`iax_station_picture_*`).
//
// This file decides nothing about keying. The engine checks that sending is
// allowed, that a call exists, that the picture fits the transmit time-out and
// that nothing else is on the air, and it keys the radio itself. These types
// carry the picture in, and the engine's answers back out.
//
// A build of the engine without the `sstv-tx` feature refuses every call here
// with `IAX_ERR_UNSUPPORTED`; ``Station/pictureSendingCompiled`` says which
// kind of build this is.

import CAstarStation
import Foundation

/// One way a picture can be sent, as the engine lists it.
public struct PictureMode: Equatable, Decodable, Sendable {
    /// What ``Station/preparePicture(rgba:width:height:mode:framing:)`` takes.
    public let index: Int
    public let name: String
    /// The size of the picture this mode sends, in pixels.
    public let width: Int
    public let height: Int
    /// How long the whole key-down lasts, the silent lead-in and the tail
    /// included.
    public let seconds: Double

    public init(index: Int, name: String, width: Int, height: Int, seconds: Double) {
        self.index = index
        self.name = name
        self.width = width
        self.height = height
        self.seconds = seconds
    }
}

/// The engine's list of picture modes.
public struct PictureModes: Equatable, Decodable, Sendable {
    /// The index of the mode to preselect.
    public let defaultIndex: Int
    /// The silent time every picture starts with, before its first tone.
    public let leadSecs: Double
    /// In menu order.
    public let modes: [PictureMode]

    public init(defaultIndex: Int, leadSecs: Double, modes: [PictureMode]) {
        self.defaultIndex = defaultIndex
        self.leadSecs = leadSecs
        self.modes = modes
    }

    private enum CodingKeys: String, CodingKey {
        case defaultIndex = "default"
        case leadSecs = "lead_secs"
        case modes
    }
}

/// How an image that is not the mode's shape is made to fit.
public enum PictureFraming: UInt32, CaseIterable, Sendable {
    /// Fill the frame, cropping what overhangs.
    case fill = 0
    /// Keep the whole image, with black bars where it falls short.
    case fit = 1
}

/// A picture fitted to a mode: the pixels the engine will send if told to.
public struct PreparedPicture: Equatable, Sendable {
    public let width: Int
    public let height: Int
    /// `width * height * 3` bytes, red then green then blue, rows top to bottom.
    public let rgb: Data

    public init(width: Int, height: Int, rgb: Data) {
        self.width = width
        self.height = height
        self.rgb = rgb
    }
}

/// How a picture stopped.
public enum PictureEnd: String, Sendable {
    case sent
    case cancelled
    case timedOut = "timed_out"
    case callEnded = "call_ended"
}

/// Why the engine refused to send.
public enum PictureRefusal: Equatable, Sendable {
    /// Sending is switched off on this station.
    case notAllowed
    /// There is no call to send on.
    case noCall
    /// The call's network cannot carry a picture; the string names it.
    case wrongNetwork(String)
    /// The picture would not finish inside the transmit time-out.
    case tooLong(pictureSecs: Double, timeoutSecs: Double)
    /// Something else is already on the air.
    case onAir
    /// Anything else, including a word this version does not know. The text
    /// is in the failing call's error detail.
    case engine
}

/// What the picture sender is doing.
public struct PictureSendState: Equatable, Decodable, Sendable {
    public enum Phase: Equatable, Sendable {
        case idle
        case sending(mode: String, sentSecs: Double, totalSecs: Double)
        case ended(mode: String, end: PictureEnd)
    }

    public let phase: Phase
    /// Whether a prepared picture is waiting to be sent.
    public let pending: Bool
    /// Whether this station may send pictures at all.
    public let allowed: Bool
    /// Why the last send was refused, until the next prepare or send. It can
    /// be set while `phase` is `.sending`: a second send refused because the
    /// first is still on the air.
    public let refused: PictureRefusal?

    public init(phase: Phase, pending: Bool, allowed: Bool, refused: PictureRefusal? = nil) {
        self.phase = phase
        self.pending = pending
        self.allowed = allowed
        self.refused = refused
    }

    private enum CodingKeys: String, CodingKey {
        case state, mode, end, pending, allowed, refused, network
        case sentSecs = "sent_secs"
        case totalSecs = "total_secs"
        case pictureSecs = "picture_secs"
        case timeoutSecs = "timeout_secs"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pending = try c.decode(Bool.self, forKey: .pending)
        allowed = try c.decode(Bool.self, forKey: .allowed)
        switch try c.decode(String.self, forKey: .state) {
        case "idle":
            phase = .idle
        case "sending":
            phase = .sending(
                mode: try c.decode(String.self, forKey: .mode),
                sentSecs: try c.decode(Double.self, forKey: .sentSecs),
                totalSecs: try c.decode(Double.self, forKey: .totalSecs))
        case "ended":
            let word = try c.decode(String.self, forKey: .end)
            guard let end = PictureEnd(rawValue: word) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .end, in: c, debugDescription: "unknown picture end \(word)")
            }
            phase = .ended(mode: try c.decode(String.self, forKey: .mode), end: end)
        case let other:
            throw DecodingError.dataCorruptedError(
                forKey: .state, in: c, debugDescription: "unknown picture state \(other)")
        }
        if let word = try c.decodeIfPresent(String.self, forKey: .refused) {
            switch word {
            case "not_allowed": refused = .notAllowed
            case "no_call": refused = .noCall
            case "wrong_network":
                refused = .wrongNetwork(try c.decodeIfPresent(String.self, forKey: .network) ?? "")
            case "too_long":
                refused = .tooLong(
                    pictureSecs: try c.decode(Double.self, forKey: .pictureSecs),
                    timeoutSecs: try c.decode(Double.self, forKey: .timeoutSecs))
            case "on_air": refused = .onAir
            default: refused = .engine
            }
        } else {
            refused = nil
        }
    }
}

extension StationError {
    /// `IAX_ERR_PICTURE`: the engine refused to send. The state's `refused`
    /// says why.
    public static let pictureRefusedCode: Int32 = -29
    /// `IAX_ERR_SUPERSEDED`: a newer prepare, or a discard, overtook this
    /// prepare. It kept nothing.
    public static let pictureSupersededCode: Int32 = -30
}

extension Station {
    /// Whether this build of the engine can send pictures at all (the
    /// `sstv-tx` feature). When it cannot, every other call here throws
    /// `IAX_ERR_UNSUPPORTED`.
    public static var pictureSendingCompiled: Bool {
        iax_station_picture_compiled() != 0
    }

    /// Allow or stop allowing this station to send pictures. Off on every new
    /// station and kept in memory only. Turning it off while a picture is
    /// going out stops the picture.
    public func setPictureSendingAllowed(_ allowed: Bool) throws {
        _ = try check(iax_station_picture_set_allowed(handle, allowed))
    }

    /// Whether this station may send pictures.
    public func pictureSendingAllowed() throws -> Bool {
        var out = false
        _ = try check(iax_station_picture_allowed(handle, &out))
        return out
    }

    /// The modes a picture can be sent in.
    public func pictureModes() throws -> PictureModes {
        try readPictureJSON(PictureModes.self, "picture modes") { buf, len in
            iax_station_picture_modes_json(handle, buf, len)
        }
    }

    /// Fit an image to `mode` and keep the result as the pending picture.
    /// `rgba` is `width * height` pixels of four bytes each, rows top to
    /// bottom; a wrong length is refused by the engine. Resampling a large
    /// photo takes some milliseconds, so call this off the main thread.
    ///
    /// Throws code ``StationError/pictureSupersededCode`` when a newer prepare
    /// or a discard overtook this one.
    public func preparePicture(
        rgba: Data, width: Int, height: Int, mode: PictureMode, framing: PictureFraming
    ) throws -> PreparedPicture {
        // Negative or oversized values cannot be valid; hand the engine
        // values it will refuse rather than trapping on conversion.
        let w = UInt32(clamping: max(width, 0))
        let h = UInt32(clamping: max(height, 0))
        let capacity = max(mode.width, 0) * max(mode.height, 0) * 3
        var out = [UInt8](repeating: 0, count: capacity)
        var outW: UInt32 = 0
        var outH: UInt32 = 0
        let handle = self.handle
        let rc = rgba.withUnsafeBytes { src -> Int32 in
            out.withUnsafeMutableBufferPointer { dst -> Int32 in
                iax_station_picture_prepare(
                    handle, src.bindMemory(to: UInt8.self).baseAddress, UInt(rgba.count),
                    w, h, UInt32(clamping: max(mode.index, 0)), framing.rawValue,
                    dst.baseAddress, UInt(dst.count), &outW, &outH)
            }
        }
        _ = try check(rc)
        let size = Int(outW) * Int(outH) * 3
        return PreparedPicture(
            width: Int(outW), height: Int(outH), rgb: Data(out.prefix(min(size, out.count))))
    }

    /// Send the pending picture on the current call. Nothing is pending
    /// afterwards, whatever this returns. An engine refusal throws code
    /// ``StationError/pictureRefusedCode`` and ``pictureState()`` says why;
    /// sending with nothing pending throws `IAX_ERR_INVALID`.
    public func sendPicture() throws {
        _ = try check(iax_station_picture_send(handle))
    }

    /// Stop the picture going out and unkey. Does nothing when none is.
    public func cancelPicture() throws {
        _ = try check(iax_station_picture_cancel(handle))
    }

    /// Drop the pending picture without sending it. Does not touch a picture
    /// that is going out.
    public func discardPicture() throws {
        _ = try check(iax_station_picture_discard(handle))
    }

    /// The picture sender's state. Cheap, and never waits on a picture
    /// starting.
    public func pictureState() throws -> PictureSendState {
        try readPictureJSON(PictureSendState.self, "picture state") { buf, len in
            iax_station_picture_state_json(handle, buf, len)
        }
    }

    /// Read one JSON document with a sizing call and a fill, growing once if
    /// the document grew in between, as ``sstvState()`` does.
    private func readPictureJSON<T: Decodable>(
        _ type: T.Type, _ what: String,
        _ fn: (UnsafeMutablePointer<CChar>?, UInt) -> Int32
    ) throws -> T {
        let needed = fn(nil, 0)
        if needed < 0 { throw StationError.from(needed, detail: lastErrorDetail()) }
        var buf = [CChar](repeating: 0, count: Int(needed) + 1)
        var rc = buf.withUnsafeMutableBufferPointer { fn($0.baseAddress, UInt($0.count)) }
        if rc < 0 { throw StationError.from(rc, detail: lastErrorDetail()) }
        if rc > Int32(buf.count - 1) {
            buf = [CChar](repeating: 0, count: Int(rc) + 1)
            rc = buf.withUnsafeMutableBufferPointer { fn($0.baseAddress, UInt($0.count)) }
            if rc < 0 { throw StationError.from(rc, detail: lastErrorDetail()) }
        }
        guard let data = String(cString: buf).data(using: .utf8),
            let value = try? JSONDecoder().decode(type, from: data)
        else {
            throw StationError(code: -1, text: "undecodable \(what) json", detail: "")
        }
        return value
    }
}
