import Foundation

/// How a watch HTTP response should be treated. A 2xx is the only success.
/// 401 waits for a new phone token. 403 and other permanent 4xx quarantine
/// that one operation so it cannot block the rest of the queue. 5xx retries.
public enum HTTPOutcome: String, Equatable, Sendable {
    case success
    case unauthorized
    case forbidden
    case missingFunction
    case rejected
    case server
    case network

    public var isSuccess: Bool { self == .success }

    /// Keep the operation and retry later.
    public var shouldRetry: Bool {
        switch self {
        case .unauthorized, .server, .network, .missingFunction:
            return true
        case .success, .rejected:
            return false
        case .forbidden:
            return false
        }
    }

    /// Drop this operation from the live queue without treating it as saved.
    /// A 403 while watch sync is on is one forbidden operation. Retrying it
    /// forever would block every later set. Callers keep the queue intact
    /// when capability is off, before any send.
    public var shouldQuarantine: Bool {
        self == .rejected || self == .forbidden
    }

    public static func classify(status: Int, body: String) -> HTTPOutcome {
        if (200..<300).contains(status) { return .success }
        if status == 401 { return .unauthorized }
        if status == 403 { return .forbidden }
        // Watch RPC authorization failures come back as HTTP 400 / P0001.
        if status == 400 && (body.contains("P0001") || body.contains("Not allowed")) {
            return .forbidden
        }
        if status == 429 { return .server }
        if status == 404 || body.contains("PGRST202") || body.contains("Could not find the function") {
            return .missingFunction
        }
        if status >= 500 { return .server }
        if status == 0 { return .network }
        return .rejected
    }
}

public struct BackendFailure: Error, Equatable, Sendable {
    public var outcome: HTTPOutcome
    public var status: Int
    public var body: String

    public init(outcome: HTTPOutcome, status: Int = 0, body: String = "") {
        self.outcome = outcome
        self.status = status
        self.body = body
    }
}
