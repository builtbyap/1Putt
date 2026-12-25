import SwiftUI

extension View {
    /// Turns the monitor's chipping mode on for shots of 60 yards or less, and off for longer
    /// ones. `yards` is the distance to the pin for the shot about to be played, or nil while
    /// there isn't one.
    func autoChipping(yards: Double?) -> some View {
        modifier(AutoChipping(yards: yards))
    }
}

/// Acts only when the distance changes or the monitor connects, so the player can still flip
/// the toggle by hand for the shot in front of them.
private struct AutoChipping: ViewModifier {
    private struct Trigger: Equatable {
        var yards: Double?
        var connected: Bool
    }

    let yards: Double?

    @EnvironmentObject private var link: LaunchMonitorLink
    /// Whether this connection has been sent the mode yet.
    @State private var hasSent = false

    func body(content: Content) -> some View {
        content.task(id: Trigger(yards: yards, connected: link.connected)) {
            if !link.connected { hasSent = false }
            guard let yards else { return }
            // Changing holes moves the pin a moment before the ball, so wait for both.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            let isChip = RoundRules.isChip(yards: yards)
            // A monitor that just connected may be in another mode than the toggle shows.
            if link.chipMode != isChip || (link.connected && !hasSent) { link.setChipMode(isChip) }
            hasSent = link.connected
        }
    }
}
