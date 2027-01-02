import CoreGraphics
import Foundation

@main struct StickShapeTest {
    nonisolated(unsafe) static var failed = 0
    static func check(_ ok: Bool, _ what: String) { print(ok ? "ok   " : "FAIL ", what); if !ok { failed += 1 } }
    static func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.01 }

    /// As StickView does it: a thumb on the circle's edge at an angle
    static func stick(_ degrees: CGFloat, _ push: CGFloat = 1, skip: CGFloat = 0, dead: CGFloat = 0) -> (CGFloat, CGFloat) {
        let (x, y) = StickShape.squared(cos(degrees * .pi / 180) * push, sin(degrees * .pi / 180) * push)
        return StickShape.shaped(x, y, skip: skip, dead: dead, square: true)
    }

    static func main() {
        var (x, y) = stick(45)
        check(near(x, 1) && near(y, 1), "a full diagonal reaches the corner: \(x), \(y)")
        (x, y) = stick(135, dead: 0.15)
        check(near(x, -1) && near(y, 1), "also with a dead zone: \(x), \(y)")
        (x, y) = stick(225, skip: 0.2)
        check(near(x, -1) && near(y, -1), "also with the dead-zone skip: \(x), \(y)")
        (x, y) = stick(0)
        check(near(x, 1) && near(y, 0), "straight right stays straight: \(x), \(y)")
        (x, y) = stick(80)
        check(near(y, 1) && x < 0.2, "up with a little sideways stays full up: \(x), \(y)")
        (x, y) = stick(45, 0.5)
        check(near(x, 0.5) && near(y, 0.5), "half a push is half: \(x), \(y)")
        (x, y) = stick(45, 0.1, dead: 0.15)
        check(x == 0 && y == 0, "nothing inside the dead zone")
        for d in stride(from: CGFloat(0), to: 360, by: 1) {
            let (a, b) = stick(d)
            if max(abs(a), abs(b)) < 0.99 || max(abs(a), abs(b)) > 1.0001 { check(false, "a full push at \(d)° is a full push: \(a), \(b)") }
        }
        (x, y) = StickShape.shaped(0.7071, 0.7071, skip: 0, dead: 0, square: false)
        check(near(x, 0.7071) && near(y, 0.7071), "the 3DS Circle Pad stays round: \(x), \(y)")

        check(StickShape.directions(dx: 0, dy: -10) == [.up], "above the centre: up")
        check(StickShape.directions(dx: 10, dy: -10) == [.up, .right], "between up and right: both")
        check(StickShape.directions(dx: -10, dy: -9) == [.up, .left], "between up and left: both")
        check(StickShape.directions(dx: -10, dy: 10) == [.down, .left], "between down and left: both")
        check(StickShape.directions(dx: 10, dy: 3) == [.right], "right, a little low: right alone")
        print(failed == 0 ? "All good" : "\(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}
