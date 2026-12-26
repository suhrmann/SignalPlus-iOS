//
// Fork addition (not part of upstream Signal-iOS).
// SPDX-License-Identifier: AGPL-3.0-only
//

import Foundation
import UserNotifications

/// The Signal+ push gateway sends every wake-up as a visible notification
/// with the placeholder text "You may have new messages" (`APN_Message`),
/// which the notification service extension replaces with the real
/// notifications, or with nothing when there are none.
///
/// Replacing it with nothing needs Apple's notification filtering entitlement
/// (`com.apple.developer.usernotifications.filtering`); without it iOS shows
/// the push's own text instead. So the extension delivers the placeholder
/// quietly (no sound, no banner, screen stays off) and removes it once a later
/// fetch succeeded or the app became active.
public enum SignalPlusPlaceholderNotifications {

    /// The gateway's `apns-collapse-id`, which iOS uses as the request identifier.
    private static let collapseId = "signal-new-messages"

    /// What the extension delivers instead of `content` when `content` is empty
    /// ("show nothing") and `request` is a gateway wake-up; `nil` otherwise.
    public static func quietReplacement(for content: UNNotificationContent, request: UNNotificationRequest) -> UNNotificationContent? {
        guard content.title.isEmpty, content.body.isEmpty, isPlaceholder(request) else { return nil }
        let quiet = UNMutableNotificationContent()
        quiet.body = request.content.body
        quiet.sound = nil
        quiet.interruptionLevel = .passive
        quiet.relevanceScore = 0
        quiet.threadIdentifier = collapseId
        return quiet
    }

    private static func isPlaceholder(_ request: UNNotificationRequest) -> Bool {
        // Signal's own notifications always have a category.
        request.content.categoryIdentifier.isEmpty
            && (request.identifier == collapseId
                || request.content.body == NotificationStrings.indeterminateIncomingMessageNotification)
    }

    public static func removeDelivered() async {
        let center = UNUserNotificationCenter.current()
        let ids = await center.deliveredNotifications()
            .map(\.request)
            .filter(isPlaceholder)
            .map(\.identifier)
        guard !ids.isEmpty else { return }
        Logger.info("Signal+ push: removing \(ids.count) placeholder notification(s)")
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }
}
