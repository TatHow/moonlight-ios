//
//  MoonlightWatchApp.swift
//  Moonlight Watch
//
//  Apple Watch companion: use the watch face as a touchpad for the PC you are
//  streaming to from the iPhone. Input goes watch -> iPhone (WatchConnectivity)
//  -> PC (Moonlight's normal mouse input).
//

import SwiftUI

@main
struct MoonlightWatchApp: App {
    @StateObject private var link = PhoneLink.shared

    var body: some Scene {
        WindowGroup {
            TouchpadView()
                .environmentObject(link)
        }
    }
}
