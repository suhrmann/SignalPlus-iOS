//
// Fork addition (not part of upstream Signal-iOS).
// SPDX-License-Identifier: AGPL-3.0-only
//

public import LibSignalClient
import UserNotifications

/// Rings for incoming calls when iOS refuses the notification extension's
/// handoff to the app.
///
/// Official Signal hands a decrypted call offer to the app with
/// `CXProvider.reportNewIncomingVoIPPushPayload`, which needs Apple's
/// `com.apple.developer.usernotifications.filtering` entitlement. Without it,
/// the extension asks the Signal+ push gateway for a VoIP push carrying the
/// same payload; the app's PushKit handler then rings as usual. Only the
/// extension knows that a push was a call, so the gateway can't do this alone.
/// If the gateway can't help, a notification at least tells about the call.
public enum SignalPlusCallWake {

    public struct Caller {
        public let aci: Aci
        public let threadUniqueId: String?
        /// `nil` when notifications hide names.
        public let displayName: String?

        public init(aci: Aci, threadUniqueId: String?, displayName: String?) {
            self.aci = aci
            self.threadUniqueId = threadUniqueId
            self.displayName = displayName
        }
    }

    /// Call after `reportNewIncomingVoIPPushPayload` failed.
    public static func ring(payload: [String: String], caller: Caller) async {
        if await wakeAppThroughGateway(payload: payload) {
            return
        }
        await showIncomingCallNotification(caller: caller)
    }

    private static func wakeAppThroughGateway(payload: [String: String]) async -> Bool {
        guard SignalPlusPushStore.canWakeAppForCalls else {
            Logger.info("Signal+ push: the server can't wake the app for calls")
            return false
        }
        guard
            let serverURL = SignalPlusPushStore.serverURL,
            let device = SignalPlusPushStore.pushDevice,
            let localAci = DependenciesBridge.shared.tsAccountManager.localIdentifiersWithMaybeSneakyTransaction?.aci
        else {
            return false
        }
        do {
            try await SignalPlusPushGateway(baseURL: serverURL, registrationToken: nil).wakeAppForCall(
                credentials: .init(aci: localAci, device: device),
                payload: payload,
            )
            Logger.info("Signal+ push: the server wakes the app for the call")
            return true
        } catch {
            // The gateway client logs the failure.
            return false
        }
    }

    /// Tapping the notification opens the chat; "Call Back" calls back.
    private static func showIncomingCallNotification(caller: Caller) async {
        let content = UNMutableNotificationContent()
        content.title = caller.displayName ?? CallStrings.signalCall
        content.body = OWSLocalizedString(
            "SIGNALPLUS_INCOMING_CALL_BODY",
            tableName: "SignalPlus",
            value: "Incoming call. Signal+ couldn't ring; tap to call back.",
            comment: "Signal+ fork: notification body when an incoming call could not ring.",
        )
        content.sound = .default
        content.categoryIdentifier = AppNotificationCategory.missedCallWithActions.rawValue

        var userInfo = AppNotificationUserInfo()
        userInfo.threadId = caller.threadUniqueId
        userInfo.callBackAci = caller.aci
        userInfo.isMissedCall = true
        userInfo.defaultAction = .showThread
        content.userInfo = userInfo.build()

        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        do {
            try await UNUserNotificationCenter.current().add(request)
            Logger.info("Signal+ push: showed an incoming call notification")
        } catch {
            Logger.warn("Signal+ push: incoming call notification failed: \(error)")
        }
    }
}
