//
//  TouchpadView.swift
//  Moonlight Watch
//
//  The whole screen is a touchpad:
//    - drag            move the pointer
//    - tap             left click (tap twice for a double-click)
//    - hold            right click (a tap on the watch's haptic confirms it)
//    - hold, then drag drag with the left button held (select, move windows)
//    - Digital Crown   scroll
//

import SwiftUI
import WatchKit

struct TouchpadView: View {
    @EnvironmentObject private var link: PhoneLink
    @Environment(\.scenePhase) private var scenePhase

    @State private var crown: Double = 0
    @State private var lastCrown: Double = 0

    // Gesture state
    @State private var touching = false
    @State private var touchStart = Date()
    @State private var lastLocation: CGPoint = .zero
    @State private var travelled: CGFloat = 0
    @State private var holdFired = false
    @State private var dragging = false
    @State private var holdTimer: Timer?

    private let tapSlop: CGFloat = 6
    private let holdTime: TimeInterval = 0.45

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(touching ? Color.white.opacity(dragging ? 0.22 : 0.12) : Color.white.opacity(0.06))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(dragging ? Color.accentColor : Color.white.opacity(0.18), lineWidth: dragging ? 2 : 1)
                )

            VStack(spacing: 4) {
                Spacer()
                status
                if !touching {
                    Text("Tap: click · Hold: right click\nHold + drag: drag · Crown: scroll")
                        .font(.system(size: 11))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.bottom, 8)
            .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .gesture(touchGesture)
        .focusable()
        .digitalCrownRotation($crown, from: -1_000_000, through: 1_000_000, by: 0.01,
                              sensitivity: .medium, isContinuous: true, isHapticFeedbackEnabled: false)
        .onChange(of: crown) { _, value in
            let delta = value - lastCrown
            lastCrown = value
            link.scroll(delta)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                link.hello()
            } else {
                endTouch()
            }
        }
        .ignoresSafeArea(edges: .bottom)
        .padding(2)
    }

    @ViewBuilder
    private var status: some View {
        if !link.reachable {
            Label("Open Moonlight on iPhone", systemImage: "iphone.slash")
                .font(.footnote)
                .foregroundStyle(.orange)
        } else if !link.streaming {
            Label("Not streaming", systemImage: "pause.circle")
                .font(.footnote)
                .foregroundStyle(.yellow)
        } else if !touching {
            Label("Touchpad", systemImage: "hand.point.up.left")
                .font(.footnote)
                .foregroundStyle(.green)
        }
    }

    private var touchGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                if !touching {
                    beginTouch(at: value.location)
                    return
                }
                let dx = value.location.x - lastLocation.x
                let dy = value.location.y - lastLocation.y
                lastLocation = value.location
                travelled += abs(dx) + abs(dy)

                if holdFired && !dragging && travelled > tapSlop {
                    // Held, then moved: this is a drag, not a right click
                    dragging = true
                    link.press(1)
                    WKInterfaceDevice.current().play(.start)
                }
                if travelled > tapSlop && !holdFired {
                    holdTimer?.invalidate()
                    holdTimer = nil
                }
                if travelled > tapSlop || dragging {
                    link.move(dx: dx, dy: dy)
                }
            }
            .onEnded { _ in
                let wasTap = travelled <= tapSlop
                if dragging {
                    link.release(1)
                    dragging = false
                    WKInterfaceDevice.current().play(.stop)
                } else if holdFired && wasTap {
                    link.click(3)
                } else if wasTap {
                    link.click(1)
                    WKInterfaceDevice.current().play(.click)
                }
                endTouch()
            }
    }

    private func beginTouch(at point: CGPoint) {
        touching = true
        touchStart = Date()
        lastLocation = point
        travelled = 0
        holdFired = false
        dragging = false
        holdTimer?.invalidate()
        holdTimer = Timer.scheduledTimer(withTimeInterval: holdTime, repeats: false) { _ in
            if touching && travelled <= tapSlop {
                holdFired = true
                // Lift now for a right click, or move to drag
                WKInterfaceDevice.current().play(.click)
            }
        }
    }

    private func endTouch() {
        if dragging {
            link.release(1)
        }
        holdTimer?.invalidate()
        holdTimer = nil
        touching = false
        holdFired = false
        dragging = false
        travelled = 0
    }
}
