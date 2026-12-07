//
//  PhoneLink.swift
//  Moonlight Watch
//
//  Sends touchpad input to the Moonlight app on the iPhone, which forwards it
//  to the PC. Pointer movement is batched and sent about 40 times a second so
//  the Bluetooth link isn't flooded; clicks and button changes go out at once
//  (after any pending movement, so they land where the pointer is).
//

import Foundation
import WatchConnectivity

final class PhoneLink: NSObject, ObservableObject, WCSessionDelegate {
    static let shared = PhoneLink()

    /// The iPhone app can be reached right now
    @Published private(set) var reachable = false
    /// A stream is running on the iPhone
    @Published private(set) var streaming = false

    private var pendingX: Double = 0
    private var pendingY: Double = 0
    private var pendingScroll: Double = 0
    private var timer: Timer?

    override init() {
        super.init()
        if WCSession.isSupported() {
            let session = WCSession.default
            session.delegate = self
            session.activate()
        }
    }

    // MARK: Input

    func move(dx: Double, dy: Double) {
        pendingX += dx
        pendingY += dy
        startTimer()
    }

    func scroll(_ rotations: Double) {
        pendingScroll += rotations
        startTimer()
    }

    func click(_ button: Int = 1) {
        flush()
        send(["t": "click", "b": button])
    }

    func press(_ button: Int = 1) {
        flush()
        send(["t": "down", "b": button])
    }

    func release(_ button: Int = 1) {
        flush()
        send(["t": "up", "b": button])
    }

    /// Ask the iPhone whether a stream is running (and wake its app)
    func hello() {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        WCSession.default.sendMessage(["t": "hello"], replyHandler: { [weak self] reply in
            self?.apply(reply)
        }, errorHandler: nil)
    }

    private func startTimer() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 40.0, repeats: true) { [weak self] _ in
            self?.flush()
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func flush() {
        if pendingX != 0 || pendingY != 0 {
            send(["t": "move", "dx": pendingX, "dy": pendingY])
            pendingX = 0
            pendingY = 0
        }
        if pendingScroll != 0 {
            send(["t": "scroll", "d": pendingScroll])
            pendingScroll = 0
        }
        if pendingX == 0 && pendingY == 0 && pendingScroll == 0 {
            timer?.invalidate()
            timer = nil
        }
    }

    private func send(_ message: [String: Any]) {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isReachable else { return }
        session.sendMessage(message, replyHandler: nil, errorHandler: nil)
    }

    // MARK: State from the iPhone

    private func apply(_ state: [String: Any]) {
        guard let s = state["streaming"] as? Bool else { return }
        DispatchQueue.main.async {
            self.streaming = s
        }
    }

    private func refreshReachability(_ session: WCSession) {
        let r = session.isReachable
        DispatchQueue.main.async {
            self.reachable = r
        }
    }

    // MARK: WCSessionDelegate

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        apply(session.receivedApplicationContext)
        refreshReachability(session)
        hello()
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        refreshReachability(session)
        if session.isReachable {
            hello()
        }
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        apply(applicationContext)
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        apply(message)
    }
}
