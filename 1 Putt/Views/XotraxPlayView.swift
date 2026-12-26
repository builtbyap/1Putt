import SwiftUI
import UIKit

/// A mapped round drawn with the course template. Each hole keeps its own
/// fairways, greens, bunkers and water, and the ground and plants follow the
/// course's place: parkland, links, desert or tropical.
struct XotraxRoundView: View {
    let course: Course
    let holes: [Hole]
    @EnvironmentObject private var link: LaunchMonitorLink
    @Environment(\.dismiss) private var dismiss
    @StateObject private var courseView = CourseController()
    @State private var holeIndex = 0

    private var hole: Hole { holes[holeIndex] }

    private var yardsToPin: Double {
        hypot(hole.pin.x - hole.tee.x, hole.pin.y - hole.tee.y)
    }

    var body: some View {
        ZStack {
            XotraxCourseView(controller: courseView)
                .ignoresSafeArea()

            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Button("Close") { dismiss() }
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                    #if DEBUG
                    Button("Simulate Shot") { link.simulateShot(yards: yardsToPin) }
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                    #endif
                    Spacer()
                }
                .padding(.leading, 312)
                .padding(.trailing, 166)
                .padding(.top, 8)

                if let message = courseView.message, courseView.lastShot == nil {
                    Text(message)
                        .font(.footnote.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                }

                Spacer()

                if courseView.holeFinished, holeIndex + 1 < holes.count {
                    Button("Next hole") {
                        holeIndex += 1
                    }
                    .font(.headline)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                }

                HStack(spacing: 8) {
                    ForEach(PinPosition.allCases) { position in
                        Button(position.detail) { courseView.setPin(position) }
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 7)
                            .background(
                                courseView.pin == position ? Color.white : Color.black.opacity(0.35),
                                in: Capsule()
                            )
                            .foregroundStyle(courseView.pin == position ? Color.black : Color.white)
                    }
                }

                HStack {
                    Button("Replay hole") { courseView.restartHole() }
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                    Spacer()
                }
                .padding(.leading, 148)
                .padding(.trailing, 166)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 64)
            .foregroundStyle(.white)

            if courseView.isLoading {
                ProgressView("Loading hole")
                    .padding(16)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .statusBarHidden()
        .onAppear {
            link.start()
            UIApplication.shared.isIdleTimerDisabled = true
            #if os(iOS)
            InterfaceOrientationLock.lock(to: .landscape)
            #endif
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            #if os(iOS)
            InterfaceOrientationLock.lock(to: .portrait)
            #endif
        }
        .task(id: holeIndex) {
            await courseView.openMappedHole(course: course, hole: hole)
        }
        .onReceive(link.liveShots) { shot in
            play(shot)
        }
    }

    private func play(_ shot: LaunchMonitorLink.Shot) {
        guard let speed = shot.ball_mph, speed > 0, let launch = shot.launch_deg else { return }
        courseView.play(LaunchShot(
            ballSpeed: speed,
            launch: launch,
            direction: shot.direction_deg ?? 0,
            spin: shot.spin_rpm ?? 0,
            axis: shot.spin_axis_deg ?? 0,
            clubSpeed: shot.club_mph
        ))
    }

}

/// Cinder Oak Range from the range template, for the Range option.
struct XotraxDrivingRangeView: View {
    @EnvironmentObject private var link: LaunchMonitorLink
    @Environment(\.dismiss) private var dismiss
    @StateObject private var courseView = CourseController(page: "range")

    var body: some View {
        ZStack {
            XotraxCourseView(controller: courseView)
                .ignoresSafeArea()

            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Button("Close") { dismiss() }
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                    #if DEBUG
                    Button("Simulate Shot") {
                        link.simulateShot(yards: courseView.rangeClubYards)
                    }
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    #endif
                    Spacer(minLength: 8)
                    Button("Clear") { courseView.clearRange() }
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                .padding(.leading, 158)
                .padding(.trailing, 166)
                .padding(.top, 8)

                if let message = courseView.message {
                    Text(message)
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                }

                Spacer()
            }
            .padding(.horizontal, 12)
            .foregroundStyle(.white)

            if courseView.isLoading {
                ProgressView("Loading range")
                    .padding(16)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .statusBarHidden()
        .onAppear {
            link.start()
            UIApplication.shared.isIdleTimerDisabled = true
            #if os(iOS)
            InterfaceOrientationLock.lock(to: .landscape)
            #endif
            courseView.openDrivingRange()
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            #if os(iOS)
            InterfaceOrientationLock.lock(to: .portrait)
            #endif
        }
        .onReceive(link.liveShots) { shot in
            guard let speed = shot.ball_mph, speed > 0, let launch = shot.launch_deg else { return }
            courseView.play(LaunchShot(
                ballSpeed: speed,
                launch: launch,
                direction: shot.direction_deg ?? 0,
                spin: shot.spin_rpm ?? 0,
                axis: shot.spin_axis_deg ?? 0,
                clubSpeed: shot.club_mph,
                carry: shot.carry_yds,
                total: shot.total_yds
            ), club: courseView.rangeClub)
        }
        .onReceive(link.distanceUpdates) { update in
            courseView.setDistances(carry: update.carry, total: update.total)
        }
    }
}

/// Pinehollow Range from the range template, for the Target Range option.
struct XotraxRangeView: View {
    @EnvironmentObject private var link: LaunchMonitorLink
    @Environment(\.dismiss) private var dismiss
    @StateObject private var courseView = CourseController(page: "range")
    @State private var tee = ""

    var body: some View {
        ZStack {
            XotraxCourseView(controller: courseView)
                .ignoresSafeArea()

            VStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Button("Close") { dismiss() }
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(.ultraThinMaterial, in: Capsule())
                        #if DEBUG
                        Button("Simulate Shot") {
                            link.simulateShot(yards: courseView.rangeTarget?.yards ?? 150)
                        }
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(.ultraThinMaterial, in: Capsule())
                        #endif
                        Spacer(minLength: 4)
                        Button(courseView.rangeFocus ? "Focus" : "All greens") {
                            courseView.focusOnTarget(!courseView.rangeFocus)
                        }
                        .font(.caption2.weight(.semibold))
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 7)
                        .background(.ultraThinMaterial, in: Capsule())
                        Button("10 shots") { courseView.startChallenge() }
                            .font(.caption2.weight(.semibold))
                            .lineLimit(1)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 7)
                            .background(.ultraThinMaterial, in: Capsule())
                        Button("Clear") { courseView.clearRange() }
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(.ultraThinMaterial, in: Capsule())
                    }
                    HStack(spacing: 6) {
                        if !courseView.rangeTees.isEmpty {
                            ForEach(courseView.rangeTees, id: \.self) { name in
                                Button(name) {
                                    tee = name
                                    courseView.aim(tee: name)
                                }
                                .font(.caption2.weight(.semibold))
                                .lineLimit(1)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 7)
                                .background(tee == name ? Color.white : Color.black.opacity(0.35), in: Capsule())
                                .foregroundStyle(tee == name ? Color.black : Color.white)
                            }
                        }
                        Spacer(minLength: 4)
                    }
                }
                .padding(.leading, 146)
                .padding(.trailing, 154)
                .padding(.top, 34)

                if let total = courseView.challengeTotal {
                    Text("Challenge \(total) of 1000")
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                } else if let message = courseView.message {
                    Text(message)
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                }

                Spacer()
            }
            .padding(.horizontal, 12)
            .foregroundStyle(.white)

            if courseView.isLoading {
                ProgressView("Loading range")
                    .padding(16)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .statusBarHidden()
        .onAppear {
            link.start()
            UIApplication.shared.isIdleTimerDisabled = true
            #if os(iOS)
            InterfaceOrientationLock.lock(to: .landscape)
            #endif
            courseView.openRange()
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            #if os(iOS)
            InterfaceOrientationLock.lock(to: .portrait)
            #endif
        }
        .onChange(of: courseView.rangeTees) { _, tees in
            if tee.isEmpty { tee = tees.first ?? "" }
        }
        .onReceive(link.liveShots) { shot in
            guard let speed = shot.ball_mph, speed > 0, let launch = shot.launch_deg else { return }
            courseView.play(LaunchShot(
                ballSpeed: speed,
                launch: launch,
                direction: shot.direction_deg ?? 0,
                spin: shot.spin_rpm ?? 0,
                axis: shot.spin_axis_deg ?? 0,
                clubSpeed: shot.club_mph
            ))
        }
    }
}
