// A pattern's path in world space, measured by distance along it.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import simd

public struct PatternTrack {
    public typealias Location = (point: SIMD3<Double>, tangent: SIMD3<Double>)

    public let length: Double
    public let closed: Bool
    /// Walked from the end instead.
    public var reversed = false
    /// The place a fraction (0 to 1) of the way along.
    private let evaluate: (Double) -> Location

    public init(_ source: PatternPath.Source, _ r: RegenResult) throws {
        switch source {
        case .curves(let ref):
            let sketch: SketchResult
            do { sketch = try Regenerator.sketchResult(ref.sketch, r) }
            catch { throw KernelError(message: "the sketch with the path is missing or failed") }
            let locator: SketchPathLocator
            do { locator = try SketchPathLocator(curves: ref.curves, in: sketch.solved) }
            catch let e as SketchPathError { throw KernelError(message: e.description) }
            length = locator.length
            let frame = sketch.frame
            evaluate = { fraction in
                let at = locator.location(at: fraction)
                return (frame.point(at.point.x, at.point.y),
                        simd_normalize(at.tangent.x * frame.xAxis + at.tangent.y * frame.yAxis))
            }
        case .edge(let e):
            guard let body = r.body(e.body), body.hasEdge(e.edge) else { throw KernelError(message: "the edge to follow is missing") }
            let samples = try body.edgeSamples(e.edge, count: 2000)
            var lengths = [0.0]
            for i in 1..<samples.count { lengths.append(lengths[i - 1] + simd_distance(samples[i - 1].point, samples[i].point)) }
            let total = lengths[lengths.count - 1]
            guard total > 1e-9 else { throw KernelError(message: "the edge to follow has no length") }
            length = total
            evaluate = { fraction in
                let target = fraction * total
                var low = 0, high = lengths.count - 1
                while high - low > 1 {
                    let mid = (low + high) / 2
                    if lengths[mid] < target { low = mid } else { high = mid }
                }
                let span = lengths[high] - lengths[low]
                let t = span > 0 ? min(max((target - lengths[low]) / span, 0), 1) : 0
                let a = samples[low], b = samples[high]
                return (a.point + (b.point - a.point) * t, simd_normalize(a.tangent + (b.tangent - a.tangent) * t))
            }
        }
        closed = simd_distance(evaluate(0).point, evaluate(1).point) < 1e-4
    }

    /// The place `distance` mm along: round and round on a closed path, held at the ends of an open one.
    public func at(_ distance: Double) -> Location {
        var u = distance / length
        if closed { u -= u.rounded(.down) } else { u = min(max(u, 0), 1) }
        guard reversed else { return evaluate(u) }
        let at = evaluate(1 - u)
        return (at.point, -at.tangent)
    }

    /// How far along the path its closest point to `p` is.
    public func distance(nearest p: SIMD3<Double>) -> Double {
        let n = 720
        var best = 0.0, bestDistance = Double.infinity
        for i in 0...n {
            let s = length * Double(i) / Double(n)
            let d = simd_distance(at(s).point, p)
            if d < bestDistance - 1e-9 { best = s; bestDistance = d }
        }
        var low = best - length / Double(n), high = best + length / Double(n)
        if !closed { low = max(low, 0); high = min(high, length) }
        for _ in 0..<40 {
            let a = low + (high - low) / 3, b = high - (high - low) / 3
            if simd_distance(at(a).point, p) < simd_distance(at(b).point, p) { high = b } else { low = a }
        }
        return (low + high) / 2
    }
}
