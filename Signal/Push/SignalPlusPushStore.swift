//
// Fork addition (not part of upstream Signal-iOS).
// SPDX-License-Identifier: AGPL-3.0-only
//

import Foundation
import SignalServiceKit

/// Persistent state of Signal+ push: the push server, its registration token
/// and the extra linked device ("Signal+ Push") whose queue MollySocket watches.
///
/// Secrets (registration token, device password) live in the keychain;
/// everything else in the app's user defaults.
enum SignalPlusPushStore {

    /// The linked device created for MollySocket. Its password is handed to the
    /// push server once per registration and otherwise only kept here.
    struct PushDevice: Codable, Equatable {
        let deviceId: UInt32
        let password: String
    }

    /// What the app last registered, to skip redundant registrations.
    struct LastRegistration: Codable, Equatable {
        let serverURL: String
        let apnsToken: String
        let apnsEnvironment: String
        let date: Date
    }

    private enum Key {
        static let serverURL = "SignalPlusPush.serverURL"
        static let isEnabled = "SignalPlusPush.isEnabled"
        static let lastRegistration = "SignalPlusPush.lastRegistration"
        static let keychainService = "SignalPlusPush"
        static let registrationToken = "registrationToken"
        static let pushDevice = "pushDevice"
    }

    private static var defaults: UserDefaults { CurrentAppContext().appUserDefaults() }

    private static let keychain: KeychainStorage = KeychainStorageImpl(
        isUsingProductionService: TSConstants.isUsingProductionService,
    )

    // MARK: - Settings

    static var serverURL: URL? {
        get { defaults.string(forKey: Key.serverURL).flatMap(URL.init(string:)) }
        set { defaults.set(newValue?.absoluteString, forKey: Key.serverURL) }
    }

    static var isEnabled: Bool {
        get { defaults.bool(forKey: Key.isEnabled) }
        set { defaults.set(newValue, forKey: Key.isEnabled) }
    }

    static var registrationToken: String? {
        get { keychainString(Key.registrationToken) }
        set { setKeychainString(newValue, for: Key.registrationToken) }
    }

    static var pushDevice: PushDevice? {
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

    static var lastRegistration: LastRegistration? {
        get {
            guard let data = defaults.data(forKey: Key.lastRegistration) else { return nil }
            return try? JSONDecoder().decode(LastRegistration.self, from: data)
        }
        set { defaults.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: Key.lastRegistration) }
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
