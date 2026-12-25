//
// Fork addition (not part of upstream Signal-iOS).
// SPDX-License-Identifier: AGPL-3.0-only
//

import SignalServiceKit

/// Reads what the CarPlay tabs show: chats, pinned chats and recent calls.
enum CarPlayStore {

    struct Chat {
        let threadUniqueId: String
        let displayName: String
        let avatar: UIImage?
        let unreadCount: Int
        let isMuted: Bool
        let isPinned: Bool
        let lastActivity: Date?
    }

    struct RecentCall {
        let thread: TSContactThread
        let displayName: String
        let avatar: UIImage?
        let date: Date
        let isIncoming: Bool
        let isMissed: Bool
    }

    /// The inbox's most recent chats (not archived), pinned chats first like in the app.
    static func chats(limit: Int, avatarDiameter: CGFloat) -> [Chat] {
        SSKEnvironment.shared.databaseStorageRef.read { tx in
            let pinnedThreads = DependenciesBridge.shared.pinnedThreadManager.pinnedThreads(filterToVisible: true, tx: tx)
            let pinnedIds = Set(pinnedThreads.map(\.uniqueId))
            var result = pinnedThreads.prefix(limit).compactMap {
                makeChat(thread: $0, isPinned: true, avatarDiameter: avatarDiameter, tx: tx)
            }
            for threadUniqueId in ThreadFinder().visibleInboxThreadUniqueIds(transaction: tx) {
                guard result.count < limit else { break }
                guard
                    !pinnedIds.contains(threadUniqueId),
                    let thread = TSThread.fetchViaCache(uniqueId: threadUniqueId, transaction: tx),
                    let chat = makeChat(thread: thread, isPinned: false, avatarDiameter: avatarDiameter, tx: tx)
                else {
                    continue
                }
                result.append(chat)
            }
            return result
        }
    }

    /// Unread messages over all inbox chats, as Siri reads them.
    static func totalUnreadCount() -> Int {
        SSKEnvironment.shared.databaseStorageRef.read { tx in
            ThreadFinder().visibleInboxThreadUniqueIds(filteredBy: .unread, transaction: tx).reduce(0) { total, threadUniqueId in
                total + Int(InteractionFinder(threadUniqueId: threadUniqueId).unreadCount(transaction: tx))
            }
        }
    }

    /// The chats pinned in the app, in the app's order.
    static func pinnedChats(avatarDiameter: CGFloat) -> [Chat] {
        SSKEnvironment.shared.databaseStorageRef.read { tx in
            DependenciesBridge.shared.pinnedThreadManager.pinnedThreads(filterToVisible: true, tx: tx).compactMap {
                makeChat(thread: $0, isPinned: true, avatarDiameter: avatarDiameter, tx: tx)
            }
        }
    }

    /// The latest one-to-one call per contact, newest first.
    static func recentCalls(limit: Int, avatarDiameter: CGFloat) -> [RecentCall] {
        SSKEnvironment.shared.databaseStorageRef.read { tx in
            guard let cursor = DependenciesBridge.shared.callRecordQuerier.fetchCursor(ordering: .descending, tx: tx) else {
                return []
            }
            var result = [RecentCall]()
            var seenThreadIds = Set<String>()
            var scanned = 0
            do {
                while result.count < limit, scanned < 200, let record = try cursor.next() {
                    scanned += 1
                    guard
                        case .thread(let threadRowId) = record.conversationId,
                        case .individual(let status) = record.callStatus,
                        let thread = DependenciesBridge.shared.threadStore.fetchThread(rowId: threadRowId, tx: tx) as? TSContactThread,
                        !thread.isNoteToSelf,
                        seenThreadIds.insert(thread.uniqueId).inserted
                    else {
                        continue
                    }
                    result.append(RecentCall(
                        thread: thread,
                        displayName: displayName(for: thread, tx: tx),
                        avatar: avatar(for: thread, diameter: avatarDiameter, tx: tx),
                        date: record.callBeganDate,
                        isIncoming: record.callDirection == .incoming,
                        isMissed: status == .incomingMissed,
                    ))
                }
            } catch {
                Logger.warn("CarPlay: reading call history failed: \(error)")
            }
            return result
        }
    }

    // MARK: - Helpers

    private static func makeChat(thread: TSThread, isPinned: Bool, avatarDiameter: CGFloat, tx: DBReadTransaction) -> Chat? {
        guard thread is TSContactThread || thread is TSGroupThread else {
            // Story threads, release notes, …
            return nil
        }
        let unreadCount = InteractionFinder(threadUniqueId: thread.uniqueId).unreadCount(transaction: tx)
        let lastInteraction = thread.lastInteractionForInbox(forChatListSorting: false, transaction: tx)
        return Chat(
            threadUniqueId: thread.uniqueId,
            displayName: displayName(for: thread, tx: tx),
            avatar: avatar(for: thread, diameter: avatarDiameter, tx: tx),
            unreadCount: Int(unreadCount),
            isMuted: thread.isMuted,
            isPinned: isPinned,
            lastActivity: lastInteraction.map { Date(millisecondsSince1970: $0.timestamp) },
        )
    }

    private static func displayName(for thread: TSThread, tx: DBReadTransaction) -> String {
        switch thread {
        case let groupThread as TSGroupThread:
            return groupThread.groupNameOrDefault
        case let contactThread as TSContactThread:
            return SSKEnvironment.shared.contactManagerRef.displayName(for: contactThread.contactAddress, tx: tx).resolvedValue()
        default:
            return ""
        }
    }

    /// Round, like everywhere in Signal (the builder draws a square).
    private static func avatar(for thread: TSThread, diameter: CGFloat, tx: DBReadTransaction) -> UIImage? {
        SSKEnvironment.shared.avatarBuilderRef.avatarImage(
            forThread: thread,
            diameterPoints: UInt(diameter),
            localUserDisplayMode: .noteToSelf,
            transaction: tx,
        ).map { circular($0, diameter: diameter) }
    }

    static func circular(_ image: UIImage, diameter: CGFloat) -> UIImage {
        let bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
        return UIGraphicsImageRenderer(bounds: bounds).image { _ in
            UIBezierPath(ovalIn: bounds).addClip()
            image.draw(in: bounds)
        }
    }

    /// A symbol in a round, neutral background, for rows that are not chats.
    static func symbolAvatar(_ symbolName: String, diameter: CGFloat) -> UIImage? {
        let configuration = UIImage.SymbolConfiguration(pointSize: diameter * 0.42, weight: .medium)
        guard let symbol = UIImage(systemName: symbolName, withConfiguration: configuration)?
            .withTintColor(.systemGray, renderingMode: .alwaysOriginal)
        else {
            return nil
        }
        let bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
        return UIGraphicsImageRenderer(bounds: bounds).image { _ in
            UIColor.systemGray.withAlphaComponent(0.2).setFill()
            UIBezierPath(ovalIn: bounds).fill()
            symbol.draw(at: CGPoint(x: (diameter - symbol.size.width) / 2, y: (diameter - symbol.size.height) / 2))
        }
    }
}
