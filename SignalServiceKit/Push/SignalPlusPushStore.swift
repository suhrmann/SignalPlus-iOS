//
// Fork addition (not part of upstream Signal-iOS).
// SPDX-License-Identifier: AGPL-3.0-only
//

import Foundation

/// Persistent state of Signal+ push: the push server, its registration token
/// and the extra linked device ("Signal+ Push") whose queue MollySocket watches.
///
/// Secrets (registration token, device password) live in the keychain;
/// everything else in the app group's user defaults. Both are shared with the
/// notification service extension, which asks the server to wake the app for
/// incoming calls.
public enum SignalPlusPushStore {

    /// The linked device created for MollySocket. Its password is handed to the
    /// push server once per registration and otherwise only kept here.
    public struct PushDevice: Codable, Equatable {
        public let deviceId: UInt32
        public let password: String

        public init(deviceId: UInt32, password: String) {
            self.deviceId = deviceId
            self.password = password
        }
    }

    /// What the app last registered, to skip redundant registrations.
    public struct LastRegistration: Codable, Equatable {
        public let serverURL: String
        public let apnsToken: String
        public let apnsEnvironment: String
        /// Set when the server supports waking the app for calls and the app
        /// had a VoIP token; missing in registrations from older versions.
        public let apnsVoipToken: String?
        /// Whether the server offered `call_wake`; `nil` in registrations
        /// from older versions.
        public let callWakeSupported: Bool?
        public let date: Date

        public init(
            serverURL: String,
            apnsToken: String,
            apnsEnvironment: String,
            apnsVoipToken: String?,
            callWakeSupported: Bool,
            date: Date,
        ) {
            self.serverURL = serverURL
            self.apnsToken = apnsToken
            self.apnsEnvironment = apnsEnvironment
            self.apnsVoipToken = apnsVoipToken
            self.callWakeSupported = callWakeSupported
            self.date = date
        }
    }

    private enum Key {
        static let serverURL = "SignalPlusPush.serverURL"
        static let isEnabled = "SignalPlusPush.isEnabled"
        static let lastRegistration = "SignalPlusPush.lastRegistration"
        static let voipToken = "SignalPlusPush.voipToken"
        static let keychainService = "SignalPlusPush"
        static let registrationToken = "registrationToken"
        static let pushDevice = "pushDevice"
    }

    private static var defaults: UserDefaults { CurrentAppContext().appUserDefaults() }

    private static let keychain: KeychainStorage = KeychainStorageImpl(
        isUsingProductionService: TSConstants.isUsingProductionService,
    )

    // MARK: - Settings

    public static var serverURL: URL? {
        get { defaults.string(forKey: Key.serverURL).flatMap(URL.init(string:)) }
        set { defaults.set(newValue?.absoluteString, forKey: Key.serverURL) }
    }

    public static var isEnabled: Bool {
        get { defaults.bool(forKey: Key.isEnabled) }
        set { defaults.set(newValue, forKey: Key.isEnabled) }
    }

    public static var registrationToken: String? {
        get { keychainString(Key.registrationToken) }
        set { setKeychainString(newValue, for: Key.registrationToken) }
    }

    public static var pushDevice: PushDevice? {
        get {
            guard let data = try? keychain.dataValue(service: Key.keychainService, key: Key.pushDevice) else { return nil }
            return try? JSONDecoder().decode(PushDevice.self, from: data)
        }
        set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) {
                try? keychain.setDataValue(data, service: Key.keychainService, key: Key.pushDevice)
            } else {
                try? keychain.removeValue(service: Key.keychainService, key: Key.pushDevice)
            }
        }
    }

    public static var lastRegistration: LastRegistration? {
        get {
            guard let data = defaults.data(forKey: Key.lastRegistration) else { return nil }
            return try? JSONDecoder().decode(LastRegistration.self, from: data)
        }
        set { defaults.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: Key.lastRegistration) }
    }

    /// The app's PushKit (VoIP) token, hex-encoded, as PushKit last reported it.
    public static var voipToken: String? {
        get { defaults.string(forKey: Key.voipToken) }
        set { defaults.set(newValue, forKey: Key.voipToken) }
    }

    /// Whether the server can wake the app for an incoming call: push is on
    /// and the last registration included a VoIP token.
    public static var canWakeAppForCalls: Bool {
        isEnabled && serverURL != nil && pushDevice != nil && lastRegistration?.apnsVoipToken != nil
    }

    // MARK: - Keychain helpers

    private static func keychainString(_ key: String) -> String? {
        guard let data = try? keychain.dataValue(service: Key.keychainService, key: key) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func setKeychainString(_ value: String?, for key: String) {
        if let value, !value.isEmpty {
            try? keychain.setDataValue(Data(value.utf8), service: Key.keychainService, key: key)
        } else {
            try? keychain.removeValue(service: Key.keychainService, key: key)
        }
    }
}
