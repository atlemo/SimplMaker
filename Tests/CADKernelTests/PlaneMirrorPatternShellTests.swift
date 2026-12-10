// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Testing
import simd
@testable import CADKernel

/// Construction planes, mirror, patterns and shell.
@Suite struct PlaneMirrorPatternShellTests {
    /// A 20 × 10 × 5 block from x = 10 to 30, y = 0 to 10, as an extruded rectangle.
    private func block(on plane: PlaneRef = .xy, extra: [Feature] = []) throws -> CADDocument {
        var s = Sketch()
        s.addRectangle(10, 0, 30, 10)
        var d = CADDocument()
        d.features = [Feature(id: "sk", name: "Sketch1", .sketch(SketchFeature(plane: plane, sketch: s)))]
        d.features.append(Feature(id: "e", name: "Extrude1", .extrude(ExtrudeFeature(sketch: "sk",
            profiles: [ProfileRef(curves: [], hintU: 20, hintV: 5)], extent: .distance("5 mm")))))
        d.features += extra
        return d
    }

    private func run(_ d: CADDocument) throws -> RegenResult {
        let r = Regenerator.regenerate(d)
        #expect(r.errors.isEmpty, "\(r.errors)")
        return r
    }

    @Test func offsetAndTiltedPlanes() throws {
        var r = RegenResult()
        let up = try Regenerator.plane(PlaneFeature(base: .xy, offset: "10 mm"), r)
        #expect(simd_length(up.origin - SIMD3(0, 0, 10)) < 1e-9 && simd_length(up.normal - SIMD3(0, 0, 1)) < 1e-9)
        let tilted = try Regenerator.plane(PlaneFeature(base: .xy, offset: "0 mm", angle: "90 deg", axis: .horizontal), r)
        #expect(simd_length(tilted.normal - SIMD3(0, -1, 0)) < 1e-9, "\(tilted.normal)")
        r.planes["p"] = up
        let resolved = try Regenerator.resolvePlane(.plane("p"), r)
        #expect(resolved == up)

        // A sketch on the plane builds up there.
        var d = try block(on: .plane("p"))
        d.features.insert(Feature(id: "p", name: "Plane1", .plane(PlaneFeature(base: .xy, offset: "10 mm"))), at: 0)
        let built = try run(d)
        let box = try #require(built.body("e")?.bounds)
        #expect(abs(box.min.z - 10) < 1e-6 && abs(box.max.z - 15) < 1e-6)
    }

    @Test func mirrorJoinsACopyAcrossThePlane() throws {
        let d = try block(extra: [Feature(id: "m", name: "Mirror1", .mirror(MirrorFeature(bodies: ["e"], plane: .yz)))])
        let mirrored = try run(d)
        let body = try #require(mirrored.body("e"))
        #expect(abs(body.volume - 2 * 1000) < 1e-6)
        let box = try #require(body.bounds)
        #expect(abs(box.min.x + 30) < 1e-6 && abs(box.max.x - 30) < 1e-6)
    }

    @Test func mirrorAlongAnAxisUsesThePlaneThroughItSquareToTheFloor() throws {
        // The block runs x 10…30, y 0…10, z 0…5.
        let x = try run(try block(extra: [Feature(id: "m", name: "Mirror1", .mirror(MirrorFeature(bodies: ["e"], line: .x)))]))
        let bx = try #require(x.body("e"))
        #expect(abs(bx.volume - 2000) < 1e-6, "mirrored across the XZ plane, the copy meets the block along y = 0")
        let boxX = try #require(bx.bounds)
        #expect(abs(boxX.min.y + 10) < 1e-6 && abs(boxX.max.y - 10) < 1e-6 && abs(boxX.min.x - 10) < 1e-6)

        for axis in [PatternAxis.y, .z] {
            let r = try run(try block(extra: [Feature(id: "m", name: "Mirror1", .mirror(MirrorFeature(bodies: ["e"], line: axis)))]))
            let box = try #require(r.body("e")?.bounds)
            #expect(abs(box.min.x + 30) < 1e-6 && abs(box.max.x - 30) < 1e-6, "left and right swap, as with the YZ plane")
        }
        let frame = try Regenerator.mirrorPlane(along: .x, RegenResult())
        #expect(abs(abs(frame.normal.y) - 1) < 1e-9 && simd_length(frame.origin) < 1e-9)
    }

    @Test func mirrorAlongAStraightEdgeMakesATrueMirrorImage() throws {
        var doc = try block()  // (its curve ids are made afresh each time, so the edge name belongs to this document)
        let base = try run(doc)
        let body = try #require(base.body("e"))
        let edge = try #require(try body.faceEdges("e.start").first { (try? body.edgeLine($0).direction).map { abs($0.x) > 0.99 } == true })
        let ref = EdgeRef(body: "e", edge: edge)
        doc.features.append(Feature(id: "m", name: "Mirror1", .mirror(MirrorFeature(bodies: ["e"], line: .edge(ref)))))
        let along = try run(doc)
        let result = try #require(along.body("e"))
        #expect(abs(result.volume - 2000) < 1e-6, "the copy lies against the block, in the plane through the edge")
        let plane = try Regenerator.mirrorPlane(along: .edge(ref), base)
        let direction = try body.edgeLine(edge).direction
        #expect(abs(simd_dot(plane.normal, simd_normalize(direction))) < 1e-9, "the edge lies in the mirror plane")
        // Square to the face the edge borders: the plane's normal lies in that face's plane.
        let faceNormals = try body.edgeFaces(edge).compactMap { try? body.faceFrame($0).normal }
        #expect(faceNormals.contains { abs(simd_dot($0, plane.normal)) < 1e-9 })
    }

    @Test func mirrorAlongAnEdgeKeepsWorkingWhenSavedAndReloaded() throws {
        let m = MirrorFeature(bodies: ["e"], line: .edge(EdgeRef(body: "e", edge: "a|b")))
        let back = try JSONDecoder().decode(MirrorFeature.self, from: JSONEncoder().encode(m))
        #expect(back == m)
        let plain = MirrorFeature(bodies: ["e"], plane: .yz)
        let text = String(decoding: try JSONEncoder().encode(plain), as: UTF8.self)
        #expect(!text.contains("line"), "a mirror across a plane is saved as before")
        #expect(try JSONDecoder().decode(MirrorFeature.self, from: Data(text.utf8)) == plain, "and an older file has no line")
    }

    /// A 2 × 2 slot cut right through the block, then repeated by a feature pattern.
    private func slotted(_ pattern: PatternFeature?) throws -> CADDocument {
        var s = Sketch()
        s.addRectangle(12, 2, 14, 4)
        var d = try block()
        d.features.append(Feature(id: "sk2", name: "Sketch2", .sketch(SketchFeature(plane: .xy, sketch: s))))
        d.features.append(Feature(id: "slot", name: "Slot", .extrude(ExtrudeFeature(sketch: "sk2",
            profiles: [ProfileRef(curves: [], hintU: 13, hintV: 3)], extent: .distance("5 mm"), operation: .cut, target: "e"))))
        if let pattern { d.features.append(Feature(id: "fp", name: "Pattern1", .pattern(pattern))) }
        return d
    }

    @Test func featurePatternRepeatsACut() throws {
        let one = try #require(try run(try slotted(nil)).body("e"))
        #expect(abs(one.volume - 980) < 1e-6, "\(one.volume)")

        let row = try run(try slotted(PatternFeature(kind: .linear, bodies: [], axis: .x, count: "3", spacing: "6 mm", features: ["slot"])))
        #expect(abs(try #require(row.body("e")).volume - 940) < 1e-6, "three slots, not three blocks")
        #expect(row.bodies.count == 1)

        // Round the origin: the copies leave the block, so the cut is only where the turned slot meets it.
        let turned = try run(try slotted(PatternFeature(kind: .circular, bodies: [], axis: .z, count: "2", spacing: "180 deg", features: ["slot"])))
        #expect(abs(try #require(turned.body("e")).volume - 980) < 1e-6, "the half-turned slot lies outside the block, so it removes nothing")
    }

    @Test func aFlatFaceIsAnAxisThroughItsMiddle() throws {
        let base = try run(try slotted(nil))
        let body = try #require(base.body("e"))
        let top = try #require(try ["e.end", "e.start"].first { (try? body.faceFrame($0).normal.z).map { abs($0) > 0.99 } == true })
        // The block spans x 10…30, y 0…10, so a vertical line through the middle of its top turns the slot (13, 3) to (27, 7).
        let turned = try run(try slotted(PatternFeature(kind: .circular, bodies: [], axis: .cylinder(FaceRef(body: "e", face: top)),
                                                        count: "2", spacing: "180 deg", features: ["slot"])))
        #expect(abs(try #require(turned.body("e")).volume - 960) < 1e-6, "the turned slot lands in the block, a second one cut")
    }

    @Test func featurePatternRefusesWhatMakesABody() throws {
        let r = Regenerator.regenerate(try block(extra: [Feature(id: "fp", name: "Pattern1", .pattern(PatternFeature(
            kind: .linear, bodies: [], axis: .x, count: "3", spacing: "6 mm", features: ["e"])))]))
        #expect(r.errors["fp"] != nil)
        let old = PatternFeature(kind: .linear, bodies: ["e"], axis: .y, count: "3", spacing: "15 mm")
        let text = String(decoding: try JSONEncoder().encode(old), as: UTF8.self)
        #expect(!text.contains("features"), "a body pattern is saved as before")
    }

    @Test func linearCircularAndEdgePatterns() throws {
        let linear = try block(extra: [Feature(id: "p", name: "Pattern1", .pattern(PatternFeature(
            kind: .linear, bodies: ["e"], axis: .y, count: "3", spacing: "15 mm")))])
        let lr = try run(linear)
        let l = try #require(lr.body("e"))
        #expect(abs(l.volume - 3000) < 1e-6 && abs((l.bounds?.max.y ?? 0) - 40) < 1e-6)

        let circular = try block(extra: [Feature(id: "c", name: "Pattern2", .pattern(PatternFeature(
            kind: .circular, bodies: ["e"], axis: .z, count: "4")))])
        let cr = try run(circular)
        let c = try #require(cr.body("e"))
        #expect(abs(c.volume - 4000) < 1e-6, "four copies a quarter turn apart, not touching")

        // Along a straight edge of the block (its long bottom edge runs along X), as a new body.
        var along = try block()
        let base = try run(along)
        let body = try #require(base.body("e"))
        let startEdges = try body.faceEdges("e.start")
        let edge = try #require(startEdges.first { (try? body.edgeLine($0).direction).map { abs($0.x) > 0.99 } == true })
        along.features.append(Feature(id: "q", name: "Pattern3", .pattern(PatternFeature(
            kind: .linear, bodies: ["e"], axis: .edge(EdgeRef(body: "e", edge: edge)), count: "2", spacing: "30 mm", operation: .newBody))))
        let r = try run(along)
        let copy = try #require(r.body("q"))
        #expect(r.bodies.count == 2 && abs(copy.volume - 1000) < 1e-6)
    }

    @Test func shellHollowsTheBlock() throws {
        let d = try block(extra: [Feature(id: "s", name: "Shell1", .shell(ShellFeature(
            body: "e", faces: [FaceRef(body: "e", face: "e.end")], thickness: "1 mm")))])
        let shelled = try run(d)
        let body = try #require(shelled.body("e"))
        #expect(abs(body.volume - (1000 - 18 * 8 * 4)) < 1e-3, "walls 1 mm thick, open at the top: \(body.volume)")
        var bad = d
        if case .shell(var s) = bad.features[2].kind { s.thickness = "6 mm"; bad.features[2].kind = .shell(s) }
        let badResult = Regenerator.regenerate(bad)
        #expect(badResult.errors["s"] != nil, "walls thicker than the block can't be built: \(badResult.body("e")?.volume ?? -1)")
    }

    /// A 2 × 2 × 2 cube standing on the floor with its middle at (0, 0), and a path sketch with the curves `draw` adds.
    private func cubeAndPath(_ draw: (inout Sketch) -> [EntityID]) -> (doc: CADDocument, curves: [EntityID]) {
        var cube = Sketch()
        cube.addRectangle(-1, -1, 1, 1)
        var path = Sketch()
        let curves = draw(&path)
        var d = CADDocument()
        d.features = [Feature(id: "sk", name: "Sketch1", .sketch(SketchFeature(plane: .xy, sketch: cube))),
                      Feature(id: "e", name: "Extrude1", .extrude(ExtrudeFeature(sketch: "sk",
                          profiles: [ProfileRef(curves: [], hintU: 0, hintV: 0)], extent: .distance("2 mm")))),
                      Feature(id: "path", name: "Path", .sketch(SketchFeature(plane: .xy, sketch: path)))]
        return (d, curves)
    }

    private func lineAndCube() -> (doc: CADDocument, curves: [EntityID]) {
        cubeAndPath { s in
            let a = s.addPoint(0, 0), corner = s.addPoint(20, 0), b = s.addPoint(20, 20)
            return [s.addLine(a, corner), s.addLine(corner, b)]
        }
    }

    private func patterned(_ doc: CADDocument, _ source: PatternPath.Source, count: String, spacing: String? = nil,
                           spread: Bool = true, turns: Bool = true) -> RegenResult {
        var d = doc
        d.features.append(Feature(id: "p", name: "Pattern1", .pattern(PatternFeature(
            kind: .linear, bodies: ["e"], count: count, spacing: spacing, operation: .newBody,
            along: PatternPath(source, spread: spread, turns: turns)))))
        return Regenerator.regenerate(d)
    }

    @Test func aPatternFollowsAnOpenPathFromWhereTheOriginalStands() throws {
        let (doc, curves) = lineAndCube()
        let r = patterned(doc, .curves(CurveRef(sketch: "path", curves: curves)), count: "3")
        #expect(r.errors.isEmpty, "\(r.errors)")
        let box = try #require(r.body("p")?.bounds)
        // Spread over 40 mm: the corner (20, 0) and the far end (20, 20).
        #expect(abs(box.min.x - 19) < 1e-6 && abs(box.max.y - 21) < 1e-6 && abs(box.min.y + 1) < 1e-6, "\(box)")
        #expect(abs(try #require(r.body("p")).volume - 16) < 1e-6)

        let spaced = patterned(doc, .curves(CurveRef(sketch: "path", curves: curves)), count: "3", spacing: "5 mm", spread: false)
        let near = try #require(spaced.body("p")?.bounds)
        #expect(abs(near.min.x - 4) < 1e-6 && abs(near.max.x - 11) < 1e-6 && abs(near.max.y - 1) < 1e-6, "\(near)")

        // Drawn the other way round, it still runs away from the original.
        let (back, line) = cubeAndPath { s in
            let a = s.addPoint(30, 0), b = s.addPoint(0, 0)
            return [s.addLine(a, b)]
        }
        let reversed = patterned(back, .curves(CurveRef(sketch: "path", curves: line)), count: "4")
        let end = try #require(reversed.body("p")?.bounds)
        #expect(abs(end.min.x - 9) < 1e-6 && abs(end.max.x - 31) < 1e-6, "\(end)")

        let tooFar = patterned(doc, .curves(CurveRef(sketch: "path", curves: curves)), count: "10", spacing: "5 mm", spread: false)
        #expect(tooFar.errors["p"]?.contains("don't fit") == true, "\(tooFar.errors)")
    }

    @Test func aPatternGoesRoundAClosedPathAndTurnsWithIt() throws {
        // The cube stands at the circle's rightmost point, 1 mm wide across the path and 3 along it after a stretch.
        var bar = Sketch()
        bar.addRectangle(9, -0.5, 11, 0.5)
        var path = Sketch()
        let centre = path.addPoint(0, 0)
        let circle = path.addCircle(center: centre, radius: 10)
        var d = CADDocument()
        d.features = [Feature(id: "sk", name: "Sketch1", .sketch(SketchFeature(plane: .xy, sketch: bar))),
                      Feature(id: "e", name: "Extrude1", .extrude(ExtrudeFeature(sketch: "sk",
                          profiles: [ProfileRef(curves: [], hintU: 10, hintV: 0)], extent: .distance("2 mm")))),
                      Feature(id: "path", name: "Path", .sketch(SketchFeature(plane: .xy, sketch: path)))]
        let source = PatternPath.Source.curves(CurveRef(sketch: "path", curves: [circle]))
        let turned = patterned(d, source, count: "4")
        #expect(turned.errors.isEmpty, "\(turned.errors)")
        let ring = try #require(turned.body("p")?.bounds)
        // Copies at the top, left and bottom, the 2 mm side pointing outwards each time.
        #expect(abs(ring.max.y - 11) < 1e-4 && abs(ring.min.y + 11) < 1e-4 && abs(ring.min.x + 11) < 1e-4, "\(ring)")

        let kept = patterned(d, source, count: "4", turns: false)
        let straight = try #require(kept.body("p")?.bounds)
        #expect(abs(straight.max.y - 10.5) < 1e-4 && abs(straight.min.x + 11) < 1e-4, "\(straight)")
    }

    @Test func aPatternCanFollowABodyEdgeAndRepeatACutAlongAPath() throws {
        var doc = try slotted(nil)
        // The block's curve ids are made afresh each time, so the edge is looked up in this document.
        let own = try #require(try run(doc).body("e"))
        let ownEdge = try #require(try own.faceEdges("e.start").first { (try? own.edgeLine($0).direction).map { abs($0.x) > 0.99 } == true })
        doc.features.append(Feature(id: "fp", name: "Pattern1", .pattern(PatternFeature(
            kind: .linear, bodies: [], count: "3", spacing: "6 mm", features: ["slot"],
            along: PatternPath(.edge(EdgeRef(body: "e", edge: ownEdge)), spread: false)))))
        let row = try run(doc)
        #expect(abs(try #require(row.body("e")).volume - 940) < 1e-6, "three slots, 6 mm apart along the edge")
        #expect(try #require(doc.features.last).references.contains("e"))
    }

    @Test func aPatternFollowsACurvedEdge() throws {
        // A plate whose far side is a curve from (0, 20) to (40, 20), and a small cube standing at its start.
        var plate = Sketch()
        let a = plate.addPoint(0, 0), b = plate.addPoint(40, 0), c = plate.addPoint(40, 20), d = plate.addPoint(0, 20)
        _ = [plate.addLine(a, b), plate.addLine(b, c), plate.addLine(d, a)]
        let h1 = plate.addPoint(30, 35), h2 = plate.addPoint(10, 25)
        _ = plate.addBezier(start: c, control1: h1, control2: h2, end: d)
        var doc = try cubeAndPath { _ in [] }.doc
        doc.features.removeLast()  // the path sketch is not needed
        doc.features += [
            Feature(id: "plate", name: "Plate", .sketch(SketchFeature(plane: .xy, sketch: plate))),
            Feature(id: "pe", name: "Extrude2", .extrude(ExtrudeFeature(sketch: "plate",
                profiles: [ProfileRef(curves: [], hintU: 20, hintV: 10)], extent: .distance("1 mm")))),
        ]
        let built = try run(doc)
        let body = try #require(built.body("pe"))
        let curved = try #require(try body.faceEdges("pe.start").first {
            (try? body.edgeLine($0)) == nil
        })
        let r = patterned(doc, .edge(EdgeRef(body: "pe", edge: curved)), count: "3", turns: false)
        #expect(r.errors.isEmpty, "\(r.errors)")
        let copies = try #require(r.body("p"))
        #expect(abs(copies.volume - 16) < 1e-6)
        // The cube stands at (0, 0), nearest the curve's end at (0, 20): the last copy is moved from there to (40, 20),
        // the other end, so it lands at (40, 0).
        let box = try #require(copies.bounds)
        #expect(abs(box.max.x - 41) < 1e-3 && box.max.y > 3, "\(box)")
    }

    @Test func aPatternAlongAPathIsSavedAndOldPatternsStayAsTheyWere() throws {
        let along = PatternFeature(kind: .linear, bodies: ["e"], along: PatternPath(.curves(CurveRef(sketch: "s", curves: ["c"]))))
        #expect(try JSONDecoder().decode(PatternFeature.self, from: JSONEncoder().encode(along)) == along)
        let plain = String(decoding: try JSONEncoder().encode(PatternFeature(kind: .linear, bodies: ["e"])), as: UTF8.self)
        #expect(!plain.contains("along"))
        #expect(Feature(id: "p", name: "Pattern1", .pattern(along)).references.contains("s"))
    }
}

/// Extrudes that go through everything, or up to a face.
@Suite struct ExtentTests {
    /// A 40 × 40 × 10 block, and a 10 × 10 square sketched in the middle of its top face.
    private func doc(_ extent: ExtrudeExtent, flipped: Bool = false, operation: BodyOperation = .cut) -> CADDocument {
        var d = CADDocument()
        d.features = [Feature(id: "b", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "0 mm", v: "0 mm",
                                                                                width: "40", length: "40", height: "10")))]
        var s = Sketch()
        s.addRectangle(15, 15, 25, 25)  // the top face's sketch plane starts at the box's corner
        d.features.append(Feature(id: "sk", name: "Sketch1", .sketch(SketchFeature(plane: .face(FaceRef(body: "b", face: "b.top")), sketch: s))))
        d.features.append(Feature(id: "e", name: "Extrude1", .extrude(ExtrudeFeature(sketch: "sk",
            profiles: [ProfileRef(curves: [], hintU: 20, hintV: 20)], extent: extent, flipped: flipped, operation: operation))))
        return d
    }

    @Test func throughAllCutsAHole() throws {
        let r = Regenerator.regenerate(doc(.throughAll, flipped: true))
        #expect(r.errors.isEmpty, "\(r.errors)")
        #expect(abs((try #require(r.body("b")).volume) - (16000 - 1000)) < 1e-6, "a 10 × 10 hole all the way down")
        #expect(Regenerator.regenerate(doc(.throughAll)).errors["e"]?.contains("flip") == true, "upward, nothing to go through")
    }

    @Test func upToAFace() throws {
        // From the top face down to the bottom face: the same hole, found from the face.
        let r = Regenerator.regenerate(doc(.toFace(FaceRef(body: "b", face: "b.bottom")), flipped: true))
        #expect(r.errors.isEmpty, "\(r.errors)")
        #expect(abs((try #require(r.body("b")).volume) - (16000 - 1000)) < 1e-6)
        let side = Regenerator.regenerate(doc(.toFace(FaceRef(body: "b", face: "b.front")), flipped: true))
        #expect(side.errors["e"]?.contains("parallel") == true)
    }

    /// A 40 × 40 × 10 block, with a 10 × 10 square sketched on the XY plane (the block's bottom), extruded from `start`.
    private func fromFace(_ start: FaceRef?, extent: ExtrudeExtent, flipped: Bool = false, operation: BodyOperation = .join,
                          taper: String? = nil) -> CADDocument {
        var d = CADDocument()
        d.features = [Feature(id: "b", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "0 mm", v: "0 mm",
                                                                                width: "40", length: "40", height: "10")))]
        var s = Sketch()
        s.addRectangle(-5, -5, 5, 5)  // the box is centred on the origin
        d.features.append(Feature(id: "sk", name: "Sketch1", .sketch(SketchFeature(plane: .xy, sketch: s))))
        var e = ExtrudeFeature(sketch: "sk", profiles: [ProfileRef(curves: [], hintU: 0, hintV: 0)], extent: extent,
                               flipped: flipped, operation: operation)
        e.start = start
        e.taper = taper
        d.features.append(Feature(id: "e", name: "Extrude1", .extrude(e)))
        return d
    }

    @Test func startingFromAFaceAbove() throws {
        // The square sits on the bottom, but the extrude starts on the top face and rises 5 mm from there.
        let r = Regenerator.regenerate(fromFace(FaceRef(body: "b", face: "b.top"), extent: .distance("5 mm")))
        #expect(r.errors.isEmpty, "\(r.errors)")
        let body = try #require(r.body("b"))
        #expect(abs(body.volume - (16000 + 500)) < 1e-6, "\(body.volume)")
        #expect(abs(Double(try #require(body.bounds).max.z) - 15) < 1e-6)
        #expect(abs((r.extrudeStarts["e"] ?? 0) - 10) < 1e-9)
        // Without a start face the same extrude is inside the block and adds nothing.
        let plain = Regenerator.regenerate(fromFace(nil, extent: .distance("5 mm")))
        #expect(plain.errors.isEmpty, "\(plain.errors) \(plain.bodies.map(\.id))")
        let plainVolume = try #require(plain.body("b")).volume
        #expect(abs(plainVolume - 16000) < 1e-6, "\(plainVolume)")
    }

    @Test func startingFromAFaceBelowCutsFromThere() throws {
        // Sketch on the bottom plane, start on the top face, go back down 3 mm: a pocket in the top.
        let r = Regenerator.regenerate(fromFace(FaceRef(body: "b", face: "b.top"), extent: .distance("3 mm"), flipped: true, operation: .cut))
        #expect(r.errors.isEmpty, "\(r.errors)")
        #expect(r.bodies.map(\.id) == ["b"], "\(r.bodies.map(\.id))")
        let volume = try #require(r.body("b")).volume
        #expect(abs(volume - (16000 - 300)) < 1e-6, "\(volume)")
    }

    @Test func startingFromAFaceKeepsTheTaperOnIt() throws {
        let r = Regenerator.regenerate(fromFace(FaceRef(body: "b", face: "b.top"), extent: .distance("5 mm"), taper: "-10 deg"))
        #expect(r.errors.isEmpty, "\(r.errors)")
        let v = try #require(r.body("b")).volume
        #expect(v > 16000 + 300 && v < 16000 + 500, "narrowing as it rises: \(v)")
    }

    @Test func aStartFaceMustBeParallel() throws {
        let r = Regenerator.regenerate(fromFace(FaceRef(body: "b", face: "b.front"), extent: .distance("5 mm")))
        #expect(r.errors["e"]?.contains("parallel") == true, "\(r.errors)")
    }
}

/// A sketch mirrored across a line it touches is one profile with its image.
@Suite struct SketchMirrorProfileTests {
    @Test func theHalfAndItsImageExtrudeAsOneBody() throws {
        var s = Sketch()
        let a = s.addPoint(0, 0), b = s.addPoint(10, 0), c = s.addPoint(8, 5), d = s.addPoint(2, 5)
        let base = s.addLine(a, b, construction: true)
        let lines = [s.addLine(b, c), s.addLine(c, d), s.addLine(d, a)]
        s.mirrors = [SketchMirrorDef(id: "m", sources: lines, line: base)]
        var doc = CADDocument()
        doc.features = [
            Feature(id: "sk", name: "Sketch1", .sketch(SketchFeature(plane: .xy, sketch: s))),
            Feature(id: "e", name: "Extrude1", .extrude(ExtrudeFeature(sketch: "sk", profiles: [ProfileRef(curves: [], hintU: 5, hintV: 0)],
                                                                          extent: .distance("3 mm")))),
        ]
        let r = Regenerator.regenerate(doc)
        #expect(r.errors.isEmpty, "\(r.errors)")
        let body = try #require(r.body("e"))
        #expect(abs(body.volume - 2 * 40 * 3) < 1e-6, "one profile of both halves, 80 mm² (got \(body.volume / 3))")
    }
}
