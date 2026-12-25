//
// Fork addition (not part of upstream Signal-iOS).
// SPDX-License-Identifier: AGPL-3.0-only
//

import CarPlay
import SignalServiceKit

/// The CarPlay scene: tabs for chats, recent calls and pinned chats.
///
/// With the CarPlay Communication entitlement, iOS shows the app in CarPlay
/// and connects this scene when it is opened there. All rows of the chats
/// tab are message list items that hand over to Siri: "New Message" asks for
/// a recipient, "Unread Messages" reads all unread messages, a chat is read
/// and can be answered (see `SiriMessagingIntentHandler`). The calls tab
/// starts with Siri's "call someone" row; selecting a recent call calls the
/// contact back. The lists follow database changes while CarPlay is connected.
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate, CPInterfaceControllerDelegate, DatabaseChangeDelegate {

    private static let maxChats = 20
    private static let maxCalls = 12
    private static let reloadDelay: TimeInterval = 1

    private var interfaceController: CPInterfaceController?
    private var isObservingDatabase = false
    private var isReloadScheduled = false

    private lazy var chatsTemplate: CPListTemplate = {
        let template = Self.makeListTemplate(title: Self.localized("CARPLAY_CHATS_TITLE", "Chats"), symbol: "message.fill")
        template.emptyViewTitleVariants = [Self.localized("CARPLAY_NO_CHATS", "No Chats")]
        template.emptyViewSubtitleVariants = [Self.localized("CARPLAY_SIRI_HINT_GENERAL", "Ask Siri to read or send Signal messages.")]
        return template
    }()

    private lazy var callsTemplate: CPListTemplate = {
        let template = Self.makeListTemplate(title: Self.localized("CARPLAY_CALLS_TITLE", "Calls"), symbol: "phone.fill")
        template.assistantCellConfiguration = CPAssistantCellConfiguration(
            position: .top,
            visibility: .always,
            assistantAction: .startCall,
        )
        template.emptyViewTitleVariants = [Self.localized("CARPLAY_NO_CALLS", "No Calls")]
        return template
    }()

    private lazy var pinnedTemplate: CPListTemplate = {
        let template = Self.makeListTemplate(title: Self.localized("CARPLAY_PINNED_TITLE", "Pinned"), symbol: "pin.fill")
        template.emptyViewTitleVariants = [Self.localized("CARPLAY_NO_PINNED", "No Pinned Chats")]
        template.emptyViewSubtitleVariants = [Self.localized("CARPLAY_NO_PINNED_HINT", "Pin chats in Signal+ on your iPhone.")]
        return template
    }()

    private var listTemplates: [CPListTemplate] { [chatsTemplate, callsTemplate, pinnedTemplate] }

    // MARK: - CPTemplateApplicationSceneDelegate

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController,
    ) {
        Logger.info("CarPlay connected")
        self.interfaceController = interfaceController
        interfaceController.delegate = self
        interfaceController.setRootTemplate(CPTabBarTemplate(templates: listTemplates), animated: false, completion: nil)
        AppLifecycleManager.shared.runWhenAppReady { [weak self] in
            guard let self else { return }
            if !self.isObservingDatabase {
                self.isObservingDatabase = true
                DependenciesBridge.shared.databaseChangeObserver.appendDatabaseChangeDelegate(self)
            }
            self.reload()
        }
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnectInterfaceController interfaceController: CPInterfaceController,
    ) {
        Logger.info("CarPlay disconnected")
        interfaceController.delegate = nil
        self.interfaceController = nil
    }

    // MARK: - CPInterfaceControllerDelegate

    func templateWillAppear(_ aTemplate: CPTemplate, animated: Bool) {
        guard listTemplates.contains(where: { $0 === aTemplate }) else { return }
        AppLifecycleManager.shared.runWhenAppReady { [weak self] in self?.reload() }
    }

    // MARK: - DatabaseChangeDelegate

    func databaseChangesDidUpdate(databaseChanges: DatabaseChanges) {
        guard databaseChanges.didUpdateThreads || databaseChanges.didUpdateInteractions else { return }
        scheduleReload()
    }

    func databaseChangesDidUpdateExternally() {
        scheduleReload()
    }

    func databaseChangesDidReset() {
        scheduleReload()
    }

    // MARK: - Loading

    /// Coalesces bursts of database changes (e.g. while messages are fetched).
    private func scheduleReload() {
        guard interfaceController != nil, !isReloadScheduled else { return }
        isReloadScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.reloadDelay) { [weak self] in
            guard let self else { return }
            self.isReloadScheduled = false
            self.reload()
        }
    }

    private func reload() {
        guard interfaceController != nil, SiriMessagingStore.isRegistered() else { return }
        let avatarDiameter = max(CPMaximumMessageItemImageSize.width, CPListItem.maximumImageSize.width)

        let chats = CarPlayStore.chats(limit: Self.maxChats, avatarDiameter: avatarDiameter)
        let shortcuts = [
            Self.newMessageItem(avatarDiameter: avatarDiameter),
            Self.allUnreadItem(unreadCount: CarPlayStore.totalUnreadCount(), avatarDiameter: avatarDiameter),
        ]
        chatsTemplate.updateSections([
            CPListSection(items: shortcuts),
            CPListSection(items: chats.map(Self.messageListItem(for:))),
        ])

        let calls = CarPlayStore.recentCalls(limit: Self.maxCalls, avatarDiameter: avatarDiameter)
        callsTemplate.updateSections([CPListSection(items: calls.map(Self.callListItem(for:)))])

        let pinned = CarPlayStore.pinnedChats(avatarDiameter: avatarDiameter)
        pinnedTemplate.updateSections([CPListSection(items: pinned.map(Self.messageListItem(for:)))])
    }

    // MARK: - Items

    /// Siri asks who to write to.
    private static func newMessageItem(avatarDiameter: CGFloat) -> CPMessageListItem {
        CPMessageListItem(
            conversationIdentifier: SiriMessagingIntentHandler.carPlayNewMessageIdentifier,
            text: localized("CARPLAY_NEW_MESSAGE", "New Message"),
            leadingConfiguration: CPMessageListItemLeadingConfiguration(
                leadingItem: .none,
                leadingImage: CarPlayStore.symbolAvatar("square.and.pencil", diameter: avatarDiameter),
                unread: false,
            ),
            trailingConfiguration: nil,
            detailText: nil,
            trailingText: nil,
        )
    }

    /// Siri reads the unread messages of all chats; greyed out without any.
    private static func allUnreadItem(unreadCount: Int, avatarDiameter: CGFloat) -> CPMessageListItem {
        let item = CPMessageListItem(
            conversationIdentifier: SiriMessagingIntentHandler.carPlayAllUnreadIdentifier,
            text: localized("CARPLAY_UNREAD_MESSAGES", "Unread Messages"),
            leadingConfiguration: CPMessageListItemLeadingConfiguration(
                leadingItem: .none,
                leadingImage: CarPlayStore.symbolAvatar("message.badge", diameter: avatarDiameter),
                unread: false,
            ),
            trailingConfiguration: nil,
            detailText: unreadText(count: unreadCount),
            trailingText: nil,
        )
        item.isEnabled = unreadCount > 0
        return item
    }

    /// Selecting the row hands the chat to Siri (through its conversation
    /// identifier), which reads it and offers to reply.
    private static func messageListItem(for chat: CarPlayStore.Chat) -> CPMessageListItem {
        CPMessageListItem(
            conversationIdentifier: chat.threadUniqueId,
            text: chat.displayName,
            leadingConfiguration: CPMessageListItemLeadingConfiguration(
                leadingItem: chat.isPinned ? .pin : .none,
                leadingImage: chat.avatar,
                unread: chat.unreadCount > 0,
            ),
            trailingConfiguration: chat.isMuted
                ? CPMessageListItemTrailingConfiguration(trailingItem: .mute, trailingImage: nil)
                : nil,
            detailText: unreadText(count: chat.unreadCount),
            trailingText: chat.lastActivity.map { DateUtil.formatDateShort($0) },
        )
    }

    private static func callListItem(for call: CarPlayStore.RecentCall) -> CPListItem {
        var detail = DateUtil.formatDateShort(call.date)
        if call.isMissed {
            detail = localized("CARPLAY_MISSED_CALL", "Missed") + " · " + detail
        }
        let item = CPListItem(
            text: call.displayName,
            detailText: detail,
            image: call.avatar,
            accessoryImage: UIImage(systemName: call.isIncoming ? "phone.arrow.down.left" : "phone.arrow.up.right"),
            accessoryType: .none,
        )
        let thread = call.thread
        item.handler = { _, completion in
            startCall(to: thread)
            completion()
        }
        return item
    }

    private static func unreadText(count: Int) -> String? {
        guard count > 0 else { return nil }
        return String.nonPluralLocalizedStringWithFormat(
            localized("CARPLAY_UNREAD_FORMAT", "%@ unread"),
            OWSFormat.formatInt(count),
        )
    }

    // MARK: - Calls

    /// Starts an audio call; CallKit shows it on the car's screen.
    private static func startCall(to thread: TSContactThread) {
        guard let callService = AppEnvironment.shared.callService else { return }
        guard callService.callServiceState.currentCall == nil else {
            Logger.warn("CarPlay: not calling back; already on a call")
            return
        }
        Logger.info("CarPlay: calling back")
        callService.initiateCall(to: .individual(thread), isVideo: false)
    }

    // MARK: - Helpers

    private static func makeListTemplate(title: String, symbol: String) -> CPListTemplate {
        let template = CPListTemplate(title: title, sections: [])
        template.tabTitle = title
        template.tabImage = UIImage(systemName: symbol)
        return template
    }

    private static func localized(_ key: String, _ english: String) -> String {
        OWSLocalizedString(
            "SIGNALPLUS_" + key,
            tableName: "SignalPlus",
            value: english,
            comment: "Signal+ fork: CarPlay tabs.",
        )
    }
}
