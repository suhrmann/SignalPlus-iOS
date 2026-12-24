//
// Fork addition (not part of upstream Signal-iOS).
// SPDX-License-Identifier: AGPL-3.0-only
//

import Foundation
import LibSignalClient
import SignalServiceKit

/// Client for the Signal+ push gateway's app API (`/v1/registration`).
///
/// The gateway registers the push device with MollySocket and turns
/// MollySocket's notifications into APNs pushes for this app.
struct SignalPlusPushGateway {

    /// The gateway's view of the registration.
    struct Registration: Decodable {
        let state: String
        let lastPushAt: Int64?
        let lastPingAt: Int64?
        /// Only on `PUT`: MollySocket's test notification reached the gateway.
        let pingReceived: Bool?
        /// Only on `PUT` with `send_test_push`: what APNs answered.
        let testPush: String?

        enum CodingKeys: String, CodingKey {
            case state
            case lastPushAt = "last_push_at"
            case lastPingAt = "last_ping_at"
            case pingReceived = "ping_received"
            case testPush = "test_push"
        }
    }

    enum GatewayError: Error {
        /// The gateway answered with an error code (`{"error": "<code>"}`).
        case server(status: Int, code: String)
        case invalidResponse
    }

    struct Credentials {
        let aci: Aci
        let device: SignalPlusPushStore.PushDevice
    }

    let baseURL: URL
    let registrationToken: String

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        // A registration waits for MollySocket's test notification and, when
        // asked, for a test push through APNs.
        configuration.timeoutIntervalForRequest = 90
        return URLSession(configuration: configuration)
    }()

    func register(
        credentials: Credentials,
        apnsToken: String,
        apnsEnvironment: String,
        sendTestPush: Bool,
    ) async throws -> Registration {
        let body: [String: Any] = [
            "apns_token": apnsToken,
            "apns_environment": apnsEnvironment,
            "send_test_push": sendTestPush,
        ]
        let data = try await send("PUT", credentials: credentials, body: body)
        return try decode(data)
    }

    func status(credentials: Credentials) async throws -> Registration {
        try decode(try await send("GET", credentials: credentials, body: nil))
    }

    func unregister(credentials: Credentials) async throws {
        _ = try await send("DELETE", credentials: credentials, body: nil)
    }

    // MARK: - HTTP

    private func send(_ method: String, credentials: Credentials, body: [String: Any]?) async throws -> Data {
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/registration"))
        request.httpMethod = method
        let user = "\(credentials.aci.serviceIdString).\(credentials.device.deviceId)"
        let basic = Data("\(user):\(credentials.device.password)".utf8).base64EncodedString()
        request.setValue("Basic \(basic)", forHTTPHeaderField: "Authorization")
        request.setValue(registrationToken, forHTTPHeaderField: "X-Registration-Token")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }

        // Failures are logged without credentials, tokens or account identifiers.
        let start = Date()
        func failed(_ reason: String) {
            let seconds = String(format: "%.1f", Date().timeIntervalSince(start))
            Logger.warn("Signal+ push: gateway \(method) failed after \(seconds) s: \(reason)")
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
