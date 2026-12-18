// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarStation
import CoreGraphics
import Foundation
import Observation

/// The Send Picture sheet: the image a person chose, how it will look, and
/// whether it can go out now. One of these lives as long as one sheet.
///
/// The engine keeps one prepared picture, and Send sends whatever that is. So
/// what this class guards is that the preview on screen and the picture in
/// the engine are the same one. Two things do that:
///
/// - Every load, prepare and discard runs on the session's picture queue, the
///   one a send runs on, so they reach the engine in the order they were
///   asked for.
/// - Each request gets a number, and an answer counts only if no newer
///   request has been made. Until the newest answer is in, `canSend` is
///   false.
///
/// Nothing here transmits except `send(onStarted:)`, which only the sheet's
/// Send button calls.
@MainActor
@Observable
public final class SstvSendSheet: Identifiable {
    /// The image chosen, once it has loaded.
    public private(set) var image: SstvSourceImage?
    /// The engine's own fitted picture. While a newer one is being made this
    /// is still the one before it.
    public private(set) var preview: CGImage?
    /// An image is on its way or loading, or its preview is being made.
    public private(set) var isPreparing = false
    /// Send was pressed and the engine has not answered yet.
    public private(set) var isSending = false
    /// What went wrong last, as a sentence to show.
    public private(set) var problem: String?
    /// How many loads and prepares have failed. The view speaks `problem`
    /// each time this goes up. A refused send is not counted: the session's
    /// announcement feed speaks those.
    public private(set) var failures = 0
    /// In menu order. Empty if the engine can't send pictures.
    public let modes: [PictureMode]
    /// Changing it saves its name as the mode to start with next time.
    public var mode: PictureMode? {
        get { chosenMode }
        set {
            guard newValue != chosenMode else { return }
            chosenMode = newValue
            if let newValue { session.sstvSettings.sendMode = newValue.name }
            keepsProblem = false
            if showsTestCard { useTestImage() } else { prepareAgain() }
        }
    }
    /// The image on the sheet is the app's own test card, which follows the
    /// mode. Choosing any image turns this off.
    public private(set) var showsTestCard = false
    public var framing: PictureFraming = .fill {
        didSet {
            guard framing != oldValue else { return }
            keepsProblem = false
            prepareAgain()
        }
    }

    /// Behind `mode`, so that the mode the sheet starts with is not saved as
    /// one the person picked.
    private var chosenMode: PictureMode?
    /// The engine holds exactly the picture `preview` shows.
    private var previewIsCurrent = false
    private var closed = false
    /// The engine took this sheet's picture, or the person stopped it first.
    /// The sheet is on its way out.
    private var handedOver = false
    /// The newest request's number.
    @ObservationIgnored private var generation = 0
    /// The newest request is for an image that has not been read yet. It is
    /// prepared when it has.
    @ObservationIgnored private var isLoading = false
    /// `problem` says why a send was refused, and nothing has been chosen or
    /// changed since. A good prepare then leaves it up: it is about the send,
    /// and preparing a picture has not answered it.
    @ObservationIgnored private var keepsProblem = false
    @ObservationIgnored private let session: CallSession

    public init(session: CallSession) {
        self.session = session
        let list = try? session.station.pictureModes()
        let modes = list?.modes ?? []
        self.modes = modes
        let remembered = session.sstvSettings.sendMode
        chosenMode =
            modes.first { $0.name == remembered }
            ?? modes.first { $0.index == list?.defaultIndex }
    }

    // MARK: - Choosing an image

    /// An image has been dropped, and its data is on its way from another
    /// app. From now until it has arrived and been prepared, Send is off: the
    /// preview is of the image before it. Pass the number returned to
    /// `choose(url:for:)` or `choose(data:name:for:)` when the data arrives,
    /// or when it turns out there is none. An image chosen or dropped in the
    /// meantime takes over, and then that call does nothing.
    ///
    /// `nil` means the drop is not wanted: a send is starting, or the sheet
    /// is closed.
    public func expectImage() -> Int? {
        guard !isSending else { return nil }
        let request = newLoad()
        if request != nil { showsTestCard = false }
        return request
    }

    /// Load the test card, drawn at the mode's exact size, as the image. It
    /// goes through the same load and prepare as a chosen file. It does not
    /// send anything.
    public func useTestImage() {
        guard !isSending, let mode, let request = newLoad() else { return }
        showsTestCard = true
        let callsign = session.operatorCallsign
        load(request) {
            SstvTestCard.draw(
                width: mode.width, height: mode.height, modeName: mode.name, callsign: callsign)
        }
    }

    #if canImport(ImageIO)
        public func choose(url: URL) {
            guard let request = newLoad() else { return }
            showsTestCard = false
            choose(url: url, for: request)
        }

        public func choose(data: Data, name: String) {
            guard let request = newLoad() else { return }
            showsTestCard = false
            choose(data: data, name: name, for: request)
        }

        /// The dropped file `expectImage()` gave `request` for.
        public func choose(url: URL, for request: Int) {
            load(request) { try SstvImageLoader.load(url: url) }
        }

        /// The dropped image `expectImage()` gave `request` for, or `nil` if
        /// the other app delivered nothing.
        public func choose(data: Data?, name: String, for request: Int) {
            load(request) { try SstvImageLoader.load(data: data ?? Data(), name: name) }
        }
    #endif

    private func newLoad() -> Int? {
        guard !closed else { return nil }
        isLoading = true
        keepsProblem = false
        return newRequest()
    }

    private func load(_ request: Int, _ read: @escaping () throws -> SstvSourceImage) {
        guard isNewest(request) else { return }
        session.runPictureWork { [weak self] in
            let result = Result { try read() }
            sstvOnMain { MainActor.assumeIsolated { self?.loaded(result, request) } }
        }
    }

    private func loaded(_ result: Result<SstvSourceImage, Error>, _ request: Int) {
        guard isNewest(request) else { return }
        isLoading = false
        switch result {
        case .success(let image):
            self.image = image
            prepare()
        case .failure(let error):
            image = nil
            failed((error as? SstvImageError)?.message ?? SstvSendText.prepareFailed(""))
        }
    }

    // MARK: - Preparing

    /// The mode or the framing changed, or a send used the picture up. An
    /// image still loading is prepared with the new values when it lands.
    private func prepareAgain() {
        guard !isLoading else { return }
        prepare()
    }

    /// Have the engine fit the image to the mode, and show what it made.
    private func prepare() {
        guard !closed, let image else { return }
        // Before the mode is looked at: with none, a prepare still on its way
        // for the mode before is out of date too.
        let request = newRequest()
        guard let mode else {
            failed(SstvSendText.prepareFailed(SstvSendText.noMode))
            return
        }
        let station = session.station
        let framing = framing
        session.runPictureWork { [weak self] in
            let result = Result {
                try station.preparePicture(
                    rgba: image.rgba, width: image.width, height: image.height, mode: mode,
                    framing: framing)
            }
            sstvOnMain { MainActor.assumeIsolated { self?.prepared(result, request) } }
        }
    }

    private func prepared(_ result: Result<PreparedPicture, Error>, _ request: Int) {
        guard isNewest(request) else { return }
        switch result {
        case .success(let picture):
            guard let preview = Self.image(from: picture) else {
                failed(SstvSendText.prepareFailed(""))
                return
            }
            self.preview = preview
            previewIsCurrent = true
            isPreparing = false
            if !keepsProblem { problem = nil }
        case .failure(let error):
            let error = error as? StationError
            // Overtaken by a newer request, whose answer is the one to show.
            if error?.code == StationError.pictureSupersededCode { return }
            failed(SstvSendText.prepareFailed(error?.detail ?? ""))
        }
    }

    private func newRequest() -> Int {
        generation += 1
        previewIsCurrent = false
        isPreparing = true
        return generation
    }

    private func isNewest(_ request: Int) -> Bool { !closed && request == generation }

    private func failed(_ reason: String) {
        preview = nil
        isPreparing = false
        problem = reason
        keepsProblem = false
        failures += 1
    }

    /// The prepared picture as a `CGImage`, or `nil` when its size and its
    /// bytes disagree.
    private static func image(from picture: PreparedPicture) -> CGImage? {
        let rowBytes = picture.width * 3
        guard picture.width > 0, picture.height > 0,
            picture.rgb.count == rowBytes * picture.height,
            let space = CGColorSpace(name: CGColorSpace.sRGB),
            let provider = CGDataProvider(data: picture.rgb as CFData)
        else { return nil }
        return CGImage(
            width: picture.width, height: picture.height, bitsPerComponent: 8, bitsPerPixel: 24,
            bytesPerRow: rowBytes, space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    // MARK: - What the sheet says

    /// What the person should know before sending, and why Send is off when
    /// the call or the mode is the reason.
    public var warnings: [String] {
        var lines: [String] = []
        if mode != nil, !fitsTimeout {
            lines.append(SstvSendText.tooLong(timeoutSeconds: session.txTimeoutSeconds))
        }
        if session.status == .answered, session.activeCallNetwork == .echolink {
            lines.append(SstvSendText.echolinkNote)
        }
        switch session.sstvSendAvailability {
        case .available:
            break
        case .blocked(let reason):
            // Once Send is pressed, what is on the air is this sheet's own
            // picture. That holds after the engine has it too, because a
            // sheet is still drawn while it slides away.
            if !isSending, !handedOver { lines.append(reason) }
        case .hidden:
            let allowed = session.pictureSendingCompiled && session.sstvSettings.sendShown
            lines.append(allowed ? SstvSendText.noCallNow : SstvSendText.refusal(.notAllowed))
        }
        return lines
    }

    /// How long the picture keys the transmitter.
    public var durationText: String? { mode.map { SstvSendText.takes($0.seconds) } }

    /// The preview for VoiceOver: "beach.jpg, Scottie 2, 320 by 256". Empty
    /// until an image has loaded.
    public var previewLabel: String {
        guard let image, let mode else { return "" }
        return "\(image.name), \(mode.name), \(mode.width) by \(mode.height)"
    }

    /// A picture exactly as long as the time-out fits, as in the engine.
    private var fitsTimeout: Bool {
        guard let mode else { return false }
        return mode.seconds <= Double(session.txTimeoutSeconds)
    }

    public var canSend: Bool {
        previewIsCurrent && fitsTimeout && !isSending && !closed
            && session.sstvSendAvailability == .available
    }

    // MARK: - Sending and closing

    /// Send the picture the preview shows. This keys the transmitter, so only
    /// the sheet's Send button may call it. `onStarted` runs when the picture
    /// is out of the sheet's hands and the sheet can go away; after a refusal
    /// it never runs, and `problem` says why.
    public func send(onStarted: @escaping () -> Void) {
        guard canSend, let mode else { return }
        isSending = true
        problem = nil
        // Whatever comes of it, the engine drops the picture.
        previewIsCurrent = false
        session.sendPreparedPicture(mode: mode) { [weak self] result in
            MainActor.assumeIsolated { self?.sendAnswered(result, onStarted) }
        }
    }

    private func sendAnswered(_ result: SstvSendResult, _ onStarted: () -> Void) {
        isSending = false
        if result == .started { handedOver = true }
        // A closed sheet has nobody to tell, and must leave the engine's
        // picture to the sheet opened after it.
        guard !closed else { return }
        switch result {
        case .started:
            onStarted()
        case .refused(let reason):
            problem = reason
            keepsProblem = true
            // The mode can have changed while the send was pending, so the
            // card is drawn again rather than re-prepared.
            if showsTestCard { useTestImage() } else { prepareAgain() }
        }
    }

    /// The person pressed Cancel. If Send was pressed a moment before and the
    /// engine has not answered yet, they have changed their mind: stop that
    /// picture too.
    public func cancel() {
        if isSending, !closed { session.stopPicture() }
        close()
    }

    /// The sheet has gone away. Drops the picture waiting in the engine; one
    /// already going out carries on. A second call does nothing, because by
    /// then the waiting picture may be another sheet's.
    public func close() {
        guard !closed else { return }
        closed = true
        isPreparing = false
        let station = session.station
        session.runPictureWork { try? station.discardPicture() }
    }
}
