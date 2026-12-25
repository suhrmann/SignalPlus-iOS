//
// Fork addition (not part of upstream Signal-iOS).
// SPDX-License-Identifier: AGPL-3.0-only
//

public import Intents

/// "Call Anna with Signal", also from the assistant row of the CarPlay calls
/// tab. The extension only finds the contact; the app places the call
/// (`AppLifecycleManager.handleStartCallIntent`), because calls need the app.
extension SiriMessagingIntentHandler: INStartCallIntentHandling {

    private static let maxCallCandidates = 5

    public func resolveContacts(for intent: INStartCallIntent) async -> [INStartCallContactResolutionResult] {
        guard await prepare() else {
            return [.unsupported()]
        }
        guard let contacts = intent.contacts, !contacts.isEmpty else {
            return [.needsValue()]
        }
        guard contacts.count == 1, let contact = contacts.first else {
            // Signal starts group calls from the group, not from a list of people.
            return contacts.map { _ in .unsupported(forReason: .multipleContactsUnsupported) }
        }

        let candidates = Self.matches(for: contact)
            .filter { !$0.conversation.isGroup }
            .prefix(Self.maxCallCandidates)
            .compactMap(Self.callPerson(for:))
        Logger.info("Siri: resolve call contact: \(candidates.count) candidate(s)")
        switch candidates.count {
        case 0:
            return [.unsupported(forReason: .noContactFound)]
        case 1:
            return [.success(with: candidates[0])]
        default:
            return [.disambiguation(with: candidates)]
        }
    }

    public func handle(intent: INStartCallIntent) async -> INStartCallIntentResponse {
        guard intent.contacts?.first?.personHandle?.value != nil else {
            Logger.warn("Siri: call without a contact")
            return INStartCallIntentResponse(code: .failure, userActivity: nil)
        }
        Logger.info("Siri: handing the call to the app")
        let activity = NSUserActivity(activityType: NSStringFromClass(INStartCallIntent.self))
        return INStartCallIntentResponse(code: .continueInApp, userActivity: activity)
    }

    /// A person whose handle is the contact's service id, which the app's
    /// CallKit code turns into a call target.
    private static func callPerson(for match: SiriMessagingStore.ConversationMatch) -> INPerson? {
        guard let handle = SiriMessagingStore.callHandle(threadUniqueId: match.conversation.threadUniqueId) else {
            return nil
        }
        return INPerson(
            personHandle: INPersonHandle(value: handle, type: .unknown),
            nameComponents: nil,
            displayName: match.conversation.displayName,
            image: nil,
            contactIdentifier: nil,
            customIdentifier: match.conversation.threadUniqueId,
        )
    }
}
