import Foundation

/// Two-circle putting: once the ball rests on the green, its distance from the pin
/// decides how many putts are added.
nonisolated enum PuttingRules {
    /// Inside this circle the hole is finished in one putt. 8 feet.
    static let innerRadiusMeters = 8 * 0.3048
    /// Inside this circle it takes two putts. 30 feet.
    static let outerRadiusMeters = 30 * 0.3048

    static func putts(distanceMeters: Double) -> Int {
        if distanceMeters <= innerRadiusMeters { return 1 }
        if distanceMeters <= outerRadiusMeters { return 2 }
        return 3
    }
}
