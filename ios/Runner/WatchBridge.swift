import Flutter
import Foundation
import WatchConnectivity

/// Phone side of the watch companion. No-ops when Watch Connectivity is
/// unavailable or no watch is paired. Does not change iPhone workout logging.
final class WatchBridge: NSObject, WCSessionDelegate {
  static let shared = WatchBridge()
  private var channel: FlutterMethodChannel?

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
    guard WCSession.isSupported(),
          WCSession.default.activationState == .activated,
          WCSession.default.isPaired else { return }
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
    // Phone logging stays the source of truth. Incoming watch state is ignored
    // so a paired watch cannot change the iPhone workout screen.
  }
}
