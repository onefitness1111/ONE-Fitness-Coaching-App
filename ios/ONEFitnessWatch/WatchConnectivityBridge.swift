import Foundation
import WatchConnectivity

@MainActor
final class WatchConnectivityBridge: NSObject, WCSessionDelegate {
    static let shared = WatchConnectivityBridge()
    weak var store: WatchSessionStore?

    func activate() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func sendFinish(attemptId: String) {
        guard WCSession.default.activationState == .activated else { return }
        let payload: [String: Any] = [
            "type": "finish",
            "attemptId": attemptId,
            "clientId": store?.clientId ?? "",
        ]
        try? WCSession.default.updateApplicationContext(payload)
        if WCSession.default.isReachable {
            WCSession.default.sendMessage(payload, replyHandler: nil, errorHandler: nil)
        } else {
            WCSession.default.transferUserInfo(payload)
        }
    }

    func sendSession() {
        guard WCSession.default.activationState == .activated else { return }
        guard let store else { return }
        let payload: [String: Any] = [
            "type": "session",
            "clientId": store.clientId,
            "attemptId": store.engine.attempt?.id ?? "",
            "dayId": store.engine.day?.id ?? "",
            "programId": store.engine.program?.id ?? "",
            "exerciseIndex": store.engine.exerciseIndex,
            "phase": store.engine.phase.rawValue,
        ]
        try? WCSession.default.updateApplicationContext(payload)
        if WCSession.default.isReachable {
            WCSession.default.sendMessage(payload, replyHandler: nil, errorHandler: nil)
        }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {}

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        handle(applicationContext)
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        handle(message)
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        handle(userInfo)
    }

    nonisolated private static func prefs(from raw: Any?) -> WeightLoggingPrefs? {
        guard let dict = raw as? [String: Any] else { return nil }
        return WeightLoggingPrefs(
            unit: (dict["unit"] as? String) == "kg" ? .kg : .lbs,
            barbell: (dict["barbell"] as? String) == "addedToBar" ? .addedToBar : .totalIncludingBar,
            dumbbell: (dict["dumbbell"] as? String) == "perDumbbell" ? .perDumbbell : .totalWeight,
            barWeightLb: (dict["barWeightLb"] as? NSNumber)?.doubleValue ?? 45,
            ezBarWeightLb: (dict["ezBarWeightLb"] as? NSNumber)?.doubleValue ?? 20
        )
    }

    nonisolated private func handle(_ message: [String: Any]) {
        let type = message["type"] as? String ?? ""
        Task { @MainActor in
            guard let store = WatchConnectivityBridge.shared.store else { return }
            if type == "auth" {
                store.applyAuth(
                    clientId: message["clientId"] as? String ?? "",
                    accessToken: message["accessToken"] as? String ?? "",
                    prefs: Self.prefs(from: message["prefs"])
                )
            } else if type == "signOut" {
                store.clearSession()
            } else if type == "finish" {
                store.applyRemoteFinish(
                    attemptId: message["attemptId"] as? String ?? "",
                    senderClientId: message["clientId"] as? String ?? ""
                )
            } else if type == "start" {
                store.applyRemoteStart(
                    programId: message["programId"] as? String ?? "",
                    dayId: message["dayId"] as? String ?? "",
                    attemptId: message["attemptId"] as? String ?? UUID().uuidString,
                    senderClientId: message["clientId"] as? String ?? ""
                )
            } else if type == "programs",
                      WatchSyncCoordinator.acceptMessage(
                        senderClientId: message["clientId"] as? String ?? "",
                        currentClientId: store.clientId
                      ),
                      let data = message["programs"] as? Data,
                      let programs = try? JSONDecoder().decode([SavedProgram].self, from: data) {
                store.applyPrograms(programs)
            }
        }
    }
}
