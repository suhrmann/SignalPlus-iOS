//
// Fork addition (not part of upstream Signal-iOS).
// SPDX-License-Identifier: AGPL-3.0-only
//

import SignalServiceKit
import SignalUI
import UIKit

/// Settings → Push Notifications (Signal+): the self-hosted push server.
final class SignalPlusPushSettingsViewController: OWSTableViewController2 {

    static var title: String {
        localized("PUSH_TITLE", "Push Server")
    }

    private var status: SignalPlusPushManager.Status?
    private var isLoadingStatus = false

    override func viewDidLoad() {
        super.viewDidLoad()
        title = Self.title
        updateTableContents()
        reloadStatus()
    }

    private func reloadStatus() {
        guard SignalPlusPushStore.pushDevice != nil else {
            status = nil
            updateTableContents()
            return
        }
        isLoadingStatus = true
        updateTableContents()
        Task { @MainActor in
            status = await SignalPlusPushManager.shared.status()
            isLoadingStatus = false
            updateTableContents()
        }
    }

    private func updateTableContents() {
        let contents = OWSTableContents()
        contents.add(buildServerSection())
        contents.add(buildPushSection())
        if SignalPlusPushStore.pushDevice != nil {
            contents.add(buildStatusSection())
        }
        self.contents = contents
    }

    // MARK: - Sections

    private func buildServerSection() -> OWSTableSection {
        let section = OWSTableSection()
        section.headerTitle = Self.localized("PUSH_SERVER_HEADER", "Server")

        section.add(.disclosureItem(
            withText: Self.localized("PUSH_SERVER_URL", "Address"),
            accessoryText: SignalPlusPushStore.serverURL?.host ?? Self.localized("PUSH_NOT_SET", "Not Set"),
            actionBlock: { [weak self] in self?.editServerURL() },
        ))
        section.add(.disclosureItem(
            withText: Self.localized("PUSH_REGISTRATION_TOKEN", "Registration Token"),
            accessoryText: SignalPlusPushStore.registrationToken == nil
                ? Self.localized("PUSH_NOT_SET", "Not Set")
                : Self.localized("PUSH_TOKEN_SET", "Set"),
            actionBlock: { [weak self] in self?.editRegistrationToken() },
        ))
        section.footerTitle = Self.localized(
            "PUSH_SERVER_FOOTER",
            "Your own Signal+ push server (https). The registration token is in its configuration.",
        )
        return section
    }

    private func buildPushSection() -> OWSTableSection {
        let section = OWSTableSection()
        section.add(.switch(
            withText: Self.localized("PUSH_ENABLE", "Push Notifications"),
            isOn: { SignalPlusPushStore.isEnabled },
            isEnabled: { SignalPlusPushStore.isEnabled || Self.isConfigured },
            actionBlock: { [weak self] sender in
                if sender.isOn {
                    self?.enable()
                } else {
                    self?.confirmDisable()
                }
            },
        ))
        section.footerTitle = Self.localized(
            "PUSH_FOOTER",
            "Signal only sends push notifications to its own app. Signal+ links an extra device “Signal+ Push” "
                + "to your account. Your server watches it for new messages and wakes this app, which then fetches "
                + "them from Signal. The server cannot read your messages, but it learns when you receive them.",
        )
        return section
    }

    private func buildStatusSection() -> OWSTableSection {
        let section = OWSTableSection()
        section.headerTitle = Self.localized("PUSH_STATUS_HEADER", "Status")

        if let deviceId = SignalPlusPushStore.pushDevice?.deviceId {
            section.add(.label(
                withText: Self.localized("PUSH_DEVICE", "Linked Device"),
                accessoryText: "\(SignalPlusPushManager.deviceName) (\(deviceId))",
                accessoryType: .none,
            ))
        }

        if isLoadingStatus {
            section.add(.label(
                withText: Self.localized("PUSH_STATE", "Server"),
                accessoryText: "…",
                accessoryType: .none,
            ))
        } else if let error = status?.error {
            section.add(.label(
                withText: Self.localized("PUSH_STATE", "Server"),
                accessoryText: Self.localized("PUSH_STATE_ERROR", "Error"),
                accessoryType: .none,
            ))
            section.footerTitle = Self.message(for: error)
        } else if let registration = status?.registration {
            section.add(.label(
                withText: Self.localized("PUSH_STATE", "Server"),
                accessoryText: Self.displayName(forState: registration.state),
                accessoryType: .none,
            ))
            section.add(.label(
                withText: Self.localized("PUSH_LAST_PUSH", "Last Push"),
                accessoryText: Self.format(timestamp: registration.lastPushAt),
                accessoryType: .none,
            ))
            section.add(.label(
                withText: Self.localized("PUSH_LAST_PING", "Last Check by MollySocket"),
                accessoryText: Self.format(timestamp: registration.lastPingAt),
                accessoryType: .none,
            ))
        }

        if SignalPlusPushStore.isEnabled {
            section.add(.actionItem(withText: Self.localized("PUSH_SEND_TEST", "Send Test Push")) { [weak self] in
                self?.register(sendTestPush: true)
            })
        }
        section.add(.actionItem(withText: Self.localized("PUSH_REFRESH", "Refresh")) { [weak self] in
            self?.reloadStatus()
        })
        return section
    }

    // MARK: - Actions

    private static var isConfigured: Bool {
        SignalPlusPushStore.serverURL != nil && SignalPlusPushStore.registrationToken != nil
    }

    private func editServerURL() {
        promptForText(
            title: Self.localized("PUSH_SERVER_URL", "Address"),
            message: Self.localized("PUSH_SERVER_URL_PROMPT", "For example https://push.example.org"),
            text: SignalPlusPushStore.serverURL?.absoluteString,
            isSecure: false,
        ) { [weak self] text in
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                SignalPlusPushStore.serverURL = nil
            } else if
                let url = URL(string: trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed),
                url.scheme?.lowercased() == "https",
                url.host?.isEmpty == false
            {
                SignalPlusPushStore.serverURL = url
                SignalPlusPushStore.lastRegistration = nil
            } else {
                OWSActionSheets.showErrorAlert(
                    message: Self.localized("PUSH_SERVER_URL_INVALID", "Enter an https address."),
                    fromViewController: self,
                )
            }
            self?.updateTableContents()
        }
    }

    private func editRegistrationToken() {
        promptForText(
            title: Self.localized("PUSH_REGISTRATION_TOKEN", "Registration Token"),
            message: nil,
            text: nil,
            isSecure: true,
        ) { [weak self] text in
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            SignalPlusPushStore.registrationToken = trimmed.isEmpty ? nil : trimmed
            self?.updateTableContents()
        }
    }

    private func promptForText(
        title: String,
        message: String?,
        text: String?,
        isSecure: Bool,
        completion: @escaping (String) -> Void,
    ) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = text
            field.isSecureTextEntry = isSecure
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.keyboardType = isSecure ? .default : .URL
        }
        alert.addAction(UIAlertAction(title: CommonStrings.cancelButton, style: .cancel))
        alert.addAction(UIAlertAction(title: CommonStrings.saveButton, style: .default) { [weak alert] _ in
            completion(alert?.textFields?.first?.text ?? "")
        })
        present(alert, animated: true)
    }

    private func enable() {
        register(sendTestPush: true)
    }

    private func register(sendTestPush: Bool) {
        Task { @MainActor in
            do {
                let registration = try await ModalActivityIndicatorViewController.presentAndPropagateResult(
                    from: self,
                    wrappedAsyncBlock: { try await SignalPlusPushManager.shared.enable(sendTestPush: sendTestPush) },
                )
                if registration.pingReceived == false {
                    OWSActionSheets.showActionSheet(
                        title: Self.title,
                        message: Self.localized(
                            "PUSH_NO_PING",
                            "MollySocket accepted the device, but its test notification did not reach the push server. "
                                + "Check MOLLY_ALLOWED_ENDPOINTS on the server.",
                        ),
                        fromViewController: self,
                    )
                } else if let testPush = registration.testPush, testPush != "delivered" {
                    OWSActionSheets.showErrorAlert(
                        message: Self.format(
                            "PUSH_TEST_FAILED",
                            "Registered, but APNs did not accept the test push (%@). Check the server's APNs key and environment.",
                            testPush,
                        ),
                        fromViewController: self,
                    )
                }
            } catch {
                Logger.warn("Signal+ push: enabling failed: \(error)")
                if SignalPlusPushStore.pushDevice == nil {
                    SignalPlusPushStore.isEnabled = false
                }
                OWSActionSheets.showErrorAlert(message: Self.message(for: error), fromViewController: self)
            }
            reloadStatus()
        }
    }

    private func confirmDisable() {
        OWSActionSheets.showConfirmationAlert(
            title: Self.localized("PUSH_DISABLE_TITLE", "Turn Off Push Notifications?"),
            message: Self.localized(
                "PUSH_DISABLE_MESSAGE",
                "The device “Signal+ Push” will be unlinked. Signal+ then only receives messages while it is open.",
            ),
            proceedTitle: Self.localized("PUSH_DISABLE_CONFIRM", "Turn Off"),
            proceedStyle: .destructive,
            proceedAction: { [weak self] _ in self?.disable() },
            fromViewController: self,
            dismissalDelegate: self,
        )
    }

    private func disable() {
        Task { @MainActor in
            do {
                try await ModalActivityIndicatorViewController.presentAndPropagateResult(
                    from: self,
                    wrappedAsyncBlock: { try await SignalPlusPushManager.shared.disable() },
                )
            } catch {
                Logger.warn("Signal+ push: disabling failed: \(error)")
                OWSActionSheets.showErrorAlert(message: Self.message(for: error), fromViewController: self)
            }
            reloadStatus()
        }
    }

    // MARK: - Strings

    private static func message(for error: Error) -> String {
        switch error {
        case SignalPlusPushManager.PushError.notConfigured:
            return localized("PUSH_ERROR_NOT_CONFIGURED", "Enter the server address and registration token first.")
        case SignalPlusPushManager.PushError.notPrimaryDevice:
            return localized("PUSH_ERROR_NOT_PRIMARY", "Push notifications can only be set up on your primary device.")
        case SignalPlusPushManager.PushError.deviceLimitExceeded:
            return localized(
                "PUSH_ERROR_DEVICE_LIMIT",
                "You have linked the maximum number of devices. Unlink one and try again.",
            )
        case SignalPlusPushManager.PushError.pushNotSupported:
            return localized("PUSH_ERROR_NOT_SUPPORTED", "This device cannot receive push notifications.")
        case SignalPlusPushManager.PushError.missingIdentityKey, SignalPlusPushManager.PushError.linkingFailed:
            return localized("PUSH_ERROR_LINKING", "Linking the device “Signal+ Push” failed. Try again later.")
        case SignalPlusPushGateway.GatewayError.server(let status, let code):
            switch code {
            case "invalid_registration_token":
                return localized("PUSH_ERROR_TOKEN", "The server rejected the registration token.")
            case "not_registered":
                return localized(
                    "PUSH_ERROR_NOT_REGISTERED",
                    "The push server does not know this device. Turn push notifications off and on again.",
                )
            case "account_not_allowed":
                return localized("PUSH_ERROR_ACCOUNT", "The server does not accept this Signal account.")
            case "mollysocket_connection_disabled":
                return localized(
                    "PUSH_ERROR_DISABLED",
                    "Signal no longer accepts the device “Signal+ Push” (was it unlinked?). "
                        + "Turn push notifications off and on again to link a new one.",
                )
            case "mollysocket_unavailable", "mollysocket_error", "mollysocket_rejects_endpoint":
                return format("PUSH_ERROR_MOLLYSOCKET", "The push server cannot use MollySocket (%@).", code)
            default:
                return format("PUSH_ERROR_SERVER", "The push server answered with an error (%@).", "\(status) \(code)")
            }
        case let error as URLError:
            return format("PUSH_ERROR_NETWORK", "The push server is not reachable (%@).", error.localizedDescription)
        default:
            return format("PUSH_ERROR_OTHER", "Something went wrong (%@).", "\(error)")
        }
    }

    private static func displayName(forState state: String) -> String {
        switch state {
        case "active":
            return localized("PUSH_STATE_ACTIVE", "Active")
        case "apns_unregistered":
            return localized("PUSH_STATE_APNS_UNREGISTERED", "Token Expired")
        default:
            return state
        }
    }

    private static func format(timestamp: Int64?) -> String {
        guard let timestamp else { return localized("PUSH_NEVER", "Never") }
        let date = Date(timeIntervalSince1970: TimeInterval(timestamp))
        return DateFormatter.localizedString(from: date, dateStyle: .short, timeStyle: .short)
    }

    private static func localized(_ key: String, _ english: String) -> String {
        OWSLocalizedString(
            "SIGNALPLUS_" + key,
            tableName: "SignalPlus",
            value: english,
            comment: "Signal+ fork: push server settings.",
        )
    }

    private static func format(_ key: String, _ english: String, _ argument: String) -> String {
        String.nonPluralLocalizedStringWithFormat(localized(key, english), argument)
    }
}

extension SignalPlusPushSettingsViewController: SheetDismissalDelegate {
    /// Restores the switch when the confirmation is cancelled.
    func didDismissPresentedSheet() {
        updateTableContents()
    }
}
