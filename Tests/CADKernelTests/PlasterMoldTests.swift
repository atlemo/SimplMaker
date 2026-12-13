import CADCore
import CKernel
import Foundation
import Testing
import simd
@testable import CADKernel

/// The formwork of a plaster slip-casting mold: trays, walls and the plaster halves they give.
@Suite struct PlasterMoldTests {
    private func box(_ w: Double, _ l: Double, _ h: Double) throws -> KBody {
        try KBody.primitive(.box(width: w, length: l, height: h), on: Frame(origin: .zero, normal: SIMD3(0, 0, 1), xAxis: SIMD3(1, 0, 0)), featureID: "part")
    }
    private func ball(_ d: Double, at p: SIMD3<Double>) throws -> KBody {
        try KBody.primitive(.sphere(diameter: d), on: Frame(origin: p, normal: SIMD3(0, 0, 1), xAxis: SIMD3(1, 0, 0)), featureID: "part")
    }
    private func setup(_ change: (inout MoldSetup) -> Void = { _ in }) -> MoldSetup {
        var s = MoldSetup(id: "p", name: "Mold", body: "part", parting: .middle(.y))
        s.setKind(.plaster)
        change(&s)
        return s
    }

    private func check(_ r: MoldResult, _ note: Comment? = nil) throws {
        #expect(r.isBuilt, "\(r.error ?? "") \(r.warnings)")
        let plaster = try #require(r.plaster)
        #expect(r.pieces.count == 4 && plaster.blocks.count == 2 && plaster.pours.count == 2)
        #expect(r.pieces.allSatisfy { $0.body.isValid && !$0.body.isEmpty }, note)
        #expect(r.pieces.map(\.id) == r.setup.pieceIDs && r.pieces.allSatisfy { MoldSetup.isPiece($0.id) })
        // What is not plaster in the block is the body and its pour hole.
        let block = r.blockSize.x * r.blockSize.y * r.blockSize.z
        #expect(abs(block - plaster.volumes.reduce(0, +) - r.cavityVolume) < block * 0.003, "\(block) \(plaster.volumes) \(r.cavityVolume)")
        // Plaster does not bend: each half must lift straight off its tray.
        for (i, side) in [-1.0, 1.0].enumerated() {
            let lifted = try plaster.blocks[i].body.translated(r.partingNormal * side)
            let stuck = (try lifted.boolean(r.pieces[i].body, SK_COMMON)).volume
            #expect(stuck < 0.5, "half \(i) is locked onto its tray by \(stuck) mm3 \(note?.rawValue ?? "")")
        }
        // And each wall must come away sideways from the tray.
        for pour in plaster.pours {
            for (i, wall) in pour.dropFirst().enumerated() {
                let away = try wall.body.translated(plaster.wallAxis * (i == 0 ? -1.0 : 1.0))
                #expect((try away.boolean(pour[0].body, SK_COMMON)).volume < 0.5, "wall \(i) catches on the tray \(note?.rawValue ?? "")")
            }
        }
    }

    @Test func aBoxGetsTraysAndWalls() throws {
        let part = try box(30, 20, 40)
        let r = MoldBuilder.build(setup(), part: part, in: RegenResult())
        try check(r)
        #expect(r.cavityVolume > part.volume + 1000, "the body and the pour hole: \(r.cavityVolume)")
        #expect(abs(r.blockSize.x - 80) < 1e-6 && abs(r.blockSize.y - 70) < 1e-6 && abs(r.blockSize.z - 90) < 1e-6, "\(r.blockSize)")
        // The two plaster halves fill the block without overlapping: their natches fit into each other.
        let plaster = try #require(r.plaster)
        let overlap = try plaster.blocks[0].body.boolean(plaster.blocks[1].body, SK_COMMON)
        #expect(overlap.volume < 1, "\(overlap.volume)")
        // The walls stand around the tray and do not run into it.
        for pour in plaster.pours {
            for wall in pour.dropFirst() {
                #expect((try pour[0].body.boolean(wall.body, SK_COMMON)).volume < 1)
                #expect(abs((wall.body.bounds?.min.z ?? 1)) < 1e-3, "on the floor: \(String(describing: wall.body.bounds))")
            }
            #expect(abs((pour[0].body.bounds?.min.z ?? 1)) < 1e-3, "on the floor: \(String(describing: pour[0].body.bounds))")
        }
        let placed = MoldBuilder.printLayout(r)
        #expect(placed.count == 4 && placed.allSatisfy { abs($0.body.bounds?.min.z ?? 1) < 1e-3 })
        // Trays are printed plate down: the plate, the widest part, is at the bottom.
        for tray in placed.prefix(2) {
            let b = try #require(tray.body.bounds)
            let low = try tray.body.boolean(try MoldBuilder.box(b.min, SIMD3(b.max.x, b.max.y, b.min.z + 3)), SK_COMMON)
            #expect(low.volume > (b.max.x - b.min.x) * (b.max.y - b.min.y) * 3 * 0.8, "\(low.volume)")
        }
    }

    @Test func everyPartingAndPourBuilds() throws {
        let part = try box(30, 20, 40)
        for axis in MoldAxis.allCases {
            for up in MoldDirection.allCases {
                let r = MoldBuilder.build(setup { $0.parting = .middle(axis); $0.up = up }, part: part, in: RegenResult())
                try check(r, "\(axis) \(up)")
            }
        }
    }

    @Test func aBallAwayFromTheOriginKeepsBothHalves() throws {
        let part = try ball(40, at: SIMD3(13.7, -8.2, 20))
        for axis in MoldAxis.allCases {
            let r = MoldBuilder.build(setup { $0.parting = .middle(axis) }, part: part, in: RegenResult())
            try check(r, "\(axis)")
            #expect(r.cavityVolume > part.volume * 0.98, "\(axis): \(r.cavityVolume) vs \(part.volume)")
        }
    }

    @Test func shrinkageMakesTheCavityBigger() throws {
        let part = try box(30, 20, 40)
        let plain = MoldBuilder.build(setup(), part: part, in: RegenResult())
        let grown = MoldBuilder.build(setup { $0.shrinkage = "10" }, part: part, in: RegenResult())
        try check(grown)
        #expect(abs(grown.blockSize.z - (40 / 0.9 + 50)) < 1e-3, "\(grown.blockSize)")
        #expect(grown.cavityVolume > plain.cavityVolume + part.volume * 0.3)
    }

    @Test func anUndercutIsRefused() throws {
        // A mushroom: a wide cap on a narrow stem, parted across its height, hangs over the lower half.
        let stem = try box(10, 10, 20)
        let cap = try MoldBuilder.box(SIMD3(-15, -15, 20), SIMD3(15, 15, 26))
        let part = try stem.boolean(cap, SK_FUSE)
        let r = MoldBuilder.build(setup { $0.parting = .middle(.z) }, part: part, in: RegenResult())
        #expect(!r.isBuilt && r.error?.contains("released") == true, "\(r.error ?? "")")
    }

    @Test func aPourHoleClickedOffTheSeamStillLetsGo() throws {
        let part = try box(30, 20, 40)
        let r = MoldBuilder.build(setup { $0.gatePoint = MoldPoint(3, 7, 40) }, part: part, in: RegenResult())
        try check(r, "off-seam pour hole")
        #expect(abs((r.gatePoint?.y ?? 1) - r.partingPoint.y) < 1e-6, "on the seam: \(String(describing: r.gatePoint))")
    }

    @Test func theSettingsAreKeptInTheFile() throws {
        var s = MoldSetup(id: "p", name: "m", body: "x")
        let plain = String(decoding: try JSONEncoder().encode(s), as: UTF8.self)
        #expect(!plain.contains("kind") && !plain.contains("shrinkage") && !plain.contains("shell"))
        s.setKind(.plaster)
        s.shrinkage = "12"
        s.shell = "4 mm"
        #expect(try JSONDecoder().decode(MoldSetup.self, from: JSONEncoder().encode(s)) == s)
    }

    @Test func aSetupChangesKindAndBack() throws {
        var s = MoldSetup(id: "p", name: "m", body: "x", pieces: 4)
        s.setKind(.plaster)
        #expect(s.wall == "25 mm" && s.gateDiameter == "20 mm" && s.keyDiameter == "10 mm" && s.pieces == 2)
        s.wall = "30 mm"
        s.setKind(.printed)
        #expect(s.wall == "30 mm" && s.gateDiameter == "8 mm", "a changed size is kept")
    }
}
