import CoreGraphics
import Foundation

/// A Verlet rope of 41 points with both ends held. Coordinates run downward.
struct RopePhysics {
    static let count = 41
    private static let last = count - 1

    var left = CGPoint.zero
    var right = CGPoint.zero
    private(set) var points = [CGPoint](repeating: .zero, count: count)
    private var previous = [CGPoint](repeating: .zero, count: count)
    /// Extra weight on each point, from the items hanging there.
    var weights = [CGFloat](repeating: 0, count: count)
    private var linkLength: CGFloat = 0

    /// Lays the rope on a gentle sag between its ends, at rest.
    mutating func reset(slack: CGFloat = 1.006) {
        let span = hypot(right.x - left.x, right.y - left.y)
        linkLength = span * slack / CGFloat(Self.last)
        for i in 0..<Self.count {
            let t = CGFloat(i) / CGFloat(Self.last)
            points[i] = CGPoint(
                x: left.x + (right.x - left.x) * t,
                y: left.y + (right.y - left.y) * t + sin(t * .pi) * span * 0.045
            )
        }
        previous = points
        weights = [CGFloat](repeating: 0, count: Self.count)
    }

    /// Moves the rope on by `dt` seconds and returns how much it moved.
    @discardableResult
    mutating func step(dt: CGFloat, gravity: CGFloat = 2400, damping: CGFloat = 0.986, iterations: Int = 16) -> CGFloat {
        var motion: CGFloat = 0
        let dt2 = dt * dt
        for i in 1..<Self.last {
            let p = points[i]
            let vx = (p.x - previous[i].x) * damping
            let vy = (p.y - previous[i].y) * damping
            previous[i] = p
            points[i] = CGPoint(x: p.x + vx, y: p.y + vy + gravity * (1 + weights[i]) * dt2)
            motion = max(motion, abs(vx) + abs(vy))
        }
        pinEnds()

        for _ in 0..<iterations {
            for i in 0..<Self.last {
                let a = points[i], b = points[i + 1]
                let dx = b.x - a.x, dy = b.y - a.y
                let distance = hypot(dx, dy)
                guard distance > 0 else { continue }
                let difference = (distance - linkLength) / distance
                let aHeld = i == 0, bHeld = i + 1 == Self.last
                if aHeld && bHeld { continue }
                if aHeld {
                    points[i + 1] = CGPoint(x: b.x - dx * difference, y: b.y - dy * difference)
                } else if bHeld {
                    points[i] = CGPoint(x: a.x + dx * difference, y: a.y + dy * difference)
                } else {
                    let half = difference * 0.5
                    points[i] = CGPoint(x: a.x + dx * half, y: a.y + dy * half)
                    points[i + 1] = CGPoint(x: b.x - dx * half, y: b.y - dy * half)
                }
            }
        }
        return motion
    }

    private mutating func pinEnds() {
        points[0] = left
        previous[0] = left
        points[Self.last] = right
        previous[Self.last] = right
    }

    /// The point at a fractional index, between two neighbours.
    func point(at index: CGFloat) -> CGPoint {
        let clamped = min(max(index, 0), CGFloat(Self.last))
        let i = min(Int(clamped), Self.last - 1)
        let f = clamped - CGFloat(i)
        let a = points[i], b = points[i + 1]
        return CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f)
    }

    /// The index of the point nearest an x position.
    func index(nearestX x: CGFloat) -> Int {
        var best = 0
        var bestDistance = CGFloat.infinity
        for (i, p) in points.enumerated() where abs(p.x - x) < bestDistance {
            best = i
            bestDistance = abs(p.x - x)
        }
        return best
    }
}
