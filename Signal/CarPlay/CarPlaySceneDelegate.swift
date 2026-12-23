//
// Fork addition (not part of upstream Signal-iOS).
// SPDX-License-Identifier: AGPL-3.0-only
//

import CarPlay
import SignalServiceKit

/// The CarPlay scene: a list of recent chats.
///
/// With the CarPlay Communication entitlement, iOS shows the app in CarPlay
/// and connects this scene when it is opened there. Without a declared
/// CarPlay scene, opening the app in CarPlay crashed it. Reading and
/// writing messages stays with Siri; selecting a chat says how to ask.
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate, CPInterfaceControllerDelegate {

    private static let maxChats = 12

    private var interfaceController: CPInterfaceController?
    private let listTemplate: CPListTemplate = {
        let template = CPListTemplate(title: CarPlaySceneDelegate.localized("CARPLAY_CHATS_TITLE", "Chats"), sections: [])
        template.tabTitle = template.title
        template.tabImage = UIImage(systemName: "message")
        return template
    }()

    // MARK: - CPTemplateApplicationSceneDelegate

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController,
    ) {
        Logger.info("CarPlay connected")
        self.interfaceController = interfaceController
        interfaceController.delegate = self
        interfaceController.setRootTemplate(listTemplate, animated: false, completion: nil)
        AppLifecycleManager.shared.runWhenAppReady { [weak self] in self?.reload() }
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
        guard aTemplate === listTemplate else { return }
        AppLifecycleManager.shared.runWhenAppReady { [weak self] in self?.reload() }
    }

    // MARK: - Chat list

    private func reload() {
        let chats = SiriMessagingStore.isRegistered()
            ? SiriMessagingStore.recentConversations(limit: Self.maxChats)
            : []

        let items = chats.map { chat -> CPListItem in
            let item = CPListItem(
                text: chat.conversation.displayName,
                detailText: Self.detailText(for: chat),
                image: UIImage(systemName: chat.conversation.isGroup ? "person.3.fill" : "person.fill"),
            )
            item.handler = { [weak self] _, completion in
                self?.showSiriHint(for: chat.conversation)
                completion()
            }
            return item
        }
        listTemplate.updateSections([CPListSection(items: items)])
        listTemplate.emptyViewTitleVariants = [Self.localized("CARPLAY_NO_CHATS", "No Chats")]
        listTemplate.emptyViewSubtitleVariants = [Self.localized(
            "CARPLAY_SIRI_HINT_GENERAL",
            "Ask Siri to read or send Signal messages.",
        )]
    }

    private static func detailText(for chat: SiriMessagingStore.RecentConversation) -> String? {
        guard chat.unreadCount > 0 else { return nil }
        return String.nonPluralLocalizedStringWithFormat(
            localized("CARPLAY_UNREAD_FORMAT", "%@ unread"),
            OWSFormat.formatInt(chat.unreadCount),
        )
    }

    /// CarPlay cannot start Siri for an app, so this tells the driver what to say.
    private func showSiriHint(for conversation: SiriMessagingStore.Conversation) {
        guard let interfaceController, interfaceController.presentedTemplate == nil else { return }
        let message = String.nonPluralLocalizedStringWithFormat(
            Self.localized("CARPLAY_SIRI_HINT_FORMAT", "Say “Hey Siri, send a Signal message to %@” or “Read my Signal messages”."),
            conversation.displayName,
        )
        let ok = CPAlertAction(title: CommonStrings.okButton, style: .default) { [weak interfaceController] _ in
            interfaceController?.dismissTemplate(animated: true, completion: nil)
        }
        interfaceController.presentTemplate(
            CPAlertTemplate(titleVariants: [message], actions: [ok]),
            animated: true,
            completion: nil,
        )
    }

    private static func localized(_ key: String, _ english: String) -> String {
        OWSLocalizedString(
            "SIGNALPLUS_" + key,
            tableName: "SignalPlus",
            value: english,
            comment: "Signal+ fork: CarPlay chat list.",
        )
    }
}
