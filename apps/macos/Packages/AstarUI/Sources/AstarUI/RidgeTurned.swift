// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

// The 3D spectrum seen from another angle than the standard one. The frames,
// the lines' store and the colours are RidgeMetal.swift's; this file has what
// a turned view needs besides them.
#if canImport(Metal)
    import Foundation
    import Metal

    /// The compiled shader of the turned view.
    ///
    /// It draws twice. First the sound as a solid body: a surface over all the
    /// lines, closed at the front and at the sides. That fills a depth buffer,
    /// which knows for each spot of the picture how far away the body is
    /// there. Then the lines, each hidden where the body is nearer.
    struct RidgeTurnedProgram {
        /// Samples to a pixel. They smooth the body's edges.
        static let samples = 4
        static let depthFormat = MTLPixelFormat.depth32Float

        let surface: MTLRenderPipelineState
        let lines: MTLRenderPipelineState
        let surfaceDepth: MTLDepthStencilState
        let linesDepth: MTLDepthStencilState
        /// The corners of each triangle, as numbers of the shader's vertices.
        /// The GPU works out a vertex that several triangles share only once,
        /// and the vertices are most of what a quiet graph costs.
        let surfaceCorners: MTLBuffer
        let linesCorners: MTLBuffer

        /// Between the points, and from the outer ones to the extra ones at
        /// the sides.
        private static let cells = RidgeGeometry.points + 1
        private static let steps = RidgeGeometry.points - 1

        /// `source` is a parameter so that tests can break it.
        init(device: MTLDevice, source: String = ridgeTurnedShader) throws {
            let library = try device.makeLibrary(source: source, options: nil)
            func pipeline(_ name: String, isBlended: Bool) throws -> MTLRenderPipelineState {
                guard let vertex = library.makeFunction(name: name + "Vertex"),
                    let fragment = library.makeFunction(name: name + "Fragment")
                else { throw RidgeProgram.Failure.noFunction }
                let descriptor = RidgeProgram.pipeline(vertex, fragment, isBlended: isBlended)
                descriptor.rasterSampleCount = Self.samples
                descriptor.depthAttachmentPixelFormat = Self.depthFormat
                return try device.makeRenderPipelineState(descriptor: descriptor)
            }
            func depth(writes: Bool) throws -> MTLDepthStencilState {
                let descriptor = MTLDepthStencilDescriptor()
                descriptor.depthCompareFunction = .lessEqual
                descriptor.isDepthWriteEnabled = writes
                guard let state = device.makeDepthStencilState(descriptor: descriptor) else {
                    throw RidgeProgram.Failure.noMemory
                }
                return state
            }
            surface = try pipeline("surface", isBlended: false)
            lines = try pipeline("turnedLine", isBlended: true)
            surfaceDepth = try depth(writes: true)
            linesDepth = try depth(writes: false)

            func corners(_ list: [UInt16]) throws -> MTLBuffer {
                guard
                    let buffer = list.withUnsafeBytes({
                        device.makeBuffer(
                            bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
                    })
                else { throw RidgeProgram.Failure.noMemory }
                return buffer
            }
            // Each cell has four vertices of its own.
            surfaceCorners = try corners(
                (0..<Self.cells).flatMap { cell in
                    [0, 1, 2, 2, 1, 3].map { UInt16(cell * 4 + $0) }
                })
            // Each point of a line has two, which both steps beside it use. A
            // triangle takes what does not vary in it from its first vertex,
            // so that has to be one of the point its step starts at.
            linesCorners = try corners(
                (0..<Self.steps).flatMap { step in
                    [0, 1, 2, 1, 3, 2].map { UInt16(step * 2 + $0) }
                })
        }
    }

    /// What one graph's turned frames are drawn into before they are reduced
    /// to one sample a pixel. Nothing in it outlives a frame.
    struct RidgeTurnedTextures {
        let color: MTLTexture
        let depth: MTLTexture

        /// Whether they are only in the GPU's tiles.
        var isInTiles: Bool { color.storageMode == .memoryless }

        /// `needsMemory` gives them memory of their own on every GPU.
        init(device: MTLDevice, width: Int, height: Int, needsMemory: Bool = false) throws {
            func texture(_ format: MTLPixelFormat) throws -> MTLTexture {
                let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: format, width: width, height: height, mipmapped: false)
                descriptor.textureType = .type2DMultisample
                descriptor.sampleCount = RidgeTurnedProgram.samples
                descriptor.usage = .renderTarget
                descriptor.storageMode = needsMemory ? .private : Self.storage(on: device)
                guard let texture = device.makeTexture(descriptor: descriptor) else {
                    throw RidgeProgram.Failure.noMemory
                }
                return texture
            }
            color = try texture(RidgeProgram.pixelFormat)
            depth = try texture(RidgeTurnedProgram.depthFormat)
        }

        /// An Apple GPU draws tile by tile and can keep these in the tile, so
        /// they take no memory at all.
        private static func storage(on device: MTLDevice) -> MTLStorageMode {
            #if targetEnvironment(simulator)
                return .private
            #else
                return device.supportsFamily(.apple1) ? .memoryless : .private
            #endif
        }

        func fits(_ target: MTLTexture) -> Bool {
            color.width == target.width && color.height == target.height
        }

        /// A pass that draws into these and leaves the result in `target`.
        func pass(into target: MTLTexture) -> MTLRenderPassDescriptor {
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = color
            pass.colorAttachments[0].resolveTexture = target
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColor(
                red: 0, green: 0, blue: 0, alpha: 0)
            pass.colorAttachments[0].storeAction = .multisampleResolve
            pass.depthAttachment.texture = depth
            pass.depthAttachment.loadAction = .clear
            pass.depthAttachment.clearDepth = 1
            pass.depthAttachment.storeAction = .dontCare
            return pass
        }
    }

    /// Where the camera puts things, as the shader reads it.
    private struct GPUTurn {
        /// `RidgeProjection.matrix`.
        var matrix: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
        /// The strength of the perspective, the height of the loudest sound,
        /// how much of its own colour the surface has, and how far from the
        /// back edge the oldest line of a full history may stand.
        var look: SIMD4<Float>
        /// How far inside the body's sides a line ends, in steps from one
        /// point to the next, and how much a line's depth changes within its
        /// width, 0 to 1. Then the look: how much of the sound's own colour the
        /// surface is painted with, and what a line's colour is multiplied by.
        var ends: SIMD4<Float>
    }

    /// A ramp's colours as the shader mixes them: in Oklab, where halfway looks
    /// halfway, and already faded toward the panel. To convert them costs more
    /// than all the rest of a pixel, so it is done here, once a frame.
    struct RidgeMixedColors {
        /// Three times the sixteen stops of `RidgePainter`'s colours, eight for
        /// received sound and eight for sent: for a line at the very front, for
        /// one at the very back, and at full strength. The last number of each
        /// is still how far up the scale it sits.
        let stops: [SIMD4<Float>]

        /// `colors` is the panel's, the floor's and the stops. `strengths` is
        /// how much of its own colour a line keeps at the front and the back.
        init(_ colors: [SIMD4<Float>], strengths: SIMD2<Float>) {
            stops = [strengths.x, strengths.y, 1].flatMap { strength in
                colors.dropFirst(2).map { stop in
                    let faded = colors[0] + (stop - colors[0]) * strength
                    return Self.oklab(SIMD4(faded.x, faded.y, faded.z, stop.w))
                }
            }
        }

        /// A stop in Oklab. It stays in its place.
        static func oklab(_ stop: SIMD4<Float>) -> SIMD4<Float> {
            SIMD4(oklab(SIMD3(stop.x, stop.y, stop.z)), stop.w)
        }

        /// The gradient of eight sRGB stops, mixed in Oklab and given back in
        /// sRGB: `ridgeRampSize` colours, evenly spaced from the floor to the top.
        static func ramp(_ stops: [SIMD4<Float>]) -> [SIMD4<Float>] {
            let mixed = stops.map { oklab($0) }
            return (0..<ridgeRampSize).map { step in
                let height = Float(step) / Float(ridgeRampSize - 1)
                let next = mixed.dropFirst().firstIndex { height <= $0.w } ?? mixed.count - 1
                let (low, high) = (mixed[next - 1], mixed[next])
                let part = min(1, max(0, (height - low.w) / max(high.w - low.w, 1e-6)))
                let lab = low + (high - low) * part
                return SIMD4(srgb(SIMD3(lab.x, lab.y, lab.z)), height)
            }
        }

        /// The same as `ridgeShaderParts`'.
        static func srgb(_ lab: SIMD3<Float>) -> SIMD3<Float> {
            var cones = SIMD3(
                lab.x + 0.3963377774 * lab.y + 0.2158037573 * lab.z,
                lab.x - 0.1055613458 * lab.y - 0.0638541728 * lab.z,
                lab.x - 0.0894841775 * lab.y - 1.2914855480 * lab.z)
            cones = cones * cones * cones
            let linear = SIMD3(
                (cones * SIMD3(4.0767416621, -3.3077115913, 0.2309699292)).sum(),
                (cones * SIMD3(-1.2684380046, 2.6097574011, -0.3413193965)).sum(),
                (cones * SIMD3(-0.0041960863, -0.7034186147, 1.7076147010)).sum())
            var rgb = SIMD3<Float>()
            for i in 0..<3 {
                let part = min(1, max(0, linear[i]))
                rgb[i] = part <= 0.0031308 ? part * 12.92 : 1.055 * pow(part, 1 / 2.4) - 0.055
            }
            return rgb
        }

        /// The same as `ridgeShader`'s.
        static func oklab(_ rgb: SIMD3<Float>) -> SIMD3<Float> {
            var linear = SIMD3<Float>()
            for i in 0..<3 {
                linear[i] = rgb[i] <= 0.04045 ? rgb[i] / 12.92 : pow((rgb[i] + 0.055) / 1.055, 2.4)
            }
            let cones = SIMD3(
                cbrt((linear * SIMD3(0.4122214708, 0.5363325363, 0.0514459929)).sum()),
                cbrt((linear * SIMD3(0.2119034982, 0.6806995451, 0.1073969566)).sum()),
                cbrt((linear * SIMD3(0.0883024619, 0.2817188376, 0.6299787005)).sum()))
            return SIMD3(
                (cones * SIMD3(0.2104542553, 0.7936177850, -0.0040720468)).sum(),
                (cones * SIMD3(1.9779984951, -2.4285922050, 0.4505937099)).sum(),
                (cones * SIMD3(0.0259040371, 0.7827717662, -0.8086757660)).sum())
        }
    }

    extension RidgeTurnedProgram {
        /// Draw `count` finished lines and the live one as `camera` sees them.
        /// The buffers are set as for the standard angle. `fullCount` is how
        /// many finished lines a full history has, `emptyBack` how much of the
        /// floor those leave free at the back, and `scale` the pixels to a
        /// point. `colors` and `strengths` are the ones of the standard
        /// angle.
        func draw(
            _ camera: RidgeCamera, look: RidgeLook, count: Int, fullCount: Double,
            emptyBack: Double, scale: CGFloat,
            colors: [SIMD4<Float>], strengths: SIMD2<Double>,
            with encoder: MTLRenderCommandEncoder
        ) {
            let projection = RidgeProjection(camera)
            let matrix = projection.matrix
            // On the way to the map every look gets all of the sound's colour,
            // in the surface and in the lines.
            let own = camera.surfaceColor
            let dark = Double(look.lineBrightness)
            let turn = GPUTurn(
                matrix: (matrix[0], matrix[1], matrix[2], matrix[3]),
                look: SIMD4<Float>(
                    SIMD4(
                        projection.perspective, projection.tall, own,
                        // They come two at a time, and leave one at a time.
                        emptyBack + 2.5 / max(1, fullCount))),
                // A line's end stands in the side wall, where nothing hides it,
                // even where a nearer line hides all the rest. That leaves
                // specks along the wall. A little farther in there are none,
                // and nobody misses the piece. Not turned, there is no wall to
                // see, and the lines end where today's do.
                ends: SIMD4(
                    Float(0.5 * abs(sin(camera.turn * .pi / 180))), Float(camera.lineDepth),
                    max(Float(own), look.fill), Float(dark + (1 - dark) * own)))
            withUnsafeBytes(of: turn) {
                encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 3)
                encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 1)
            }
            // Fading with distance would look like quieter sound on a map.
            let mixed = RidgeMixedColors(
                colors, strengths: SIMD2<Float>(strengths + (1 - strengths) * own))
            mixed.stops.withUnsafeBytes {
                encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 3)
            }

            encoder.setRenderPipelineState(surface)
            encoder.setDepthStencilState(surfaceDepth)
            // Just below a line the body is nearer than the line is, and would
            // hide its lower half. So the body counts as a little farther away,
            // by as much as its depth changes across half a line. A wall that
            // faces the eye is hardly moved by that, so nothing shows through
            // it, however close behind it stands.
            //
            // Where the body is seen almost along its surface that would be a
            // lot, so there is a limit. `row` is the depth from one line to the
            // next seen from 45 degrees. The eye's distance and the angle make
            // the real one smaller lower down: two fifths of it at 0 degrees
            // and half of it at 20, where the limit is about one whole line.
            //
            // From higher up `lineDepth` puts a line's lower half farther away
            // than this makes up for, and the body hides part of it: the lines
            // of an even sound are about half as thick there.
            let row = 1 / projection.depthUnit / max(1, fullCount)
            encoder.setDepthBias(
                0, slopeScale: Float(RidgeStyle.liveWidth * scale / 2 + 1), clamp: Float(row / 2))
            // From the back edge to the oldest line, between the finished
            // lines, the live one and the extra row in front; and between the
            // points and the extra one at each side.
            encoder.drawIndexedPrimitives(
                type: .triangle, indexCount: Self.cells * 6, indexType: .uint16,
                indexBuffer: surfaceCorners, indexBufferOffset: 0, instanceCount: count + 2)

            encoder.setDepthBias(0, slopeScale: 0, clamp: 0)
            encoder.setRenderPipelineState(lines)
            encoder.setDepthStencilState(linesDepth)
            encoder.drawIndexedPrimitives(
                type: .triangle, indexCount: Self.steps * 6, indexType: .uint16,
                indexBuffer: linesCorners, indexBufferOffset: 0, instanceCount: count + 1)
        }
    }

    // MARK: - The shader

    /// Compiled when the app runs, like `ridgeShader`, with which it shares
    /// the smoothing of edges and the mixing of colours.
    ///
    /// How thick a line is, how strong and where it fades follow its age just
    /// as at the standard angle, whatever the camera. Its colour follows the
    /// sound's level, not its height on the picture.
    let ridgeTurnedShader = """
        \(ridgeShaderParts)

        struct Turn {
            float4x4 matrix;  // across, back, height, 1 to clip space
            float4 look;  // perspective, tallest, surface colour, room at the back
            float4 ends;  // how far in the lines end, how upright they are;
                          // the surface's paint, the lines' brightness
        };

        // How much nearer than it is the wall below the live line counts, and
        // the live line twice as much. Finished lines may stand in the very
        // same place, and the wall hides them. Nothing is ever in front of it,
        // so this may be a lot, but not more than 0.075: the nearest depth
        // there is, is about 0.158, the live line takes 0.14 of that, and what
        // comes out below 0 is cut off.
        constant float frontWall = 0.07;

        // One finished line, or the live one, as it stands on the floor.
        struct Line {
            device const float *stored;
            constant float *live;  // null for a finished one
            float depth;  // 0 at the front, 1 at the back
            float place;  // the same on the floor, -0.5 to 0.5
            bool isTransmit;

            float level(int point, constant Frame &frame) const {
                float level = live ? live[point] : stored[point];
                return saturate((level - frame.view.z) / (frame.view.w - frame.view.z));
            }

            float ownDepth(constant Frame &frame) const {
                return live ? 0 : depthOf(stored[points], frame);
            }

            void stand(float at, constant Turn &turn) {
                depth = at;
                // As `RidgeProjection.floorPlace`.
                float q = turn.look.x;
                place = (1 - q / 2) * depth / ((1 + q / 2) - q * depth) - 0.5;
            }
        };

        // It has no place yet: `stand` gives it one.
        static Line lineAt(uint row, device const float *ridges, constant float *live,
                           constant Frame &frame) {
            Line line;
            uint slot = (frame.lines.x + row) % frame.lines.z;
            line.stored = ridges + slot * uint(points + 2);
            bool isLive = row >= frame.lines.y;
            line.live = isLive ? live : nullptr;
            line.isTransmit = (isLive ? frame.live.y : line.stored[points + 1]) > 0.5;
            return line;
        }

        static float4 placed(float along, float place, float level, constant Turn &turn) {
            return turn.matrix * float4(along - 0.5, place, level * turn.look.y, 1);
        }

        // Where a line begins to show, as a level.
        static float fadesFrom(float depth, float halfWidth, constant Frame &frame) {
            float height = mix(frame.front.w, frame.back.w, depth);
            return min(frame.clock.w, (halfWidth + 0.5 * frame.clock.z) / height);
        }

        // The colour of a level, and how much of it there is above the floor.
        // `age` is the line's, 0 to 1, or less than 0 for full strength.
        static float4 colorOf(float level, float fadesFrom, float age, bool isTransmit,
                              constant float4 *mixed, constant Frame &frame) {
            constant float4 *front = mixed + (age < 0 ? 32 : 0) + (isTransmit ? 8 : 0);
            constant float4 *back = front + (age < 0 ? 0 : 16);
            uint i = 1;
            while (i < 7 && level > front[i].w) i++;
            float from = front[i - 1].w;
            float part = saturate((level - from) / max(front[i].w - from, 1e-6));
            float3 color = mix(mix(front[i - 1].rgb, front[i].rgb, part),
                               mix(back[i - 1].rgb, back[i].rgb, part), saturate(age));
            float full = frame.clock.w;
            return float4(srgb(color),
                          saturate((level - fadesFrom) / max(full - fadesFrom, 1e-6)));
        }

        // MARK: The body

        struct Skin {
            float4 position [[position]];
            float level;
            float fadesFrom;
            // How far from the older line of the cell to the newer one, 0 to 1,
            // and whether each of the two was sent.
            float across;
            bool isOlderSent [[flat]];
            bool isNewerSent [[flat]];
        };

        // A cell of the surface: from line `row - 1` to the next newer one, and
        // from one point to the next. Beyond the points at each side, and
        // beyond the live line, the same places come again on the floor.
        //
        // Row 0 is behind the oldest line. When the history is full, that line
        // leaves a little of the floor free at the back edge, more or less of
        // it from frame to frame. The body goes on to the edge, as loud as the
        // line is. It does so as far as it has the sound's colour: without that
        // it would be a dark fringe over the oldest line. That goes by the map's
        // colour, not by a look's fill: seen from the side, a filled body hides
        // the free floor behind it, and ends at the oldest line as at the
        // standard angle.
        vertex Skin surfaceVertex(uint vertexID [[vertex_id]],
                                  uint row [[instance_id]],
                                  device const float *ridges [[buffer(0)]],
                                  constant float *live [[buffer(1)]],
                                  constant Frame &frame [[buffer(2)]],
                                  constant Turn &turn [[buffer(3)]]) {
            int cell = vertexID / 4;
            uint corner = vertexID % 4;

            Line lines[2] = {
                lineAt(max(row, 1u) - 1, ridges, live, frame), lineAt(row, ridges, live, frame)
            };
            bool isFrontWall = row == frame.lines.y + 1;
            bool isBack = row == 0;
            float levels[2][2];
            float highest = 0;
            for (int r = 0; r < 2; r++) {
                for (int c = 0; c < 2; c++) {
                    int point = cell + c - 1;
                    bool isEdge = point < 0 || point >= points || (r == 1 && isFrontWall);
                    levels[r][c] = isEdge ? 0 : lines[r].level(point, frame);
                    highest = max(highest, levels[r][c]);
                }
            }

            // Of the two ways to cut the cell into triangles, the one whose
            // cut is lower: the other could rise above both lines and hide
            // what can be seen over them.
            bool isOther = levels[0][0] + levels[1][1] < levels[0][1] + levels[1][0];
            // The cut runs from corner 1 to corner 2.
            bool right = (corner % 2 == 1) != isOther;
            bool newer = corner >= 2;

            // Up to four cells meet in one place. Each has to come to exactly
            // the same numbers for it, or there are pinholes between them, so
            // from here on nothing depends on which corner of its cell it is.
            Line line = lines[newer];
            float depth = line.ownDepth(frame);
            bool isFull = 1 - depth <= turn.look.w && turn.look.z > 0;

            Skin out;
            if (highest <= 0 || (isBack && !isFull)) {
                // Silence: the floor itself, which is drawn elsewhere.
                out.position = float4(0, 0, 0, 1);
                return out;
            }

            if (isBack && !newer) depth = mix(depth, 1, turn.look.z);
            line.stand(depth, turn);
            int point = clamp(cell + int(right) - 1, 0, points - 1);
            out.level = levels[newer][right] > 0 ? line.level(point, frame) : 0;
            out.position = placed(float(point) / float(points - 1), line.place, out.level, turn);
            if (isFrontWall) out.position.z -= frontWall * out.position.w;
            out.fadesFrom = fadesFrom(
                line.depth, mix(frame.style.x, frame.style.y, line.depth), frame);
            out.across = newer ? 1 : 0;
            out.isOlderSent = lines[0].isTransmit;
            out.isNewerSent = lines[1].isTransmit;
            return out;
        }

        fragment float4 surfaceFragment(Skin in [[stage_in]],
                                        constant float4 *colors [[buffer(0)]],
                                        constant Turn &turn [[buffer(1)]],
                                        constant Frame &frame [[buffer(2)]],
                                        constant float4 *mixed [[buffer(3)]]) {
            float3 plane = colors[1].rgb;
            float own = turn.ends.z;
            if (own <= 0) return float4(plane, 1);
            // Each place has the colour of one of its cell's lines, not a blend.
            // On the map that is the newer one. Seen from the side, what shows
            // between the two is what stands behind the newer one: the older
            // one, as at the standard angle. On the way from one to the other
            // the border slides over the cell, from the newer line to the older.
            // It gets there when the map's colour is as strong as the fill, so
            // Outlines, with no fill of its own, always has the newer one's.
            float map = turn.look.z;
            bool isNewer = map > 0 && (map >= own || in.across * own > own - map);
            float4 color = colorOf(in.level, in.fadesFrom, -1,
                                   isNewer ? in.isNewerSent : in.isOlderSent, mixed, frame);
            return float4(mix(plane, color.rgb, own * color.a), 1);
        }

        // MARK: The lines

        struct TurnedStrip {
            float4 position [[position]];
            // As in ridgeShader: the points before, at both ends of and after
            // this strip, in pixels, and the level at each.
            float2 before [[flat]];
            float2 from [[flat]];
            float2 to [[flat]];
            float2 after [[flat]];
            float4 levels [[flat]];
            float4 depths [[flat]];
            float halfWidth [[flat]];
            float2 slope [[flat]];
            float age [[flat]];
            float fadesFrom [[flat]];
            bool isTransmit [[flat]];
        };

        // How far a pixel's own middle may be from the line's and still get some
        // of the line, and from there to its farthest sample.
        static float roomOf(float halfWidth) { return halfWidth + 0.4 + 0.4; }

        // How the depth changes from a pixel to the next one to the right and
        // the next one down, on a wall that stands on the floor where the line
        // does. The sound falls so steeply that the body around a line is much
        // like that wall. Seen from high up it gets a lot deeper within the
        // line's width, and with one depth for all of it a line right behind
        // the body would show through.
        //
        // `RidgeCamera.lineDepth` says how much of that counts.
        static float2 slopeOf(Line line, constant Frame &frame, constant Turn &turn) {
            float upright = turn.ends.y;
            // Nothing is in front of the live line.
            if (line.live || upright <= 0) return 0;
            float4 a = placed(0, line.place, 0, turn);
            float4 b = placed(1, line.place, 0, turn);
            float3 along = b.xyz / b.w - a.xyz / a.w;
            float down = turn.matrix[2].z / turn.matrix[2].y;
            float right = (along.z - along.y * down) / along.x;
            return upright * float2(right, -down) * 2 / frame.view.xy;
        }

        // One of the two ends of the upright edge at a point. The step from the
        // point to the next one is painted between this edge and that point's.
        vertex TurnedStrip turnedLineVertex(uint vertexID [[vertex_id]],
                                            uint row [[instance_id]],
                                            device const float *ridges [[buffer(0)]],
                                            constant float *live [[buffer(1)]],
                                            constant Frame &frame [[buffer(2)]],
                                            constant Turn &turn [[buffer(3)]]) {
            Line line = lineAt(row, ridges, live, frame);
            line.stand(line.ownDepth(frame), turn);
            int last = points - 1;
            int point = vertexID / 2;
            bool low = vertexID % 2 == 1;

            // The point, with two before it and two after it.
            float2 p[5];
            float levels[5];
            float depths[5];
            float nearest = 1;
            for (int i = 0; i < 5; i++) {
                int n = clamp(point + i - 2, 0, last);
                float along = n;
                levels[i] = line.level(n, frame);
                if (n == 0 || n == last) {
                    float in = turn.ends.x;
                    levels[i] = mix(levels[i], line.level(n == 0 ? 1 : last - 1, frame), in);
                    along += n == 0 ? in : -in;
                }
                float4 at = placed(along / float(last), line.place, levels[i], turn);
                p[i] = (float2(at.x, -at.y) / at.w + 1) / 2 * frame.view.xy;
                depths[i] = at.z / at.w - (line.live ? 2 * frontWall : 0);
                nearest = min(nearest, depths[i]);
            }

            TurnedStrip out;
            if (max(max(max(levels[0], levels[1]), max(levels[2], levels[3])), levels[4]) <= 0) {
                // Silence on both sides. Without a height the edge leaves
                // nothing of the steps, or a triangle that paints nothing.
                low = false;
            }

            out.halfWidth =
                line.live ? frame.live.x : mix(frame.style.x, frame.style.y, line.depth);
            out.slope = slopeOf(line, frame, turn);
            float room = roomOf(out.halfWidth);
            // The steeper a step, the farther up and down from the point that
            // reaches.
            float2 before = p[2] - p[1];
            float2 after = p[3] - p[2];
            float steepest = max(point > 0 ? length(before) / max(before.x, 1e-3) : 1,
                                 point < last ? length(after) / max(after.x, 1e-3) : 1);
            float2 at = p[2];
            float beyond = (point == last ? room : 0) - (point == 0 ? room : 0);
            at.x += beyond;
            at.y += (low ? room : -room) * steepest;
            // Past the line's ends the edge follows the last step.
            if (point == 0) at.y += beyond * after.y / max(after.x, 1e-3);
            if (point == last) at.y += beyond * before.y / max(before.x, 1e-3);
            // The nearest that any place on either step is, so that the GPU
            // can leave out hidden pixels before it works on them.
            out.position = float4(at.x / frame.view.x * 2 - 1, 1 - at.y / frame.view.y * 2,
                                  nearest - room * length(out.slope) - 1e-6, 1);
            out.before = p[1];
            out.from = p[2];
            out.to = p[3];
            out.after = p[4];
            out.levels = float4(levels[1], levels[2], levels[3], levels[4]);
            out.depths = float4(depths[1], depths[2], depths[3], depths[4]);
            out.age = line.live ? -1 : line.depth;
            out.fadesFrom = fadesFrom(line.depth, out.halfWidth, frame);
            out.isTransmit = line.isTransmit;
            return out;
        }

        struct Shown {
            float4 color [[color(0)]];
            // That of the line's middle, where it is nearest to the pixel, and
            // from there as `slopeOf` says. The line is flat on the picture, and
            // has no depth of its own. It is never nearer than the strip.
            float depth [[depth(greater)]];
        };

        // How far along from `a` to `b` the place nearest to `at` is, 0 to 1.
        static float partOf(float2 at, float2 a, float2 b) {
            float2 along = b - a;
            return saturate(dot(at - a, along) / max(dot(along, along), 1e-8));
        }

        fragment Shown turnedLineFragment(TurnedStrip in [[stage_in]],
                                          constant Turn &turn [[buffer(1)]],
                                          constant Frame &frame [[buffer(2)]],
                                          constant float4 *mixed [[buffer(3)]]) {
            float2 at = in.position.xy;
            bool isFirst = all(in.before == in.from);
            bool isLast = all(in.after == in.to);
            float cover = stretch(at, in.from, in.to, in.halfWidth, isFirst, isLast);
            // The level and the depth at that place.
            float part = partOf(at, in.from, in.to);
            float2 there = mix(float2(in.levels.y, in.depths.y), float2(in.levels.z, in.depths.z),
                               part);
            float2 middle = mix(in.from, in.to, part);
            float before = stretch(at, in.before, in.from, in.halfWidth, false, false);
            if (before > cover) {
                cover = before;
                part = partOf(at, in.before, in.from);
                there = mix(float2(in.levels.x, in.depths.x), float2(in.levels.y, in.depths.y),
                            part);
                middle = mix(in.before, in.from, part);
            }
            float after = stretch(at, in.to, in.after, in.halfWidth, false, false);
            if (after > cover) {
                cover = after;
                part = partOf(at, in.to, in.after);
                there = mix(float2(in.levels.z, in.depths.z), float2(in.levels.w, in.depths.w),
                            part);
                middle = mix(in.to, in.after, part);
            }
            if (cover <= 0 || there.x <= in.fadesFrom) return { float4(0), 1 };
            float4 color = colorOf(
                there.x, in.fadesFrom, in.age, in.isTransmit, mixed, frame);
            color.rgb *= turn.ends.w;
            // A sharp bend's nearest place can be farther off than the line is
            // wide. Nothing much of the line is seen there.
            float2 off = at - middle;
            off *= min(1.0, roomOf(in.halfWidth) / max(length(off), 1e-6));
            return { float4(color.rgb, 1) * (cover * color.a), there.y + dot(off, in.slope) };
        }
        """
#endif
