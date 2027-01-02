// Vita3K emulator project
// Copyright (C) 2026 Vita3K team
// SPDX-License-Identifier: GPL-2.0-or-later

import CoreGraphics

/// The sums behind the touch sticks and the D-pad, without any views (.ci/tests/stick_shape.swift)
enum StickShape {
    /// The circle of the touch stick stretched onto a square, along each direction: a push keeps its
    /// size as the larger of its two axes (a full diagonal reaches both edges)
    static func squared(_ x: CGFloat, _ y: CGFloat) -> (CGFloat, CGFloat) {
        let length = (x * x + y * y).squareRoot()
        let larger = max(abs(x), abs(y))
        guard length > 0.0001, larger > 0.0001 else { return (x, y) }
        let scale = min(length / larger, 1.41421356)
        return (min(max(x * scale, -1), 1), min(max(y * scale, -1), 1))
    }

    /// A push with the dead zone, then the dead-zone skip applied, direction kept. `square`: the push is
    /// one of `squared`, whose size is its larger axis. (Measured as a circle every diagonal lost a third:
    /// fighting games saw up or sideways, never both.)
    static func shaped(_ x: CGFloat, _ y: CGFloat, skip: CGFloat, dead: CGFloat, square: Bool) -> (CGFloat, CGFloat) {
        let size = square ? max(abs(x), abs(y)) : (x * x + y * y).squareRoot()
        guard size > 0.001 else { return (0, 0) }
        var push = min(size, 1)
        if dead > 0 {
            guard push > dead else { return (0, 0) }
            push = (push - dead) / (1 - dead)
        }
        let out = skip > 0 ? skip + (1 - skip) * push : push
        return (x / size * out, y / size * out)
    }

    /// The D-pad's directions, in the order its arrows are kept
    enum Direction: Int { case up, down, left, right }

    /// What a thumb `dx` right and `dy` below the D-pad's centre holds: up, down, left and right own 50°
    /// each around their arrow, the diagonals the 40° between
    static func directions(dx: CGFloat, dy: CGFloat) -> Set<Direction> {
        var degrees = atan2(-dy, dx) * 180 / .pi // 0 = right, 90 = up
        if degrees < 0 { degrees += 360 }
        switch degrees {
        case ..<25, 335...: return [.right]
        case ..<65: return [.right, .up]
        case ..<115: return [.up]
        case ..<155: return [.up, .left]
        case ..<205: return [.left]
        case ..<245: return [.left, .down]
        case ..<295: return [.down]
        default: return [.down, .right]
        }
    }
}
