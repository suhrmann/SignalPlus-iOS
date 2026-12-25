//
// Fork addition (not part of upstream Signal-iOS).
// SPDX-License-Identifier: AGPL-3.0-only
//

public import Intents

/// SiriKit handler for the messaging domain. These three intents are what
/// Siri, "Announce Notifications" and CarPlay use for third-party messengers:
///
/// - `INSendMessageIntent`: dictate a new message or reply to a read-out one
/// - `INSearchForMessagesIntent`: "Read my new Signal messages"
/// - `INSetMessageAttributeIntent`: mark read-out messages as read
///
/// Used by the SignalSiri Intents extension. Lives in SignalServiceKit so the
/// extension can use it; the extension supplies `prepare`, which brings up the
/// database and app environment in its process.
public final class SiriMessagingIntentHandler: NSObject {

    /// Siri reads messages one after another; keep the batch reasonable.
    private static let maxMessagesPerSearch = 20

    /// Time spent pulling new messages from the server before reading.
    /// Siri gives up on slow handlers after a few seconds.
    private static let fetchTimeoutSeconds: TimeInterval = 5

    /// Suffixes Signal appends to `conversationIdentifier` for notifications
    /// that do not map to a normal chat (see ThreadUtil / NotificationPresenterImpl).
    private static let unsupportedConversationSuffixes = ["_groupStory", "_failedStorySend"]

    /// Conversation identifiers of the CarPlay rows that are not chats
    /// (Signal+ CarPlay chat list): read all unread messages, write a new message.
    public static let carPlayAllUnreadIdentifier = "signalplus.carplay.unread"
    public static let carPlayNewMessageIdentifier = "signalplus.carplay.new-message"
    private static let carPlayIdentifiers = [carPlayAllUnreadIdentifier, carPlayNewMessageIdentifier]

    private let prepareEnvironment: () async -> Bool

    /// - Parameter prepare: Brings up database and app environment. Returns
    ///   `false` if Signal can't be used right now (e.g. database locked).
    public init(prepare: @escaping () async -> Bool) {
        self.prepareEnvironment = prepare
    }

    // MARK: - Helpers

    /// Returns `false` if Signal is not usable for Siri (no database, not registered).
    func prepare() async -> Bool {
        guard await prepareEnvironment() else {
            Logger.warn("Siri: environment not ready")
            return false
        }
        guard SiriMessagingStore.isRegistered() else {
            Logger.warn("Siri: not registered")
            return false
        }
        return true
    }

    private static func isSupportedConversationIdentifier(_ identifier: String) -> Bool {
        !carPlayIdentifiers.contains(identifier) && !unsupportedConversationSuffixes.contains { identifier.hasSuffix($0) }
    }

    /// The chat a send intent replies to. The CarPlay rows that are not chats
    /// start a new message, so Siri asks for the recipient as usual.
    private static func replyConversationIdentifier(for intent: INSendMessageIntent) -> String? {
        guard let identifier = intent.conversationIdentifier, !carPlayIdentifiers.contains(identifier) else { return nil }
        return identifier
    }

    private static func person(for conversation: SiriMessagingStore.Conversation) -> INPerson {
        INPerson(
            personHandle: INPersonHandle(value: conversation.threadUniqueId, type: .unknown),
            nameComponents: nil,
            displayName: conversation.displayName,
            image: nil,
            contactIdentifier: nil,
            customIdentifier: conversation.threadUniqueId,
        )
    }

    private static func speakableGroupName(for conversation: SiriMessagingStore.Conversation) -> INSpeakableString {
        INSpeakableString(
            vocabularyIdentifier: conversation.threadUniqueId,
            spokenPhrase: conversation.displayName,
            pronunciationHint: nil,
        )
    }

    /// Resolves the chat an `INSendMessageIntent` targets, after Siri finished
    /// resolution. Priority: reply context → group → single recipient.
    private func targetConversation(for intent: INSendMessageIntent) -> SiriMessagingStore.Conversation? {
        if let conversationIdentifier = Self.replyConversationIdentifier(for: intent) {
            guard Self.isSupportedConversationIdentifier(conversationIdentifier) else { return nil }
            return SiriMessagingStore.conversation(threadUniqueId: conversationIdentifier)
        }
        if let groupId = intent.speakableGroupName?.vocabularyIdentifier {
            return SiriMessagingStore.conversation(threadUniqueId: groupId)
        }
        guard let recipients = intent.recipients, recipients.count == 1, let recipient = recipients.first else {
            return nil
        }
        // Resolution hands back our own INPerson, so this is normally a direct hit.
        let matches = Self.matches(for: recipient)
        return matches.count == 1 ? matches.first?.conversation : nil
    }

    // MARK: - Recipient lookup

    /// The person Siri heard and, when Siri's own contact lookup found several
    /// people for the name, its candidates.
    private static func people(for person: INPerson) -> [INPerson] {
        [person] + (person.siriMatches ?? [])
    }

    /// Names to search for: what was said and full contact names first; given
    /// names and nicknames only if those find nothing ("Max" for a contact
    /// "Max Mustermann" whose chat is named "Maxi").
    private static func spokenNames(for people: [INPerson]) -> (primary: [String], fallback: [String]) {
        let formatter = PersonNameComponentsFormatter()
        var primary = [String]()
        var fallback = [String]()
        for person in people {
            primary.append(person.displayName)
            if let components = person.nameComponents {
                primary.append(formatter.string(from: components))
                fallback.append(contentsOf: [components.givenName, components.nickname].compactMap { $0 })
            }
        }
        let unique: ([String]) -> [String] = { names in
            var seen = Set<String>()
            return names.filter { name in
                let key = SiriRecipientMatcher.normalize(name)
                return !key.isEmpty && seen.insert(key).inserted
            }
        }
        return (unique(primary), unique(fallback))
    }

    /// Key for the dialog state: the name as spoken.
    private static func dialogKey(for person: INPerson) -> String {
        person.displayName
    }

    /// Chats for a person from Siri, best first.
    ///
    /// Identifiers (our own, Signal service ids, phone numbers from Contacts)
    /// win over names. Siri's candidate contacts count as identified too.
    static func matches(for person: INPerson) -> [SiriMessagingStore.ConversationMatch] {
        let people = people(for: person)
        var identified = [SiriMessagingStore.ConversationMatch]()
        for candidate in people {
            guard
                let conversation = SiriMessagingStore.identifyConversation(
                    customIdentifier: candidate.customIdentifier,
                    handle: candidate.personHandle?.value,
                ),
                !identified.contains(where: { $0.conversation == conversation })
            else {
                continue
            }
            identified.append(SiriMessagingStore.ConversationMatch(conversation: conversation, quality: .exact))
        }
        if !identified.isEmpty {
            return identified
        }

        let names = spokenNames(for: people)
        let matches = SiriMessagingStore.searchConversations(names: names.primary, groupsOnly: false)
        if !matches.isEmpty || names.fallback.isEmpty {
            return matches
        }
        return SiriMessagingStore.searchConversations(names: names.fallback, groupsOnly: false)
    }

    /// Applies the user's preference for unclear names, taking earlier answers
    /// in this Siri dialog into account.
    private static func decide(
        matches: [SiriMessagingStore.ConversationMatch],
        dialogKey: String,
        what: String,
    ) -> SiriRecipientMatcher.Decision<String> {
        let state = SiriRecipientDialogState.shared
        let prior = state.priorAnswers(for: dialogKey)
        let decision = SiriRecipientMatcher.decide(
            matches: matches.map { SiriRecipientMatcher.Match(id: $0.conversation.threadUniqueId, quality: $0.quality) },
            policy: SiriPreferences.ambiguityPolicy,
            declined: prior.declined,
            alreadyAskedAgain: prior.alreadyAskedAgain,
        )
        state.record(decision, for: dialogKey)
        // Counts and kinds only: never log names.
        let quality = matches.first.map { "\($0.quality)" } ?? "-"
        Logger.info(
            "Siri: resolve \(what): \(matches.count) match(es) (\(quality)), declined \(prior.declined.count), "
                + "policy \(SiriPreferences.ambiguityPolicy.rawValue) → \(Self.describe(decision))",
        )
        return decision
    }

    private static func describe(_ decision: SiriRecipientMatcher.Decision<String>) -> String {
        switch decision {
        case .resolved: "resolved"
        case .confirm: "confirm"
        case .choose(let ids): "choose from \(ids.count)"
        case .askAgain: "ask again"
        case .notFound: "not found"
        }
    }

    private static func conversations(
        for decision: SiriRecipientMatcher.Decision<String>,
        in matches: [SiriMessagingStore.ConversationMatch],
    ) -> [SiriMessagingStore.Conversation] {
        let ids: [String] = switch decision {
        case .resolved(let id), .confirm(let id): [id]
        case .choose(let ids): ids
        case .askAgain, .notFound: []
        }
        return ids.compactMap { id in matches.first { $0.conversation.threadUniqueId == id }?.conversation }
    }
}

// MARK: - INSendMessageIntentHandling

extension SiriMessagingIntentHandler: INSendMessageIntentHandling {

    // Completion-handler form on purpose: the SDK has a deprecated overload
    // with the same Swift name returning [INPersonResolutionResult], so the
    // generated `async` variants would be ambiguous.
    public func resolveRecipients(
        for intent: INSendMessageIntent,
        with completion: @escaping ([INSendMessageRecipientResolutionResult]) -> Void,
    ) {
        Task {
            completion(await self.recipientResolution(for: intent))
        }
    }

    private func recipientResolution(for intent: INSendMessageIntent) async -> [INSendMessageRecipientResolutionResult] {
        guard await prepare() else {
            return [.unsupported(forReason: .noAccount)]
        }

        // Reply to a message Siri just read out: the chat is already known.
        if let conversationIdentifier = Self.replyConversationIdentifier(for: intent) {
            guard
                Self.isSupportedConversationIdentifier(conversationIdentifier),
                SiriMessagingStore.conversation(threadUniqueId: conversationIdentifier) != nil
            else {
                return [.unsupported()]
            }
            let recipients = intent.recipients ?? []
            return recipients.isEmpty ? [.notRequired()] : recipients.map { .success(with: $0) }
        }

        // Addressed to a group by name: recipients come from the group.
        if intent.speakableGroupName != nil, (intent.recipients ?? []).isEmpty {
            return [.notRequired()]
        }

        guard let recipients = intent.recipients, !recipients.isEmpty else {
            return [.needsValue()]
        }
        // Signal has no ad-hoc multi-recipient messages; use a group instead.
        guard recipients.count == 1, let recipient = recipients.first else {
            return recipients.map { _ in .unsupported() }
        }

        // Our own person from an earlier step of this dialog (picked from a
        // list or confirmed): settled, no questions.
        if
            let customIdentifier = recipient.customIdentifier,
            let conversation = SiriMessagingStore.identifyConversation(customIdentifier: customIdentifier, handle: nil)
        {
            Logger.info("Siri: resolve recipients: chosen chat")
            SiriRecipientDialogState.shared.reset()
            return [.success(with: Self.person(for: conversation))]
        }

        let matches = Self.matches(for: recipient)
        let decision = Self.decide(matches: matches, dialogKey: Self.dialogKey(for: recipient), what: "recipients")
        let people = Self.conversations(for: decision, in: matches).map(Self.person(for:))
        switch decision {
        case .resolved:
            return [.success(with: people[0])]
        case .confirm:
            return [.confirmationRequired(with: people[0])]
        case .choose:
            return [.disambiguation(with: people)]
        case .askAgain:
            return [.needsValue()]
        case .notFound:
            return [.unsupported(forReason: .noAccount)]
        }
    }

    public func resolveSpeakableGroupName(for intent: INSendMessageIntent) async -> INSpeakableStringResolutionResult {
        guard let groupName = intent.speakableGroupName else {
            return .notRequired()
        }
        // Reply context or a group we resolved before.
        if Self.replyConversationIdentifier(for: intent) != nil {
            return .success(with: groupName)
        }
        if let groupId = groupName.vocabularyIdentifier, SiriMessagingStore.conversation(threadUniqueId: groupId) != nil {
            SiriRecipientDialogState.shared.reset()
            return .success(with: groupName)
        }

        guard await prepare() else {
            return .unsupported()
        }
        let matches = SiriMessagingStore.searchConversations(names: [groupName.spokenPhrase], groupsOnly: true)
        let decision = Self.decide(matches: matches, dialogKey: groupName.spokenPhrase, what: "group")
        let names = Self.conversations(for: decision, in: matches).map(Self.speakableGroupName(for:))
        switch decision {
        case .resolved:
            return .success(with: names[0])
        case .confirm:
            return .confirmationRequired(with: names[0])
        case .choose:
            return .disambiguation(with: names)
        case .askAgain:
            return .needsValue()
        case .notFound:
            return .unsupported()
        }
    }

    public func resolveContent(for intent: INSendMessageIntent) async -> INStringResolutionResult {
        guard let content = intent.content?.trimmingCharacters(in: .whitespacesAndNewlines), !content.isEmpty else {
            return .needsValue()
        }
        return .success(with: content)
    }

    public func handle(intent: INSendMessageIntent) async -> INSendMessageIntentResponse {
        guard await prepare() else {
            return INSendMessageIntentResponse(code: .failureRequiringAppLaunch, userActivity: nil)
        }
        guard
            let content = intent.content,
            let conversation = targetConversation(for: intent)
        else {
            Logger.warn("Siri: send: no content or no target chat")
            return INSendMessageIntentResponse(code: .failure, userActivity: nil)
        }

        do {
            try await SiriMessagingStore.withServerConnection {
                try await SiriMessagingStore.sendText(content, threadUniqueId: conversation.threadUniqueId)

                // Replying implies the user heard the chat; clear it like the
                // notification "Reply" action does.
                let unread = SiriMessagingStore.unreadMessages(
                    threadUniqueIds: [conversation.threadUniqueId],
                    limit: Int.max,
                )
                if !unread.isEmpty {
                    await SiriMessagingStore.markAsRead(messageUniqueIds: unread.map(\.messageUniqueId))
                }
            }
        } catch {
            Logger.warn("Siri: send failed: \(error)")
            return INSendMessageIntentResponse(code: .failure, userActivity: nil)
        }

        Logger.info("Siri: sent")
        return INSendMessageIntentResponse(code: .success, userActivity: nil)
    }
}

// MARK: - INSearchForMessagesIntentHandling

extension SiriMessagingIntentHandler: INSearchForMessagesIntentHandling {

    public func handle(intent: INSearchForMessagesIntent) async -> INSearchForMessagesIntentResponse {
        guard await prepare() else {
            return INSearchForMessagesIntentResponse(code: .failureRequiringAppLaunch, userActivity: nil)
        }

        await SiriMessagingStore.fetchPendingMessages(timeoutSeconds: Self.fetchTimeoutSeconds)

        // Only unread messages are supported; that is what Siri and CarPlay ask for.
        var threadUniqueIds: [String]?
        if let conversationIdentifiers = intent.conversationIdentifiers, conversationIdentifiers.contains(Self.carPlayAllUnreadIdentifier) {
            // CarPlay's "Unread Messages" row: every chat.
            threadUniqueIds = nil
        } else if let conversationIdentifiers = intent.conversationIdentifiers, !conversationIdentifiers.isEmpty {
            threadUniqueIds = conversationIdentifiers.filter(Self.isSupportedConversationIdentifier)
        } else if let senders = intent.senders, !senders.isEmpty {
            var ids = [String]()
            for sender in senders {
                // Reading is harmless: read every chat that fits instead of asking.
                let matches = Self.matches(for: sender).map(\.conversation.threadUniqueId)
                ids.append(contentsOf: matches.filter { !ids.contains($0) })
            }
            threadUniqueIds = ids
        } else if let groupNames = intent.speakableGroupNames, !groupNames.isEmpty {
            var ids = [String]()
            for groupName in groupNames {
                if let groupId = groupName.vocabularyIdentifier {
                    ids.append(groupId)
                } else {
                    let matches = SiriMessagingStore.searchConversations(names: [groupName.spokenPhrase], groupsOnly: true)
                    ids.append(contentsOf: matches.map(\.conversation.threadUniqueId))
                }
            }
            threadUniqueIds = ids
        }

        var messages = SiriMessagingStore.unreadMessages(
            threadUniqueIds: threadUniqueIds,
            limit: Self.maxMessagesPerSearch,
        )
        if let identifiers = intent.identifiers, !identifiers.isEmpty {
            let wanted = Set(identifiers)
            messages = messages.filter { wanted.contains($0.messageUniqueId) }
        }

        Logger.info("Siri: read \(messages.count) unread message(s)")
        let response = INSearchForMessagesIntentResponse(code: .success, userActivity: nil)
        response.messages = messages.map(Self.inMessage(for:))
        return response
    }

    private static func inMessage(for message: SiriMessagingStore.UnreadMessage) -> INMessage {
        let senderHandle = message.senderHandle.map {
            INPersonHandle(value: $0, type: message.senderHandleIsPhoneNumber ? .phoneNumber : .unknown)
        }
        let sender = INPerson(
            personHandle: senderHandle ?? INPersonHandle(value: nil, type: .unknown),
            nameComponents: nil,
            displayName: message.senderName ?? NotificationStrings.genericIncomingMessageNotification,
            image: nil,
            contactIdentifier: nil,
            customIdentifier: message.conversation.isGroup ? nil : message.conversation.threadUniqueId,
        )
        return INMessage(
            identifier: message.messageUniqueId,
            conversationIdentifier: message.conversation.threadUniqueId,
            content: message.text,
            dateSent: message.dateSent,
            sender: sender,
            recipients: nil,
            groupName: message.conversation.isGroup ? speakableGroupName(for: message.conversation) : nil,
            messageType: .text,
        )
    }
}

// MARK: - INSetMessageAttributeIntentHandling

extension SiriMessagingIntentHandler: INSetMessageAttributeIntentHandling {

    public func resolveAttribute(for intent: INSetMessageAttributeIntent) async -> INMessageAttributeResolutionResult {
        switch intent.attribute {
        case .read:
            return .success(with: .read)
        case .unknown:
            return .needsValue()
        default:
            return .unsupported()
        }
    }

    public func handle(intent: INSetMessageAttributeIntent) async -> INSetMessageAttributeIntentResponse {
        guard await prepare() else {
            return INSetMessageAttributeIntentResponse(code: .failureRequiringAppLaunch, userActivity: nil)
        }
        guard intent.attribute == .read else {
            return INSetMessageAttributeIntentResponse(code: .failure, userActivity: nil)
        }
        guard let identifiers = intent.identifiers, !identifiers.isEmpty else {
            return INSetMessageAttributeIntentResponse(code: .failureMessageNotFound, userActivity: nil)
        }
        // Read receipts go out over the connection; close it cleanly afterwards.
        let resolved = (try? await SiriMessagingStore.withServerConnection {
            await SiriMessagingStore.markAsRead(messageUniqueIds: identifiers)
        }) ?? 0
        Logger.info("Siri: mark read: \(identifiers.count) id(s), \(resolved) chat(s)")
        return INSetMessageAttributeIntentResponse(
            code: resolved > 0 ? .success : .failureMessageNotFound,
            userActivity: nil,
        )
    }
}
