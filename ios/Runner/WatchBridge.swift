import Flutter
import Foundation
import HealthKit
import WatchConnectivity

/// Phone side of the watch companion. No-ops when Watch Connectivity is
/// unavailable or no watch is paired. Does not change iPhone layout.
final class WatchBridge: NSObject, WCSessionDelegate {
  static let shared = WatchBridge()
  private var channel: FlutterMethodChannel?
  private var pending: [[String: Any]] = []

  static func register(messenger: FlutterBinaryMessenger) {
    let instance = WatchBridge.shared
    let channel = FlutterMethodChannel(name: "com.onefitness/watch", binaryMessenger: messenger)
    instance.channel = channel
    channel.setMethodCallHandler { call, result in
      instance.handle(call, result: result)
    }
    if WCSession.isSupported() {
      WCSession.default.delegate = instance
      WCSession.default.activate()
    }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "authorizeWatch":
      send(call.arguments as? [String: Any] ?? [:], type: "auth")
      result(nil)
    case "clearWatchSession":
      send([:], type: "signOut")
      result(nil)
    case "startWorkout":
      let args = call.arguments as? [String: Any] ?? [:]
      send(args, type: "start")
      wakePairedWatch(activity: args["activityType"] as? String)
      result(nil)
    case "finishWorkout":
      send(call.arguments as? [String: Any] ?? [:], type: "finish")
      result(nil)
    case "syncPrograms":
      send(call.arguments as? [String: Any] ?? [:], type: "programs")
      result(nil)
    case "isWatchAvailable":
      result(WCSession.isSupported() && WCSession.default.isPaired && WCSession.default.isWatchAppInstalled)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// Wakes a paired watch that has the app installed. No watch means no Health call.
  private func wakePairedWatch(activity: String?) {
    guard WCSession.isSupported(), WCSession.default.isPaired, WCSession.default.isWatchAppInstalled else { return }
    guard HKHealthStore.isHealthDataAvailable() else { return }
    let config = HKWorkoutConfiguration()
    config.activityType = activity == "boxing" ? .boxing : .traditionalStrengthTraining
    config.locationType = .indoor
    HKHealthStore().startWatchApp(with: config) { _, error in
      if error != nil {
        // The phone workout continues. The watch can still open from the start message.
      }
    }
  }

  private func send(_ payload: [String: Any], type: String) {
    guard WCSession.isSupported(), WCSession.default.isPaired else { return }
    var message = payload
    message["type"] = type
    guard WCSession.default.activationState == .activated else {
      pending.removeAll { ($0["type"] as? String) == type }
      pending.append(message)
      return
    }
    deliver(message)
  }

  private func deliver(_ message: [String: Any]) {
    try? WCSession.default.updateApplicationContext(message)
    if WCSession.default.isReachable {
      WCSession.default.sendMessage(message, replyHandler: nil, errorHandler: nil)
    } else {
      WCSession.default.transferUserInfo(message)
    }
  }

  private func flushPending() {
    guard WCSession.default.activationState == .activated, WCSession.default.isPaired else { return }
    let queued = pending
    pending.removeAll()
    queued.forEach(deliver)
  }

  func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
    DispatchQueue.main.async { self.flushPending() }
  }
  func sessionDidBecomeInactive(_ session: WCSession) {}
  func sessionDidDeactivate(_ session: WCSession) {
    session.activate()
  }

  func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
    forward(message)
  }

  func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
    forward(applicationContext)
  }

  func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
    forward(userInfo)
  }

  private func forward(_ message: [String: Any]) {
    DispatchQueue.main.async {
      self.channel?.invokeMethod("watchEvent", arguments: message)
    }
  }
}
