//
// Fork addition (not part of upstream Signal-iOS).
// SPDX-License-Identifier: AGPL-3.0-only
//

import Foundation
public import LibSignalClient

/// Client for the Signal+ push gateway's app API (`/v1/registration`,
/// `/v1/call`, `/v1/info`).
///
/// The gateway registers the push device with MollySocket and turns
/// MollySocket's notifications into APNs pushes for this app. Newer gateways
/// also send a VoIP push when the notification extension found an incoming
/// call (`call_wake`).
public struct SignalPlusPushGateway {

    /// The gateway's view of the registration.
    public struct Registration: Decodable {
        public let state: String
        public let lastPushAt: Int64?
        public let lastPingAt: Int64?
        /// Only on `PUT`: MollySocket's test notification reached the gateway.
        public let pingReceived: Bool?
        /// Only on `PUT` with `send_test_push`: what APNs answered.
        public let testPush: String?

        enum CodingKeys: String, CodingKey {
            case state
            case lastPushAt = "last_push_at"
            case lastPingAt = "last_ping_at"
            case pingReceived = "ping_received"
            case testPush = "test_push"
        }
    }

    public enum GatewayError: Error {
        /// The gateway answered with an error code (`{"error": "<code>"}`).
        case server(status: Int, code: String)
        case invalidResponse
    }

    public struct Credentials {
        public let aci: Aci
        public let device: SignalPlusPushStore.PushDevice

        public init(aci: Aci, device: SignalPlusPushStore.PushDevice) {
            self.aci = aci
            self.device = device
        }
    }

    /// Gateway feature: `POST /v1/call` and `apns_voip_token` in registrations.
    public static let callWakeFeature = "call_wake"

    public let baseURL: URL
    /// Only needed to register; the other requests authenticate with the
    /// push device's credentials alone.
    public let registrationToken: String?

    public init(baseURL: URL, registrationToken: String?) {
        self.baseURL = baseURL
        self.registrationToken = registrationToken
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        // A registration waits for MollySocket's test notification and, when
        // asked, for a test push through APNs.
        configuration.timeoutIntervalForRequest = 90
        return URLSession(configuration: configuration)
    }()

    /// Waking the app for a call is only useful within seconds.
    private static let callTimeout: TimeInterval = 5

    // MARK: - API

    /// The gateway's optional features; empty for gateways before `call_wake`.
    public func features() async throws -> Set<String> {
        let data = try await send("GET", path: "v1/info", credentials: nil, body: nil, timeout: 10)
        struct Info: Decodable { let features: [String]? }
        guard let info = try? JSONDecoder().decode(Info.self, from: data) else {
            throw GatewayError.invalidResponse
        }
        return Set(info.features ?? [])
    }

    /// - Parameter apnsVoipToken: only for gateways with `call_wake`; older
    ///   ones reject unknown fields.
    public func register(
        credentials: Credentials,
        apnsToken: String,
        apnsEnvironment: String,
        apnsVoipToken: String?,
        sendTestPush: Bool,
    ) async throws -> Registration {
        var body: [String: Any] = [
            "apns_token": apnsToken,
            "apns_environment": apnsEnvironment,
            "send_test_push": sendTestPush,
        ]
        if let apnsVoipToken {
            body["apns_voip_token"] = apnsVoipToken
        }
        let data = try await send("PUT", path: "v1/registration", credentials: credentials, body: body)
        return try decode(data)
    }

    public func status(credentials: Credentials) async throws -> Registration {
        try decode(try await send("GET", path: "v1/registration", credentials: credentials, body: nil))
    }

    public func unregister(credentials: Credentials) async throws {
        _ = try await send("DELETE", path: "v1/registration", credentials: credentials, body: nil)
    }

    /// Asks the gateway for a VoIP push that wakes the app for an incoming
    /// call. `payload` is Signal's call relay payload (a random identifier).
    public func wakeAppForCall(credentials: Credentials, payload: [String: String]) async throws {
        _ = try await send(
            "POST",
            path: "v1/call",
            credentials: credentials,
            body: ["payload": payload],
            timeout: Self.callTimeout,
        )
    }

    // MARK: - HTTP

    private func send(
        _ method: String,
        path: String,
        credentials: Credentials?,
        body: [String: Any]?,
        timeout: TimeInterval? = nil,
    ) async throws -> Data {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = method
        if let timeout {
            request.timeoutInterval = timeout
        }
        if let credentials {
            let user = "\(credentials.aci.serviceIdString).\(credentials.device.deviceId)"
            let basic = Data("\(user):\(credentials.device.password)".utf8).base64EncodedString()
            request.setValue("Basic \(basic)", forHTTPHeaderField: "Authorization")
        }
        if let registrationToken {
            request.setValue(registrationToken, forHTTPHeaderField: "X-Registration-Token")
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }

        // Failures are logged without credentials, tokens or account identifiers.
        let start = Date()
        func failed(_ reason: String) {
            let seconds = String(format: "%.1f", Date().timeIntervalSince(start))
            Logger.warn("Signal+ push: gateway \(method) \(path) failed after \(seconds) s: \(reason)")
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await Self.session.data(for: request)
        } catch {
            failed(error.localizedDescription)
            throw error
        }
        guard let http = response as? HTTPURLResponse else {
            failed("no HTTP response")
            throw GatewayError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            let code = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            failed("HTTP \(http.statusCode) \(code ?? "")")
            throw GatewayError.server(status: http.statusCode, code: code ?? "http_\(http.statusCode)")
        }
        return data
    }

    private func decode(_ data: Data) throws -> Registration {
        do {
            return try JSONDecoder().decode(Registration.self, from: data)
        } catch {
            throw GatewayError.invalidResponse
        }
    }
}
