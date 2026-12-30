import Flutter
import Foundation
import HealthKit
import WatchConnectivity

/// Phone side of the watch companion. No-ops when Watch Connectivity is
/// unavailable. Does not change workout logging on the iPhone.
final class WatchBridge: NSObject, WCSessionDelegate, FlutterStreamHandler {
  static let shared = WatchBridge()
  private var channel: FlutterMethodChannel?
  private var eventSink: FlutterEventSink?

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
    if #available(iOS 17.0, *) {
      HKHealthStore().workoutSessionMirroringStartHandler = { _ in
        // Mirroring is accepted so a watch workout can wake the phone.
        // The existing iPhone logging screen stays the source of truth.
      }
    }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "authorizeWatch":
      send(call.arguments as? [String: Any] ?? [:], type: "auth")
      result(nil)
    case "startWorkout":
      send(call.arguments as? [String: Any] ?? [:], type: "start")
      result(nil)
    case "syncPrograms":
      send(call.arguments as? [String: Any] ?? [:], type: "programs")
      result(nil)
    case "isWatchAvailable":
      result(WCSession.isSupported() && WCSession.default.isPaired)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func send(_ payload: [String: Any], type: String) {
    guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
    var message = payload
    message["type"] = type
    try? WCSession.default.updateApplicationContext(message)
    if WCSession.default.isReachable {
      WCSession.default.sendMessage(message, replyHandler: nil, errorHandler: nil)
    } else {
      WCSession.default.transferUserInfo(message)
    }
  }

  func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {}
  func sessionDidBecomeInactive(_ session: WCSession) {}
  func sessionDidDeactivate(_ session: WCSession) {
    session.activate()
  }

  func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
    DispatchQueue.main.async {
      self.channel?.invokeMethod("watchEvent", arguments: message)
    }
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    eventSink = events
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    eventSink = nil
    return nil
  }
}
