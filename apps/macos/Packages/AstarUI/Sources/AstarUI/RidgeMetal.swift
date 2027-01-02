// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

// The 3D spectrum's ridges drawn by the GPU. Everything Metal is in this
// file, except how the graph is drawn from another angle than the standard
// one: that is in RidgeTurned.swift. A platform without Metal draws with the
// shapes in SpectrumRidges.swift.
#if canImport(Metal)
    import AstarCore
    import Metal
    import QuartzCore
    import SwiftUI

    // MARK: - Is there a GPU to draw with

    /// Whether the GPU can draw the ridges in this run of the app, found out
    /// by trying.
    @MainActor
    @Observable
    final class RidgeGPU {
        static let shared = RidgeGPU()

        /// What the GPU draws with. `nil` until the try has succeeded, when it
        /// failed, and for the rest of the run once `RidgeLoss.gpu` is lost.
        private(set) var program: RidgeProgram?

        /// Whether the try is over, however it went.
        private(set) var isDecided = false

        /// Whether the graphs can be drawn from another angle than the standard
        /// one. All of them can, or none.
        var canTurn: Bool { program?.turned != nil && !hasLostTurning }
        private var hasLostTurning = false

        /// How the graphs that draw with it reach Metal.
        @ObservationIgnored let hooks: RidgeHooks

        @ObservationIgnored private var tried = false
        @ObservationIgnored private let load: @Sendable () throws -> RidgeProgram

        init(
            hooks: RidgeHooks = RidgeHooks(),
            load: @escaping @Sendable () throws -> RidgeProgram = { try RidgeProgram() }
        ) {
            self.hooks = hooks
            self.load = load
        }

        /// Try once. Compiling the shader takes a moment, so it happens away
        /// from the main thread. Later calls return at once.
        func prepare() async {
            guard !tried else { return }
            tried = true
            defer { isDecided = true }
            do {
                let load = load
                let program = try await Task.detached(priority: .userInitiated) {
                    try load()
                }.value
                self.program = program
                NSLog("[astar] 3D spectrum: drawn by the GPU (%@)", program.device.name)
            } catch {
                NSLog(
                    "[astar] 3D spectrum: drawn by the processor, no GPU: %@",
                    String(describing: error))
            }
        }

        /// The GPU reported `error`: do without what it `cost` from now on. It
        /// is not tried again, so a GPU that keeps failing cannot make the graph
        /// flicker between the two.
        func fail(_ error: Error, cost: RidgeLoss) {
            switch cost {
            case .turning:
                // A frame that was on its way when turning was given up may
                // fail too. That is the same loss, not another one.
                guard canTurn else { return }
                hasLostTurning = true
                NSLog(
                    "[astar] 3D spectrum: from the usual angle only after a GPU error: %@",
                    String(describing: error))
            case .gpu:
                guard program != nil else { return }
                program = nil
                NSLog(
                    "[astar] 3D spectrum: drawn by the processor after a GPU error: %@",
                    String(describing: error))
            }
        }
    }

    /// What has to be done without after a GPU error.
    enum RidgeLoss {
        /// A turned frame ended in an error. The standard angle needs much less
        /// of the GPU, and is still drawn by it.
        case turning
        /// The GPU failed at the standard angle, or in a way that is not about
        /// the angle, such as keeping the main thread waiting.
        case gpu
    }

    /// The places where a graph on screen depends on what the GPU and the
    /// screen do. The app uses them as they are here. A test, or the cost
    /// measurement, makes a `RidgeGPU` with others.
    struct RidgeHooks {
        /// Also draw for a window that is not on screen.
        var drawsUnseen = false
        /// Called with each frame just before it goes to the GPU.
        var willCommit: @MainActor (MTLCommandBuffer, MTLTexture) -> Void = { _, _ in }
        var nextDrawable: @MainActor (CAMetalLayer) -> CAMetalDrawable? = { $0.nextDrawable() }
        /// The time in seconds, on a clock that only runs forward.
        var now: @MainActor () -> CFTimeInterval = { CACurrentMediaTime() }
        /// Show a drawable once the GPU has its commands. Metal's own way to
        /// do it takes no drawable but its own.
        var present: @MainActor (CAMetalDrawable, MTLCommandBuffer) -> Void = { $1.present($0) }
        /// Hold up the caller until the GPU has a frame's commands.
        var waitUntilScheduled: @MainActor (MTLCommandBuffer) -> Void = {
            $0.waitUntilScheduled()
        }
        /// Call back when a drawable has been shown, or dropped. `false` if
        /// the system will not say: the iPhone simulator has no way to ask.
        var whenShown: @MainActor (CAMetalDrawable, @escaping @Sendable () -> Void) -> Bool = {
            #if targetEnvironment(simulator)
                return false
            #else
                let done = $1
                $0.addPresentedHandler { _ in done() }
                return true
            #endif
        }
        /// What went wrong with a finished frame.
        var errorOf: @Sendable (MTLCommandBuffer) -> Error? = { $0.error }
    }

    private struct RidgeGPUKey: EnvironmentKey {
        static let defaultValue: RidgeGPU? = nil
    }

    extension EnvironmentValues {
        /// The GPU to draw the ridges with, or `nil`, as in the app, for the
        /// one every graph shares.
        var ridgeGPU: RidgeGPU? {
            get { self[RidgeGPUKey.self] }
            set { self[RidgeGPUKey.self] = newValue }
        }
    }

    /// The GPU itself, its queue of work and the compiled shaders. All of them
    /// may be used from any thread, and none changes after `init`.
    final class RidgeProgram: @unchecked Sendable {
        enum Failure: Error {
            case noDevice, noQueue, noFunction, noMemory
            /// The layer kept having no texture to draw into.
            case noDrawable
            /// The GPU took too long to have a frame's commands.
            case slowToSchedule
            /// The graph has more pixels than a texture can.
            case tooLarge
        }

        /// Plain sRGB numbers, blended as they are, like SwiftUI's.
        static let pixelFormat = MTLPixelFormat.bgra8Unorm

        let device: MTLDevice
        let queue: MTLCommandQueue
        let pipeline: MTLRenderPipelineState
        /// The same for a camera at another angle than the standard one. `nil`
        /// when this GPU cannot do that. The standard angle doesn't need it.
        let turned: RidgeTurnedProgram?

        /// The sources are parameters so that tests can break them.
        init(
            device: MTLDevice? = RidgeProgram.preferredDevice(), source: String = ridgeShader,
            turnedSource: String = ridgeTurnedShader
        ) throws {
            guard let device else { throw Failure.noDevice }
            guard let queue = device.makeCommandQueue() else { throw Failure.noQueue }
            let library = try device.makeLibrary(source: source, options: nil)
            guard let vertex = library.makeFunction(name: "ridgeVertex"),
                let fragment = library.makeFunction(name: "ridgeFragment")
            else { throw Failure.noFunction }
            pipeline = try device.makeRenderPipelineState(
                descriptor: Self.pipeline(vertex, fragment, isBlended: true))
            turned = Self.turned(device: device, source: turnedSource)
            queue.label = "astar 3D spectrum"
            self.device = device
            self.queue = queue
        }

        private static func turned(device: MTLDevice, source: String) -> RidgeTurnedProgram? {
            do {
                return try RidgeTurnedProgram(device: device, source: source)
            } catch {
                NSLog(
                    "[astar] 3D spectrum: from the usual angle only: %@",
                    String(describing: error))
                return nil
            }
        }

        static func pipeline(
            _ vertex: MTLFunction, _ fragment: MTLFunction, isBlended: Bool
        ) -> MTLRenderPipelineDescriptor {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = vertex
            descriptor.fragmentFunction = fragment
            // Over what is there already, by as much of the pixel as a ridge
            // covers. The shader has multiplied the colours by that.
            let color = descriptor.colorAttachments[0]
            color?.pixelFormat = Self.pixelFormat
            color?.isBlendingEnabled = isBlended
            color?.sourceRGBBlendFactor = .one
            color?.sourceAlphaBlendFactor = .one
            color?.destinationRGBBlendFactor = .oneMinusSourceAlpha
            color?.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return descriptor
        }

        /// The low-power GPU on a Mac with two, which is plenty for this.
        /// Asking for the default one there would wake the other.
        static func preferredDevice() -> MTLDevice? {
            #if os(macOS)
                let devices = MTLCopyAllDevices()
                if let low = devices.first(where: \.isLowPower) { return low }
            #endif
            return MTLCreateSystemDefaultDevice()
        }
    }

    // MARK: - What is drawn

    /// Everything the ridges' picture depends on besides its size. Two equal
    /// ones make the same picture, so the second is not drawn.
    struct RidgeDrawing: Equatable {
        var history: SpectrumHistory
        var reduceMotion: Bool
        var scale: RidgeScale
        var colors: RidgeColors
        var look = RidgeLook.outlines
        /// The angle it is seen from.
        var camera = RidgeCamera.standard

        /// Whether `other` differs in more than the sound.
        func looksDifferent(from other: RidgeDrawing) -> Bool {
            scale != other.scale || colors != other.colors || look != other.look
                || camera != other.camera
        }
    }

    /// What one frame is drawn with besides the lines themselves, as the
    /// shader reads it. Lengths are in pixels.
    private struct GPUFrame {
        /// A ridge's box at the very front and at the very back: left, width,
        /// baseline, height.
        var front: SIMD4<Float>
        var back: SIMD4<Float>
        /// The picture's width and height, and the scale's floor and top.
        var view: SIMD4<Float>
        /// Half a finished line's thickness at the front and at the back, and
        /// its strength at both.
        var style: SIMD4<Float>
        /// Half the live line's thickness, and 1 if it is sent sound. Then
        /// `RidgeLook.fill` and `RidgeLook.lineBrightness`, for the standard
        /// angle: a turned view has its own in `GPUTurn`.
        var live: SIMD4<Float>
        /// The time it shows and how long the history is, in seconds; pixels
        /// to a point; and how far up the box a line has its full strength.
        var clock: SIMD4<Float>
        /// The first finished line's slot, how many there are, and how many
        /// slots.
        var lines: SIMD4<UInt32>
    }

    /// Draws one graph's ridges into a texture.
    ///
    /// What a finished line is, its levels and when it was heard, goes to the
    /// GPU once, when the line is first drawn, into a slot of `store`. Where
    /// it stands follows from its age, and the shader works that out. So a
    /// frame sends only the live line's levels, one `GPUFrame` to both shaders
    /// and the colours, however many lines there are: about 900 bytes, which
    /// Metal copies as the frame is encoded. A turned one also sends where the
    /// camera is and more of the colours already mixed: about 1,900 bytes in
    /// all. The one thing the processor could change under a frame still being
    /// drawn is a slot, and a slot is written again only when every frame that
    /// read it is done.
    @MainActor
    final class RidgePainter {
        let program: RidgeProgram

        private struct Slot {
            var ridge: SpectrumRidge?
            var lastFrame = 0
        }

        /// The slots, one after the other. Each has a line's
        /// `RidgeGeometry.points` levels, then its time on the history's clock
        /// and 1 if it is sent sound.
        ///
        /// Line `n` is in slot `n` modulo their number, so the lines of a
        /// frame stand in order, from some slot on and round the end.
        private var store: MTLBuffer?
        private var slots: [Slot] = []
        private static let slotSize = RidgeGeometry.points + 2
        /// Slots beyond those of a full history. The ones a frame in flight
        /// still reads have to be left alone while new lines come.
        private static let spareSlots = 128
        private var frame = 0
        private var palette: (key: RidgeColors, colors: Colors)?
        private let progress = RidgeFrameProgress()
        /// Only while the view is turned.
        private(set) var turnedTextures: RidgeTurnedTextures?
        /// Whether those have to have memory of their own: the GPU ran out of
        /// room for them without it.
        private var needsMemory = false

        /// How many ridges have been sent to the GPU, for the tests.
        private(set) var uploads = 0

        init(program: RidgeProgram) { self.program = program }

        /// Whether the last frame was drawn in the GPU's own small memory, in
        /// which it can run out of room for all the triangles.
        var drawsInTiles: Bool { turnedTextures?.isInTiles == true }

        /// Give the turned view's textures real memory from now on.
        func stopDrawingInTiles() {
            needsMemory = true
            if drawsInTiles { turnedTextures = nil }
        }

        /// Frames given to the GPU and not finished.
        var framesInFlight: Int { frame - progress.finished }

        /// Call `next` once, when at most the newest frame is still in flight.
        /// Asking for that frame by number means that a GPU which catches up
        /// during this very call is noticed too.
        func whenCaughtUp(_ next: @escaping @Sendable () -> Void) {
            progress.after(frame - 1, next)
        }

        /// Encode one picture of `drawing` into `target`, at `scale` pixels to
        /// a point, over nothing: what no ridge covers stays transparent. The
        /// caller commits the result.
        ///
        /// At the standard angle the lines are drawn flat, one over the other,
        /// and at any other as a solid body. `turned` is for the tests: it
        /// chooses between the two whatever the angle.
        func encode(
            _ drawing: RidgeDrawing, into target: MTLTexture, scale: CGFloat,
            turned: Bool? = nil
        ) throws -> MTLCommandBuffer {
            let isTurned = turned ?? !drawing.camera.isStandard
            guard !isTurned || program.turned != nil else {
                throw RidgeProgram.Failure.noFunction
            }
            let moment = RidgeMoment(drawing.history, reduceMotion: drawing.reduceMotion)
            guard let commands = program.queue.makeCommandBuffer() else {
                throw RidgeProgram.Failure.noMemory
            }
            let pass = try pass(into: target, isTurned: isTurned)
            // Before the encoder: these can throw, and an encoder that is let
            // go before it ends stops the app.
            let colors = try colors(for: drawing.colors)
            let next = frame + 1
            let ridges = drawing.history.ridges[moment.shown]
            try upload(ridges, of: drawing.history, frame: next)
            guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else {
                throw RidgeProgram.Failure.noMemory
            }
            if let live = drawing.history.live {
                encode(
                    ridges, live, at: moment, drawing, colors, with: encoder,
                    size: CGSize(width: target.width, height: target.height), scale: scale,
                    isTurned: isTurned)
            }
            encoder.endEncoding()
            frame = next
            commands.addCompletedHandler { [progress] _ in progress.finish(next) }
            return commands
        }

        /// A pass that starts from nothing and leaves its picture in `target`.
        /// Frames in flight keep textures that are let go here.
        private func pass(
            into target: MTLTexture, isTurned: Bool
        ) throws -> MTLRenderPassDescriptor {
            if isTurned {
                if let turnedTextures, turnedTextures.fits(target) {
                    return turnedTextures.pass(into: target)
                }
                let textures = try RidgeTurnedTextures(
                    device: program.device, width: target.width, height: target.height,
                    needsMemory: needsMemory)
                turnedTextures = textures
                return textures.pass(into: target)
            }
            turnedTextures = nil
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColor(
                red: 0, green: 0, blue: 0, alpha: 0)
            pass.colorAttachments[0].storeAction = .store
            return pass
        }

        /// Draw `ridges`, back to front, and `live` over them, as they stand at
        /// `moment`.
        private func encode(
            _ ridges: ArraySlice<SpectrumRidge>, _ live: SpectrumRidge, at moment: RidgeMoment,
            _ drawing: RidgeDrawing, _ colors: Colors, with encoder: MTLRenderCommandEncoder,
            size: CGSize, scale: CGFloat, isTurned: Bool
        ) {
            func box(depth: Double) -> SIMD4<Float> {
                let box = RidgeGeometry.frame(depth: depth)
                return SIMD4(
                    SIMD4(box.left, box.width, box.baseline, box.height)
                        * SIMD4(size.width, size.width, size.height, size.height))
            }
            let style = RidgeStyle(lines: drawing.history.fullCount)
            let halfWidths = SIMD2<Float>(style.widths * Double(scale) / 2)
            let frame = GPUFrame(
                front: box(depth: 0), back: box(depth: 1),
                view: SIMD4(
                    Float(size.width), Float(size.height), drawing.scale.floor, drawing.scale.top),
                style: SIMD4(lowHalf: halfWidths, highHalf: SIMD2<Float>(style.strengths)),
                live: SIMD4(
                    Float(RidgeStyle.liveWidth * scale / 2), live.isTransmit ? 1 : 0,
                    drawing.look.fill, drawing.look.lineBrightness),
                clock: SIMD4(
                    Self.turned(moment.now), Float(drawing.history.seconds), Float(scale),
                    Float(RidgePalette.fullStrengthAt)),
                lines: SIMD4(
                    UInt32((ridges.first?.id ?? 0) % slots.count), UInt32(ridges.count),
                    UInt32(slots.count), 0))

            encoder.setVertexBuffer(store, offset: 0, index: 0)
            Self.levels(of: live.bins).withUnsafeBytes {
                encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 1)
            }
            withUnsafeBytes(of: frame) {
                encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 2)
                encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 2)
            }
            colors.plain.withUnsafeBytes {
                encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 0)
            }
            if isTurned, let turned = program.turned {
                turned.draw(
                    drawing.camera, look: drawing.look, count: ridges.count,
                    fullCount: drawing.history.fullCount, emptyBack: moment.emptyBack,
                    scale: scale, colors: colors.plain,
                    strengths: style.strengths, with: encoder)
                return
            }
            encoder.setFragmentBuffer(colors.fill, offset: 0, index: 3)
            encoder.setRenderPipelineState(program.pipeline)
            // The GPU draws the lines of a call in their order, so back to
            // front holds.
            encoder.drawPrimitives(
                type: .triangle, vertexStart: 0,
                vertexCount: (RidgeGeometry.points - 1) * ridgeVerticesPerStep,
                instanceCount: ridges.count + 1)
        }

        private static func turned(_ time: Double) -> Float {
            Float(time.truncatingRemainder(dividingBy: ridgeClockTurn))
        }

        /// The `RidgeGeometry.points` levels a line is drawn from. Silence lies
        /// on the floor, and fewer bins than that are joined by straight lines,
        /// as `SpectrumRidgeShape` does.
        private static func levels(of bins: [Float]) -> [Float] {
            let points = RidgeGeometry.points
            guard bins.count > 1 else {
                return Array(repeating: SpectrumHistory.floorDBFS, count: points)
            }
            guard bins.count < points else { return RidgeGeometry.reduced(bins, to: points) }
            return (0..<points).map { i in
                let place = Float(i * (bins.count - 1)) / Float(points - 1)
                let before = min(Int(place), bins.count - 2)
                return bins[before] + (bins[before + 1] - bins[before]) * (place - Float(before))
            }
        }

        /// Send the lines that are not in the store yet.
        private func upload(
            _ ridges: ArraySlice<SpectrumRidge>, of history: SpectrumHistory, frame: Int
        ) throws {
            let needed = max(ridges.count, Int(history.fullCount.rounded(.up)))
            if slots.count < needed { try makeStore(slots: needed + Self.spareSlots) }
            let finished = progress.finished
            for ridge in ridges {
                let slot = ridge.id % slots.count
                // The number alone is not enough: it starts from 0 again when
                // the history is cleared.
                if slots[slot].ridge != ridge {
                    if slots[slot].lastFrame > finished {
                        // A frame in flight still reads this one. Start on a
                        // new store; the frames keep the old one until they
                        // end. All of this frame's lines go there, each in a
                        // slot of its own.
                        try makeStore(slots: slots.count)
                        return try upload(ridges, of: history, frame: frame)
                    }
                    write(ridge, to: slot)
                }
                slots[slot].lastFrame = frame
            }
        }

        private func write(_ ridge: SpectrumRidge, to slot: Int) {
            guard let store else { return }
            let values =
                Self.levels(of: ridge.bins)
                + [Self.turned(ridge.time), ridge.isTransmit ? 1 : 0]
            values.withUnsafeBytes {
                (store.contents() + slot * Self.slotSize * MemoryLayout<Float>.stride)
                    .copyMemory(from: $0.baseAddress!, byteCount: $0.count)
            }
            slots[slot].ridge = ridge
            uploads += 1
        }

        private func makeStore(slots count: Int) throws {
            guard
                let buffer = program.device.makeBuffer(
                    length: count * Self.slotSize * MemoryLayout<Float>.stride,
                    options: .storageModeShared)
            else { throw RidgeProgram.Failure.noMemory }
            store = buffer
            slots = Array(repeating: Slot(), count: count)
        }

        /// How much of the GPU's memory the lines take, for the tests.
        var storeBytes: Int { store?.length ?? 0 }

        private struct Colors {
            /// The panel's colour and the floor's, then eight stops for received
            /// sound and eight for sent: red, green, blue, and how far up the
            /// ridge it sits. The first one's colour reaches up to where the line
            /// has its full strength, as in `RidgePalette.gradient`.
            let plain: [SIMD4<Float>]
            /// The gradient at full strength, for the inside of a ridge at the
            /// standard angle: `ridgeRampSize` colours in sRGB from the floor to
            /// the top for received sound, then as many for sent. Lines cover
            /// each other many times over there, so the mixing is done here
            /// once and not for every pixel.
            let fill: MTLBuffer
        }

        /// This can throw, so it has to come before the frame's encoder.
        private func colors(for key: RidgeColors) throws -> Colors {
            if let palette, palette.key == key { return palette.colors }
            let source = RidgePalette(key)
            func eight(_ stops: [RidgePalette.Stop]) -> [SIMD4<Float>] {
                (0..<8).map { i in
                    let stop = stops[min(i, stops.count - 1)]
                    return SIMD4(stop.rgb, Float(i == 0 ? RidgePalette.fullStrengthAt : stop.at))
                }
            }
            let (receive, transmit) = (eight(source.receive), eight(source.transmit))
            let ramps = RidgeMixedColors.ramp(receive) + RidgeMixedColors.ramp(transmit)
            guard
                let fill = program.device.makeBuffer(
                    bytes: ramps, length: ramps.count * MemoryLayout<SIMD4<Float>>.stride,
                    options: .storageModeShared)
            else { throw RidgeProgram.Failure.noMemory }
            let colors = Colors(
                plain: [SIMD4(RidgePalette.panelRGB, 1), SIMD4(RidgePalette.planeRGB, 1)]
                    + receive + transmit,
                fill: fill)
            palette = (key, colors)
            return colors
        }
    }

    /// Which frame the GPU finished last. Metal reports it on a thread of its
    /// own, and one queue finishes its frames in order.
    private final class RidgeFrameProgress: @unchecked Sendable {
        private let lock = NSLock()
        private var last = 0
        private var waiting: (frame: Int, next: @Sendable () -> Void)?

        var finished: Int { lock.withLock { last } }

        func finish(_ frame: Int) {
            let call = lock.withLock { () -> (@Sendable () -> Void)? in
                last = max(last, frame)
                guard let waiting, waiting.frame <= last else { return nil }
                self.waiting = nil
                return waiting.next
            }
            call?()
        }

        /// Call `next` once, when `frame` is finished: from the GPU's thread,
        /// or here and now if it already is. Only the last call counts.
        func after(_ frame: Int, _ next: @escaping @Sendable () -> Void) {
            let isFinished = lock.withLock {
                if last < frame { waiting = (frame, next) }
                return last >= frame
            }
            if isFinished { next() }
        }
    }

    /// Which frames are on their way to the screen: handed over, and not
    /// shown or dropped yet. Metal reports that on a thread of its own.
    private final class RidgeFramesToShow: @unchecked Sendable {
        /// How long to wait for a frame to be shown. A hidden or closed window
        /// may never show it, and then nothing reports it.
        private static let patience: CFTimeInterval = 0.25

        private let lock = NSLock()
        /// When each frame was handed over.
        private var sent: [Int: CFTimeInterval] = [:]
        private var next: (@Sendable () -> Void)?

        func add(_ frame: Int, now: CFTimeInterval) {
            lock.withLock { sent[frame] = now }
        }

        /// `frame` was shown, or never will be.
        func remove(_ frame: Int) {
            let call = lock.withLock { () -> (@Sendable () -> Void)? in
                guard sent.removeValue(forKey: frame) != nil else { return nil }
                defer { next = nil }
                return next
            }
            call?()
        }

        /// `nil` when there is room for another frame beside at most
        /// `limit - 1`. Otherwise how long until there is even if nothing is
        /// reported, and `next` is called once if something is. Only the last
        /// call's `next` counts.
        func waitForRoom(
            limit: Int, now: CFTimeInterval, _ next: @escaping @Sendable () -> Void
        ) -> CFTimeInterval? {
            lock.withLock {
                sent = sent.filter { now - $0.value < Self.patience }
                guard sent.count >= limit, let oldest = sent.values.min() else {
                    self.next = nil
                    return nil
                }
                self.next = next
                return oldest + Self.patience - now
            }
        }
    }

    // MARK: - The layer on screen

    /// The ridges on a Metal layer, for `SpectrumRidges` to stack between the
    /// floor and the labels.
    struct RidgeSurface {
        let program: RidgeProgram
        let drawing: RidgeDrawing
        let hooks: RidgeHooks
        /// Called when the GPU could not draw, with what that costs.
        let failed: @MainActor (Error, RidgeLoss) -> Void

        @MainActor
        private func makeView() -> RidgeSurfaceView {
            RidgeSurfaceView(program: program, hooks: hooks, failed: failed)
        }
    }

    #if os(macOS)
        extension RidgeSurface: NSViewRepresentable {
            func makeNSView(context: Context) -> RidgeSurfaceView { makeView() }

            func updateNSView(_ view: RidgeSurfaceView, context: Context) {
                view.show(drawing)
            }
        }
    #else
        extension RidgeSurface: UIViewRepresentable {
            func makeUIView(context: Context) -> RidgeSurfaceView { makeView() }

            func updateUIView(_ view: RidgeSurfaceView, context: Context) {
                view.show(drawing)
            }
        }
    #endif

    /// Decides when to draw: once for each change, and never while nobody
    /// can see it. A change that comes then is drawn when the window can be
    /// seen again, or, for a graph that was scrolled away or hidden inside its
    /// window, with the next reading.
    @MainActor
    final class RidgeSurfaceDriver {
        /// How many frames the GPU may be working on, and how many may be
        /// waiting for the screen. The layer has three drawables, and
        /// `nextDrawable` holds up the main thread, for up to a second, when
        /// none is free. With one on screen and one on its way, one is.
        private static let maxInFlight = 2
        /// Give up on the GPU when it has no drawable this often in a row, or
        /// once if asking took `longWait` seconds. Also when it took that long
        /// to have the commands of a frame that is waited for, at any angle. The
        /// main thread stands still meanwhile, and push-to-talk with it.
        private static let maxMisses = 3
        private static let longWait: CFTimeInterval = 0.5
        /// How long to wait before trying again after having none.
        private static let retryDelay = 0.05
        /// The largest texture every supported GPU can draw into.
        private static let maxPixels: CGFloat = 16384

        let layer: CAMetalLayer
        let painter: RidgePainter
        /// Draws what is due, if the view can be seen by then.
        var redraw: @MainActor () -> Void
        private let hooks: RidgeHooks
        private let failed: @MainActor (Error, RidgeLoss) -> Void
        private var drawing: RidgeDrawing?
        private var isDue = false
        /// The next frame must appear together with the rest of the window:
        /// the size or the colours around it changed too.
        private var isTogether = true
        /// What has been given up. Each is reported once, and nothing that
        /// needs it is drawn again.
        private var losses: Set<RidgeLoss> = []
        private let toShow = RidgeFramesToShow()
        private var lastFrame = 0
        private var misses = 0
        private var retry: Task<Void, Never>?
        /// `retry` is planned because there was no drawable.
        private var isAfterMiss = false

        init(
            layer: CAMetalLayer, program: RidgeProgram, hooks: RidgeHooks = RidgeHooks(),
            failed: @escaping @MainActor (Error, RidgeLoss) -> Void
        ) {
            // The view replaces this once it can answer.
            redraw = {}
            self.layer = layer
            self.hooks = hooks
            self.failed = failed
            painter = RidgePainter(program: program)
            layer.device = program.device
            layer.pixelFormat = RidgeProgram.pixelFormat
            layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
            layer.isOpaque = false
            // A test reads its frames back.
            layer.framebufferOnly = !hooks.drawsUnseen
            #if os(macOS)
                // Otherwise a graph updated as often as the screen could
                // wait here for the screen, holding up the main thread.
                layer.displaySyncEnabled = false
            #endif
        }

        func show(_ new: RidgeDrawing, isVisible: Bool) {
            guard new != drawing else { return }
            if let drawing, new.looksDifferent(from: drawing) { isTogether = true }
            drawing = new
            isDue = true
            drawIfDue(isVisible: isVisible)
        }

        /// The view may have a new size or scale factor.
        func fit(_ size: CGSize, scale: CGFloat, isVisible: Bool) {
            let pixels = CGSize(
                width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
            // A Metal layer does not take an empty size.
            guard pixels.width >= 1, pixels.height >= 1 else { return }
            // It would take one that is too large, and quietly use less.
            guard max(pixels.width, pixels.height) <= Self.maxPixels else {
                if isVisible || hooks.drawsUnseen {
                    frameFailed(RidgeProgram.Failure.tooLarge, cost: .gpu)
                }
                return
            }
            if pixels != layer.drawableSize || scale != layer.contentsScale {
                layer.contentsScale = scale
                layer.drawableSize = pixels
                isTogether = true
                isDue = true
            }
            drawIfDue(isVisible: isVisible)
        }

        func drawIfDue(isVisible: Bool) {
            guard isVisible || hooks.drawsUnseen else {
                // Misses from before say nothing about when it is back.
                misses = 0
                if isAfterMiss { cancelRetry() }
                return
            }
            let size = layer.drawableSize
            // After a miss, only the retry asks again. One layout pass comes
            // here several times, and would use up every try at once.
            guard isDue, !isAfterMiss, let drawing, size.width >= 1, size.height >= 1
            else { return }
            // What a frame of this drawing costs if it ends in an error.
            let cost = drawing.camera.isStandard ? RidgeLoss.gpu : .turning
            guard !losses.contains(.gpu), !losses.contains(cost) else { return }
            guard painter.framesInFlight < Self.maxInFlight else {
                // The GPU is behind. Draw the newest change when it catches
                // up; this may be the last one for a while.
                painter.whenCaughtUp { [weak self] in
                    Task { @MainActor in self?.redraw() }
                }
                return
            }
            // The same when the screen is behind.
            let wait = toShow.waitForRoom(limit: Self.maxInFlight, now: hooks.now()) {
                [weak self] in
                Task { @MainActor in self?.redraw() }
            }
            if let wait { return redraw(after: wait) }
            layer.presentsWithTransaction = isTogether
            let asked = hooks.now()
            guard let drawable = hooks.nextDrawable(layer) else {
                misses += 1
                if misses >= Self.maxMisses || hooks.now() - asked >= Self.longWait {
                    // Nothing was drawn yet, so this is not about the angle.
                    frameFailed(RidgeProgram.Failure.noDrawable, cost: .gpu)
                } else {
                    redraw(after: Self.retryDelay)
                    isAfterMiss = true
                }
                return
            }
            misses = 0
            do {
                let commands = try painter.encode(
                    drawing, into: drawable.texture, scale: layer.contentsScale)
                lastFrame += 1
                let frame = lastFrame
                let isInTiles = painter.drawsInTiles
                commands.addCompletedHandler { [weak self, errorOf = hooks.errorOf] commands in
                    self?.frameFinished(
                        frame, errorOf(commands), cost: cost, isInTiles: isInTiles)
                }
                if hooks.whenShown(drawable, { [toShow] in toShow.remove(frame) }) {
                    // Nothing has presented it yet, so it cannot be gone.
                    toShow.add(frame, now: hooks.now())
                }
                hooks.willCommit(commands, drawable.texture)
                if isTogether {
                    commands.commit()
                    let asked = hooks.now()
                    hooks.waitUntilScheduled(commands)
                    let isSlow = hooks.now() - asked >= Self.longWait
                    drawable.present()
                    if isSlow {
                        // The angle may not be why. The next frame of the
                        // standard one would be waited for too, and could hold
                        // up push-to-talk a second time.
                        frameFailed(RidgeProgram.Failure.slowToSchedule, cost: .gpu)
                    }
                } else {
                    hooks.present(drawable, commands)
                    commands.commit()
                }
                isDue = false
                isTogether = false
            } catch {
                frameFailed(error, cost: cost)
            }
        }

        /// Called on a thread of Metal's when the GPU is done with a frame.
        /// Most frames end with nothing to do, so the main thread is not
        /// woken for them.
        ///
        /// `cost` goes by the angle this frame was drawn at. The graph may be at
        /// another one by now.
        nonisolated private func frameFinished(
            _ frame: Int, _ error: Error?, cost: RidgeLoss, isInTiles: Bool
        ) {
            guard let error else { return }
            toShow.remove(frame)
            Task { @MainActor in
                // A turned view has many triangles, and some iPhones have no
                // room for them unless its textures have memory of their own.
                // That is no reason to give up the GPU: draw it again with
                // some. The frame after this one may fail in the same way
                // before that, so what counts is how this one was drawn.
                if isInTiles, (error as? MTLCommandBufferError)?.code == .memoryless {
                    self.painter.stopDrawingInTiles()
                    self.isDue = true
                    return self.redraw(after: 0)
                }
                self.frameFailed(error, cost: cost)
            }
        }

        /// Try again in `seconds`, instead of when that was last planned for.
        private func redraw(after seconds: Double) {
            cancelRetry()
            retry = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1e9))
                guard !Task.isCancelled else { return }
                self?.isAfterMiss = false
                self?.redraw()
            }
        }

        private func cancelRetry() {
            retry?.cancel()
            retry = nil
            isAfterMiss = false
        }

        private func frameFailed(_ error: Error, cost: RidgeLoss) {
            #if !os(macOS)
                // An iPhone app may not use the GPU once it is in the
                // background. A frame caught by that says nothing about the
                // GPU. Draw it when the app is back, which it may be already.
                if (error as? MTLCommandBufferError)?.code == .notPermitted {
                    isDue = true
                    return redraw(after: Self.retryDelay)
                }
            #endif
            guard !losses.contains(.gpu), losses.insert(cost).inserted else { return }
            // Later, because this may be in the middle of a view update, and
            // what it changes makes the views update again.
            Task { @MainActor [failed] in failed(error, cost) }
        }
    }

    #if os(macOS)
        /// Lets clicks through, and is nothing to VoiceOver.
        final class RidgeSurfaceView: NSView {
            private(set) var driver: RidgeSurfaceDriver!
            private var occlusion: NSObjectProtocol?

            init(
                program: RidgeProgram, hooks: RidgeHooks,
                failed: @escaping @MainActor (Error, RidgeLoss) -> Void
            ) {
                super.init(frame: .zero)
                driver = RidgeSurfaceDriver(
                    layer: CAMetalLayer(), program: program, hooks: hooks, failed: failed)
                driver.redraw = { [weak self] in self?.fit() }
                wantsLayer = true
                layerContentsRedrawPolicy = .never
                setAccessibilityElement(false)
            }

            override func makeBackingLayer() -> CALayer { driver.layer }

            @available(*, unavailable)
            required init?(coder: NSCoder) { fatalError("not made from a nib") }

            deinit {
                if let occlusion { NotificationCenter.default.removeObserver(occlusion) }
            }

            override func hitTest(_ point: NSPoint) -> NSView? { nil }

            func show(_ drawing: RidgeDrawing) { driver.show(drawing, isVisible: isSeen) }

            /// On a window that shows at least in part, and scrolled into
            /// view there.
            private var isSeen: Bool {
                window?.occlusionState.contains(.visible) == true && !visibleRect.isEmpty
            }

            private func fit() {
                // AppKit may size the view before there is a driver.
                driver?.fit(
                    bounds.size, scale: window?.backingScaleFactor ?? 2, isVisible: isSeen)
            }

            override func layout() {
                super.layout()
                fit()
            }

            override func setFrameSize(_ newSize: NSSize) {
                super.setFrameSize(newSize)
                fit()
            }

            override func viewDidChangeBackingProperties() {
                super.viewDidChangeBackingProperties()
                fit()
            }

            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                if let occlusion { NotificationCenter.default.removeObserver(occlusion) }
                occlusion = window.map { window in
                    NotificationCenter.default.addObserver(
                        forName: NSWindow.didChangeOcclusionStateNotification, object: window,
                        queue: .main
                    ) { [weak self] _ in
                        MainActor.assumeIsolated { self?.fit() }
                    }
                }
                fit()
            }
        }
    #else
        /// Lets touches through, and is nothing to VoiceOver.
        final class RidgeSurfaceView: UIView {
            private(set) var driver: RidgeSurfaceDriver!

            override class var layerClass: AnyClass { CAMetalLayer.self }

            init(
                program: RidgeProgram, hooks: RidgeHooks,
                failed: @escaping @MainActor (Error, RidgeLoss) -> Void
            ) {
                super.init(frame: .zero)
                guard let layer = layer as? CAMetalLayer else {
                    fatalError("layerClass says what the layer is")
                }
                driver = RidgeSurfaceDriver(
                    layer: layer, program: program, hooks: hooks, failed: failed)
                driver.redraw = { [weak self] in self?.fit() }
                backgroundColor = .clear
                isUserInteractionEnabled = false
                isAccessibilityElement = false
                registerForTraitChanges([UITraitDisplayScale.self]) {
                    (view: RidgeSurfaceView, _: UITraitCollection) in view.fit()
                }
                NotificationCenter.default.addObserver(
                    self, selector: #selector(sceneActivated),
                    name: UIScene.didActivateNotification, object: nil)
            }

            @available(*, unavailable)
            required init?(coder: NSCoder) { fatalError("not made from a nib") }

            func show(_ drawing: RidgeDrawing) { driver.show(drawing, isVisible: isSeen) }

            /// In an app that is not in the background, and scrolled into
            /// view there.
            private var isSeen: Bool {
                guard let window, let scene = window.windowScene,
                    scene.activationState != .background, !window.isHidden
                else { return false }
                return window.bounds.intersects(convert(bounds, to: window))
            }

            private func fit() {
                driver?.fit(
                    bounds.size, scale: max(1, traitCollection.displayScale), isVisible: isSeen)
            }

            @objc private func sceneActivated() { fit() }

            override func layoutSubviews() {
                super.layoutSubviews()
                fit()
            }

            override func didMoveToWindow() {
                super.didMoveToWindow()
                fit()
            }
        }
    #endif

    // MARK: - The shader

    /// Vertices between one point of a line and the next: the two triangles of
    /// an upright strip.
    private let ridgeVerticesPerStep = 6

    /// Times go to the GPU modulo this many seconds, which is much longer than
    /// a history. Its numbers have 24 binary digits, and would grow coarse in
    /// a long call.
    private let ridgeClockTurn = 64.0

    /// What `ridgeShader` and `ridgeTurnedShader` have in common.
    let ridgeShaderParts = """
        #include <metal_stdlib>
        using namespace metal;

        constant int points = \(RidgeGeometry.points);

        struct Frame {
            float4 front;  // left, width, baseline, height of the box
            float4 back;
            float4 view;  // width, height, the scale's floor and top
            float4 style;  // half thickness front and back, strength too
            float4 live;  // half thickness, 1 if sent; fill, lines' brightness
            float4 clock;  // now, seconds, pixels to a point, full strength at
            uint4 lines;  // first slot, how many, slots
        };

        // How far back a line heard at `time` stands: 0 at the front, 1 at
        // the back.
        static float depthOf(float time, constant Frame &frame) {
            float age = frame.clock.x - time;
            // Both times start again from 0 now and then, one before the
            // other. With Reduce Motion a line may also stand a rounding
            // error ahead of now.
            if (age < -0.5 * \(ridgeClockTurn)) age += \(ridgeClockTurn);
            if (age > 0.5 * \(ridgeClockTurn)) age -= \(ridgeClockTurn);
            return saturate(age / frame.clock.y);
        }

        // How much of a pixel lies on the positive side of an edge that is
        // `distance` pixels from its middle. SwiftUI's edges are a little
        // sharper than one pixel wide. 1.25 came closest to them over all the
        // pictures RidgeMetalTests compares.
        static float past(float distance) { return saturate(distance * 1.25 + 0.5); }

        // How much of the pixel at `at` the stretch from `a` to `b` covers.
        // Its ends are round where it meets the next stretch, and cut straight
        // at the ends of the line.
        static float stretch(float2 at, float2 a, float2 b, float halfWidth,
                             bool isFirst, bool isLast) {
            float2 along = b - a;
            float size = length(along);
            if (size < 1e-4) return 0;
            along /= size;
            float2 from = at - a;
            float place = dot(from, along);
            float ends = 1;
            if (isFirst) ends *= past(place);
            if (isLast) ends *= past(size - place);
            float nearest = clamp(place, isFirst ? -1e6 : 0, isLast ? 1e6 : size);
            float distance = length(from - along * nearest);
            return (past(distance + halfWidth) - past(distance - halfWidth)) * ends;
        }

        // From Oklab, a way of writing colours in which halfway looks halfway,
        // to sRGB, with the numbers Björn Ottosson published for it.
        static float3 srgb(float3 lab) {
            float3 lms = float3(
                lab.x + dot(lab.yz, float2(0.3963377774, 0.2158037573)),
                lab.x - dot(lab.yz, float2(0.1055613458, 0.0638541728)),
                lab.x - dot(lab.yz, float2(0.0894841775, 1.2914855480)));
            lms = lms * lms * lms;
            float3 c = saturate(float3(
                dot(lms, float3(4.0767416621, -3.3077115913, 0.2309699292)),
                dot(lms, float3(-1.2684380046, 2.6097574011, -0.3413193965)),
                dot(lms, float3(-0.0041960863, -0.7034186147, 1.7076147010))));
            return select(1.055 * pow(c, 1 / 2.4) - 0.055, c * 12.92, c <= 0.0031308);
        }
        """

    /// How many colours a ready-made gradient has. Two neighbours are so alike
    /// that a straight line between them will do.
    let ridgeRampSize = 256

    /// Compiled when the app runs, not when it is built, so that Xcode,
    /// `swift test` and every platform's build need nothing special for it.
    ///
    /// Each line is one instance, cut into upright strips, one from each of
    /// its points to the next. Every pixel of a strip works out how much of it
    /// the line covers, and how much of it the area under the line, and is
    /// painted by that much. SwiftUI smooths edges the same way. Taking a few
    /// samples in each pixel instead was tried: with four, thin lines came out
    /// visibly rougher than the shapes'.
    ///
    /// The strips of a line do not overlap, so nothing is painted twice.
    ///
    /// Where a finished line stands comes from its age alone, as in
    /// `RidgeGeometry`, `RidgeStyle` and `RidgePalette.visibleFrom`.
    let ridgeShader = """
        \(ridgeShaderParts)

        // SwiftUI mixes the colours of a gradient in Oklab. This is the way
        // there, and `srgb` the way back.
        static float3 oklab(float3 c) {
            c = select(pow((c + 0.055) / 1.055, 2.4), c / 12.92, c <= 0.04045);
            float3 lms = float3(
                dot(c, float3(0.4122214708, 0.5363325363, 0.0514459929)),
                dot(c, float3(0.2119034982, 0.6806995451, 0.1073969566)),
                dot(c, float3(0.0883024619, 0.2817188376, 0.6299787005)));
            lms = pow(lms, 1.0 / 3);
            return float3(
                dot(lms, float3(0.2104542553, 0.7936177850, -0.0040720468)),
                dot(lms, float3(1.9779984951, -2.4285922050, 0.4505937099)),
                dot(lms, float3(0.0259040371, 0.7827717662, -0.8086757660)));
        }

        struct Strip {
            float4 position [[position]];
            // The line from the point before this strip to the one after it.
            // Past the line's ends there is no point, and the end is repeated.
            float2 before [[flat]];
            float2 from [[flat]];
            float2 to [[flat]];
            float2 after [[flat]];
            float2 floor [[flat]];  // baseline, height of the ridge's box
            float2 sides [[flat]];  // left and right end of the ridge
            float halfWidth [[flat]];
            float strength [[flat]];
            uint isTransmit [[flat]];
            float2 fade [[flat]];
        };

        vertex Strip ridgeVertex(uint vertexID [[vertex_id]],
                                  uint instance [[instance_id]],
                                  device const float *ridges [[buffer(0)]],
                                  constant float *live [[buffer(1)]],
                                  constant Frame &frame [[buffer(2)]]) {
            bool isLive = instance == frame.lines.y;
            uint slot = (frame.lines.x + instance) % frame.lines.z;
            device const float *ridge = ridges + slot * uint(points + 2);

            float depth = 0;
            if (!isLive) {
                depth = depthOf(ridge[points], frame);
            }
            float4 box = mix(frame.front, frame.back, depth);
            float halfWidth = isLive ? frame.live.x : mix(frame.style.x, frame.style.y, depth);

            int last = points - 1;
            int step = vertexID / 6;
            uint corner = vertexID % 6;

            Strip out;
            float2 p[4];
            float highest = 0;
            for (int i = 0; i < 4; i++) {
                int n = clamp(step + i - 1, 0, last);
                float level = isLive ? live[n] : ridge[n];
                float up = saturate((level - frame.view.z) / (frame.view.w - frame.view.z));
                highest = max(highest, up);
                p[i] = float2(box.x + box.y * float(n) / float(last), box.z - box.w * up);
            }
            if (highest <= 0) {
                // Flat on the floor, where a line is not drawn. All corners in
                // one place are no strip at all.
                out.position = float4(0, 0, 0, 1);
                return out;
            }

            // Room for half the line and a smoothed edge. The neighbours' ends
            // count too: a steep one leans into this strip.
            float room = halfWidth + 1;
            bool right = corner == 1 || corner == 4 || corner == 5;
            bool low = corner == 2 || corner == 3 || corner == 5;
            float2 at;
            at.x = right ? p[2].x + (step + 1 == last ? room : 0)
                         : p[1].x - (step == 0 ? room : 0);
            at.y = low ? box.z + room
                       : min(min(p[0].y, p[1].y), min(p[2].y, p[3].y)) - room;

            out.position = float4(
                at.x / frame.view.x * 2 - 1, 1 - at.y / frame.view.y * 2, 0, 1);
            out.before = p[0];
            out.from = p[1];
            out.to = p[2];
            out.after = p[3];
            out.floor = box.zw;
            out.sides = float2(box.x, box.x + box.y);
            out.halfWidth = halfWidth;
            out.strength = isLive ? 1 : mix(frame.style.z, frame.style.w, depth);
            out.isTransmit = (isLive ? frame.live.y : ridge[points + 1]) > 0.5;
            float full = frame.clock.w;
            out.fade = float2(min(full, (halfWidth + 0.5 * frame.clock.z) / box.w), full);
            return out;
        }

        fragment float4 ridgeFragment(Strip in [[stage_in]],
                                      constant float4 *colors [[buffer(0)]],
                                      constant Frame &frame [[buffer(2)]],
                                      constant float4 *fills [[buffer(3)]]) {
            float3 panel = colors[0].rgb;
            float3 plane = colors[1].rgb;
            float2 at = in.position.xy;

            // The inside, from the line down to where the ridge stands.
            float2 along = normalize(in.to - in.from);
            float below = (at.y - in.from.y) * along.x - (at.x - in.from.x) * along.y;
            float fill = saturate(past(below) - past(at.y - in.floor.x))
                * past(at.x - in.sides.x) * past(in.sides.y - at.x);

            // The line over it.
            bool isFirst = all(in.before == in.from);
            bool isLast = all(in.after == in.to);
            float line = max3(
                stretch(at, in.from, in.to, in.halfWidth, isFirst, isLast),
                stretch(at, in.before, in.from, in.halfWidth, false, false),
                stretch(at, in.to, in.after, in.halfWidth, false, false));
            float height = (in.floor.x - at.y) / in.floor.y;
            float fade = saturate((height - in.fade.x) / max(in.fade.y - in.fade.x, 1e-6));
            line *= fade;
            fill *= 1 - line;
            // How much of the sound's colour the inside has. Without any it is
            // the floor's, and there is nothing to work out.
            float own = fill > 0 ? frame.live.z * fade : 0;
            if (line <= 0 && own <= 0) return float4(plane, 1) * fill;

            float3 inside = plane;
            if (own > 0) {
                // It does not fade with age, unlike the line.
                constant float4 *ramp = fills + (in.isTransmit ? \(ridgeRampSize) : 0);
                float place = saturate(height) * (\(ridgeRampSize) - 1);
                uint entry = min(uint(place), uint(\(ridgeRampSize) - 2));
                float3 sound = mix(ramp[entry].rgb, ramp[entry + 1].rgb, place - entry);
                inside = mix(plane, sound, own);
                if (line <= 0) return float4(inside, 1) * fill;
            }

            constant float4 *stops = colors + (in.isTransmit ? 10 : 2);
            uint i = 1;
            while (i < 7 && height > stops[i].w) i++;
            float from = stops[i - 1].w;
            float part = saturate((height - from) / max(stops[i].w - from, 1e-6));

            // The fading toward the panel is plain sRGB, as in RidgePalette.
            float3 low = oklab(mix(panel, stops[i - 1].rgb, in.strength));
            float3 high = oklab(mix(panel, stops[i].rgb, in.strength));
            float3 color = srgb(mix(low, high, part)) * frame.live.w;
            return float4(color, 1) * line + float4(inside, 1) * fill;
        }
        """
#endif
