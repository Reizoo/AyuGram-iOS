import Foundation
import Postbox
import SwiftSignalKit

/// What the profile shows beyond Telegram's own data (ported from Swiftgram's SGPeerInfoRows).
public struct AyuProfileExtras: Equatable {
    public var registrationDate: AyuRegistrationDate = .loading
    public var creationTimestamp: Int32?
    /// When the user joined the group or channel the profile was opened from, and its title.
    public var joinTimestamp: Int32?
    public var joinedChatTitle: String?

    public init() {
    }
}

/// A group's or channel's creation: a basic group carries it; a supergroup's or channel's is its first message's date
/// (the basic group's it grew from, when it did). `creationDate` of a channel the account is in is the account's join date.
private func ayuChatCreationDate(engine: TelegramEngine, peerId: PeerId) -> Signal<Int32?, NoError> {
    return engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: peerId))
    |> mapToSignal { peer -> Signal<Int32?, NoError> in
        if case let .legacyGroup(group)? = peer {
            return .single(group.creationDate > 0 ? group.creationDate : nil)
        }
        guard case let .channel(channel)? = peer else {
            return .single(nil)
        }
        if channel.participationStatus != .member, channel.creationDate > 0 {
            return .single(channel.creationDate)
        }
        return engine.messages.getMessagesLoadIfNecessary([MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: 1)])
        |> `catch` { _ -> Signal<GetMessagesResult, NoError> in
            return .single(.result([]))
        }
        |> mapToSignal { result -> Signal<Int32?, NoError> in
            guard case let .result(messages) = result else {
                return .complete()
            }
            guard let message = messages.first else {
                return .single(nil)
            }
            for media in message.media {
                if let action = media as? TelegramMediaAction, case let .channelMigratedFromGroup(_, groupId) = action.action, let group = message.peers[groupId] as? TelegramGroup, group.creationDate > 0 {
                    return .single(group.creationDate)
                }
            }
            return .single(message.timestamp)
        }
    }
}

private func ayuJoinDate(engine: TelegramEngine, userId: PeerId, chatId: PeerId) -> Signal<(Int32, String)?, NoError> {
    return combineLatest(
        engine.peers.fetchChannelParticipant(peerId: chatId, participantId: userId),
        engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: chatId))
    )
    |> map { participant, chat -> (Int32, String)? in
        guard case let .member(_, invitedAt, _, _, _, _)? = participant, invitedAt > 0 else {
            return nil
        }
        switch chat {
        case let .channel(channel)?:
            return (invitedAt, channel.title)
        case let .legacyGroup(group)?:
            return (invitedAt, group.title)
        default:
            return nil
        }
    }
}

/// Starts with empty extras at once, so the profile never waits for them. `sourceChatId`: the group or channel the
/// profile was opened from.
public func ayuProfileExtras(engine: TelegramEngine, peerId: PeerId, sourceChatId: Signal<PeerId?, NoError>) -> Signal<AyuProfileExtras, NoError> {
    let isUser = peerId.namespace == Namespaces.Peer.CloudUser

    var registrationDate: Signal<AyuRegistrationDate, NoError> = .single(.unknown)
    if isUser && AyuSettings.showRegistrationDate {
        registrationDate = ayuRegistrationDate(engine: engine, userId: peerId.id._internalGetInt64Value())
    }

    var creationDate: Signal<Int32?, NoError> = .single(nil)
    if AyuSettings.showChatCreationDate && (peerId.namespace == Namespaces.Peer.CloudChannel || peerId.namespace == Namespaces.Peer.CloudGroup) {
        creationDate = Signal<Int32?, NoError>.single(nil)
        |> then(ayuChatCreationDate(engine: engine, peerId: peerId))
    }

    var joinDate: Signal<(Int32, String)?, NoError> = .single(nil)
    if isUser && AyuSettings.showChatJoinDate {
        joinDate = Signal<(Int32, String)?, NoError>.single(nil)
        |> then(
            sourceChatId
            |> take(1)
            |> mapToSignal { chatId -> Signal<(Int32, String)?, NoError> in
                guard let chatId = chatId else {
                    return .single(nil)
                }
                return ayuJoinDate(engine: engine, userId: peerId, chatId: chatId)
            }
        )
    }

    let loaded = combineLatest(registrationDate, creationDate, joinDate)
    |> map { registrationDate, creationDate, joinDate -> AyuProfileExtras in
        var extras = AyuProfileExtras()
        extras.registrationDate = registrationDate
        extras.creationTimestamp = creationDate
        extras.joinTimestamp = joinDate?.0
        extras.joinedChatTitle = joinDate?.1
        return extras
    }
    return Signal<AyuProfileExtras, NoError>.single(AyuProfileExtras())
    |> then(loaded)
    |> distinctUntilChanged
}
