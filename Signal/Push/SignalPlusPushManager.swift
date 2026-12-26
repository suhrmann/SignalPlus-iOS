//
// Fork addition (not part of upstream Signal-iOS).
// SPDX-License-Identifier: AGPL-3.0-only
//

import Foundation
import LibSignalClient
import SignalServiceKit

/// Push notifications for Signal+ through a self-hosted Signal+ push gateway
/// (`signalplus-push`).
///
/// Signal's servers only push to Signal's own app, so this build cannot
/// receive their APNs pushes. Instead the primary device links one extra
/// device, "Signal+ Push", that only fetches messages. MollySocket keeps a
/// connection open with that device's credentials and tells the gateway when
/// an urgent message arrives; the gateway sends an APNs push to this app, and
/// the notification service extension fetches and shows the message as usual.
///
/// MollySocket never sees message contents: the push device has no keys to
/// decrypt them, and senders' messages for it are dropped after delivery.
@MainActor
final class SignalPlusPushManager {

    static let shared = SignalPlusPushManager()

    static let deviceName = "Signal+ Push"

    enum PushError: Error {
        case notPrimaryDevice
        case notConfigured
        case notEnabled
        case missingIdentityKey
        case deviceLimitExceeded
        case linkingFailed(Error?)
        case pushNotSupported
    }

    struct Status {
        let deviceId: UInt32?
        let registration: SignalPlusPushGateway.Registration?
        let error: Error?
    }

    /// Re-register at least this often, so a lost registration heals itself.
    private static let refreshInterval: TimeInterval = 24 * 60 * 60

    private var isBusy = false

    private init() {}

    // MARK: - Public

    /// Links the push device if needed and registers it with the server.
    @discardableResult
    func enable(sendTestPush: Bool) async throws -> SignalPlusPushGateway.Registration {
        let gateway = try makeGateway()
        let aci = try localAci()
        let device = try await pushDeviceLinkingIfNeeded(aci: aci)
        SignalPlusPushStore.isEnabled = true
        return try await register(
            gateway: gateway,
            credentials: .init(aci: aci, device: device),
            sendTestPush: sendTestPush,
        )
    }

    /// Unregisters from the server and unlinks the push device.
    ///
    /// Unlinking also ends MollySocket's connection: Signal rejects the
    /// credentials from then on.
    func disable() async throws {
        SignalPlusPushStore.isEnabled = false
        SignalPlusPushStore.lastRegistration = nil
        guard let device = SignalPlusPushStore.pushDevice else { return }

        if let gateway = try? makeGateway(), let aci = try? localAci() {
            do {
                try await gateway.unregister(credentials: .init(aci: aci, device: device))
            } catch {
                // The server forgets the registration once MollySocket's
                // connection fails, so this is not fatal.
                Logger.warn("Signal+ push: unregistering failed: \(error)")
            }
        }

        let deviceId = DeviceId(validating: device.deviceId)
        if let deviceId, !deviceId.isPrimary {
            try await DependenciesBridge.shared.deviceService.unlinkDevice(deviceId: deviceId)
            Logger.info("Signal+ push: unlinked push device \(deviceId)")
            _ = try? await DependenciesBridge.shared.deviceService.refreshDevices()
        }
        SignalPlusPushStore.pushDevice = nil
    }

    func status() async -> Status {
        let device = SignalPlusPushStore.pushDevice
        guard let device else { return Status(deviceId: nil, registration: nil, error: nil) }
        do {
            let gateway = try makeGateway()
            let registration = try await gateway.status(credentials: .init(aci: try localAci(), device: device))
            return Status(deviceId: device.deviceId, registration: registration, error: nil)
        } catch {
            return Status(deviceId: device.deviceId, registration: nil, error: error)
        }
    }

    /// Called on every activation: registers again when the APNs token,
    /// environment or server changed, or the last registration is old.
    func refreshIfNeeded() {
        guard
            SignalPlusPushStore.isEnabled,
            !isBusy,
            SignalPlusPushStore.pushDevice != nil,
            DependenciesBridge.shared.tsAccountManager.registrationStateWithMaybeSneakyTransaction.isRegisteredPrimaryDevice
        else { return }

        Task {
            isBusy = true
            defer { isBusy = false }
            do {
                let gateway = try makeGateway()
                guard let device = SignalPlusPushStore.pushDevice else { return }
                let token = try await apnsToken()
                let environment = Self.apnsEnvironment
                let voipToken = SignalPlusPushStore.voipToken
                if
                    let last = SignalPlusPushStore.lastRegistration,
                    last.serverURL == gateway.baseURL.absoluteString,
                    last.apnsToken == token,
                    last.apnsEnvironment == environment,
                    last.callWakeSupported != true || last.apnsVoipToken == voipToken,
                    -last.date.timeIntervalSinceNow < Self.refreshInterval
                {
                    return
                }
                let reason = Self.refreshReason(
                    last: SignalPlusPushStore.lastRegistration,
                    serverURL: gateway.baseURL.absoluteString,
                    token: token,
                    environment: environment,
                    voipToken: voipToken,
                )
                Logger.info("Signal+ push: refreshing the registration: \(reason)")
                _ = try await register(
                    gateway: gateway,
                    credentials: .init(aci: try localAci(), device: device),
                    sendTestPush: false,
                )
            } catch {
                Logger.warn("Signal+ push: refreshing the registration failed: \(error)")
            }
        }
    }

    /// Why a registration is renewed, for the push log. Never logs the token itself.
    private static func refreshReason(
        last: SignalPlusPushStore.LastRegistration?,
        serverURL: String,
        token: String,
        environment: String,
        voipToken: String?,
    ) -> String {
        guard let last else { return "no registration yet" }
        var reasons = [String]()
        if last.serverURL != serverURL { reasons.append("server changed") }
        if last.apnsToken != token { reasons.append("APNs token changed") }
        if last.callWakeSupported == true, last.apnsVoipToken != voipToken { reasons.append("VoIP token changed") }
        if last.apnsEnvironment != environment { reasons.append("APNs environment changed to \(environment)") }
        if -last.date.timeIntervalSinceNow >= refreshInterval { reasons.append("last one older than 24 h") }
        return reasons.joined(separator: ", ")
    }

    // MARK: - Registration

    private func register(
        gateway: SignalPlusPushGateway,
        credentials: SignalPlusPushGateway.Credentials,
        sendTestPush: Bool,
    ) async throws -> SignalPlusPushGateway.Registration {
        let token = try await apnsToken()
        let environment = Self.apnsEnvironment
        let callWakeSupported = await Self.supportsCallWake(gateway)
        let voipToken = callWakeSupported ? SignalPlusPushStore.voipToken : nil
        let registration = try await gateway.register(
            credentials: credentials,
            apnsToken: token,
            apnsEnvironment: environment,
            apnsVoipToken: voipToken,
            sendTestPush: sendTestPush,
        )
        SignalPlusPushStore.lastRegistration = .init(
            serverURL: gateway.baseURL.absoluteString,
            apnsToken: token,
            apnsEnvironment: environment,
            apnsVoipToken: voipToken,
            callWakeSupported: callWakeSupported,
            date: Date(),
        )
        Logger.info(
            "Signal+ push: registered (APNs \(environment)): state \(registration.state), "
                + "MollySocket ping \(registration.pingReceived.map { "\($0)" } ?? "-"), "
                + "test push \(registration.testPush ?? "-"), "
                + "calls \(callWakeSupported ? (voipToken == nil ? "no VoIP token" : "on") : "not supported by the server")",
        )
        return registration
    }

    /// Whether the gateway can wake the app for calls. Older gateways have no
    /// feature list; a failed lookup counts as "no", the next refresh asks again.
    private static func supportsCallWake(_ gateway: SignalPlusPushGateway) async -> Bool {
        do {
            return try await gateway.features().contains(SignalPlusPushGateway.callWakeFeature)
        } catch {
            return false
        }
    }

    /// PushKit reported a new VoIP token.
    func didUpdateVoipToken(_ token: String?) {
        guard SignalPlusPushStore.voipToken != token else { return }
        SignalPlusPushStore.voipToken = token
        Logger.info("Signal+ push: VoIP token \(token == nil ? "removed" : "updated")")
        refreshIfNeeded()
    }

    private func makeGateway() throws -> SignalPlusPushGateway {
        guard
            let url = SignalPlusPushStore.serverURL,
            let token = SignalPlusPushStore.registrationToken
        else { throw PushError.notConfigured }
        return SignalPlusPushGateway(baseURL: url, registrationToken: token)
    }

    private func localAci() throws -> Aci {
        let tsAccountManager = DependenciesBridge.shared.tsAccountManager
        guard
            tsAccountManager.registrationStateWithMaybeSneakyTransaction.isRegisteredPrimaryDevice,
            let localIdentifiers = tsAccountManager.localIdentifiersWithMaybeSneakyTransaction
        else { throw PushError.notPrimaryDevice }
        return localIdentifiers.aci
    }

    private func apnsToken() async throws -> String {
        do {
            return try await AppEnvironment.shared.pushRegistrationManagerRef
                .requestPushTokens(forceRotation: false)
                .apnsToken
        } catch PushRegistrationError.pushNotSupported {
            throw PushError.pushNotSupported
        }
    }

    /// `development` for builds signed with a development profile, else
    /// `production`: the APNs environment this build's tokens belong to.
    static let apnsEnvironment: String = {
        guard
            let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
            let data = try? Data(contentsOf: url),
            // The profile is a CMS envelope around a plain XML plist.
            let start = data.range(of: Data("<?xml".utf8)),
            let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
            let plist = try? PropertyListSerialization.propertyList(
                from: data[start.lowerBound..<end.upperBound],
                format: nil,
            ) as? [String: Any],
            let entitlements = plist["Entitlements"] as? [String: Any],
            let environment = entitlements["aps-environment"] as? String
        else { return "production" }
        return environment == "development" ? "development" : "production"
    }()

    // MARK: - Linking the push device

    private func pushDeviceLinkingIfNeeded(aci: Aci) async throws -> SignalPlusPushStore.PushDevice {
        if let device = SignalPlusPushStore.pushDevice {
            return device
        }
        let device = try await linkPushDevice(aci: aci)
        SignalPlusPushStore.pushDevice = device
        _ = try? await DependenciesBridge.shared.deviceService.refreshDevices()
        return device
    }

    /// Links a new device to this account, like a desktop would after
    /// scanning the QR code, but without a provisioning envelope: the device
    /// never needs the account's keys, only credentials to receive.
    ///
    /// Its prekeys are signed with the account's identity keys, as Signal
    /// requires for every device of an account.
    private func linkPushDevice(aci: Aci) async throws -> SignalPlusPushStore.PushDevice {
        let networkManager = SSKEnvironment.shared.networkManagerRef
        let verificationCode = try await DeviceProvisioningServiceImpl(networkManager: networkManager)
            .requestDeviceProvisioningCode()
            .verificationCode

        let bridge = DependenciesBridge.shared
        let (aciKeyPair, pniKeyPair, hasPhoneNumber) = SSKEnvironment.shared.databaseStorageRef.read { tx in
            (
                bridge.identityManager.identityKeyPair(for: .aci, tx: tx),
                bridge.identityManager.identityKeyPair(for: .pni, tx: tx),
                bridge.tsAccountManager.localIdentifiers(tx: tx)?.hasPhoneNumber ?? false,
            )
        }
        guard let aciKeyPair else { throw PushError.missingIdentityKey }

        let aciPreKeyBundle = bridge.preKeyManager.createPreKeysForRegistration(signedBy: aciKeyPair)
        var pniPreKeyBundle: RegistrationPreKeyBundle?
        if hasPhoneNumber {
            guard let pniKeyPair else { throw PushError.missingIdentityKey }
            pniPreKeyBundle = bridge.preKeyManager.createPreKeysForRegistration(signedBy: pniKeyPair)
        }

        let password = Randomness.generateRandomBytes(16).hexadecimalString
        let attributes = DeviceAttributes(
            fetchesMessages: true,
            registrationId: RegistrationIdGenerator.generate(),
            pniRegistrationId: pniPreKeyBundle == nil ? nil : RegistrationIdGenerator.generate(),
            name: try OWSDeviceNames.encryptDeviceName(plaintext: Self.deviceName, identityKeyPair: aciKeyPair),
            capabilities: AccountAttributes.Capabilities(hasSVRBackups: false),
        )

        let response = await ProvisioningCoordinatorImpl.Service.makeVerifySecondaryDeviceRequest(
            verificationCode: verificationCode,
            aci: aci,
            aciPreKeyBundle: aciPreKeyBundle,
            pniPreKeyBundle: pniPreKeyBundle,
            authPassword: password,
            deviceAttributes: attributes,
            apnRegistrationId: nil,
            networkManager: networkManager,
        )
        switch response {
        case .success(let result):
            guard !result.deviceId.isPrimary else {
                throw PushError.linkingFailed(nil)
            }
            Logger.info("Signal+ push: linked push device \(result.deviceId)")
            return .init(deviceId: result.deviceId.uint32Value, password: password)
        case .deviceLimitExceeded:
            throw PushError.deviceLimitExceeded
        case .obsoleteLinkedDevice:
            throw PushError.linkingFailed(nil)
        case .genericError(let error):
            throw PushError.linkingFailed(error)
        }
    }
}
