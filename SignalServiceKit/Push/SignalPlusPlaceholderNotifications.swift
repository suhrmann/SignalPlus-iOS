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
/// When the extension could not do that for a push (it crashed, ran out of
/// time or could not open the database), the placeholder stays. Once a later
/// fetch succeeds it is no longer true, so the extension removes it.
public enum SignalPlusPlaceholderNotifications {

    /// The gateway's `apns-collapse-id`, which iOS uses as the request identifier.
    private static let collapseId = "signal-new-messages"

    public static func removeDelivered() async {
        let center = UNUserNotificationCenter.current()
        let placeholderText = NotificationStrings.indeterminateIncomingMessageNotification
        let ids = await center.deliveredNotifications()
            .map(\.request)
            .filter { request in
                // Signal's own notifications always have a category.
                request.content.categoryIdentifier.isEmpty
                    && (request.identifier == collapseId || request.content.body == placeholderText)
            }
            .map(\.identifier)
        guard !ids.isEmpty else { return }
        Logger.info("Signal+ push: removing \(ids.count) placeholder notification(s)")
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }
}
