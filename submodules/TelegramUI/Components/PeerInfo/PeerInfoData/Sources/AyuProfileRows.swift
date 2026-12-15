import Foundation
import Display
import TelegramCore
import AccountContext
import TelegramPresentationData
import TelegramStringFormatting

/// A row AyuGram adds to a profile's info card: the same for today's profile and Profile v2.
public struct AyuProfileRow: Equatable {
    public let id: String
    public let label: String
    public let value: String
}

/// The group or channel nearest under the profile in the navigation stack.
public func ayuNearestGroupChatId(navigationController: NavigationController?) -> EnginePeer.Id? {
    guard let navigationController = navigationController else {
        return nil
    }
    for controller in navigationController.viewControllers.reversed() {
        if let chatController = controller as? ChatController, let chatPeerId = chatController.chatLocation.peerId {
            if chatPeerId.namespace == Namespaces.Peer.CloudChannel || chatPeerId.namespace == Namespaces.Peer.CloudGroup {
                return chatPeerId
            }
        }
    }
    return nil
}

private func monthString(timestamp: Int32, strings: PresentationStrings) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? calendar.timeZone
    let components = calendar.dateComponents([.year, .month], from: Date(timeIntervalSince1970: Double(timestamp)))
    return stringForMonth(strings: strings, month: Int32((components.month ?? 1) - 1), ofYear: Int32((components.year ?? 1970) - 1900))
}

private func phoneCountryString(_ code: String, strings: PresentationStrings) -> String {
    if code == "FT" {
        return strings.Chat_NonContactUser_AnonymousNumber
    }
    var flag = ""
    for scalar in code.uppercased().unicodeScalars {
        if scalar.value >= 65 && scalar.value <= 90, let symbol = UnicodeScalar(127397 + scalar.value) {
            flag.unicodeScalars.append(symbol)
        }
    }
    let name = Locale(identifier: strings.baseLanguageCode).localizedString(forRegionCode: code) ?? code
    return flag.isEmpty ? name : "\(flag) \(name)"
}

private func registrationString(userId: Int64, cachedData: CachedUserData?, date: AyuRegistrationDate, strings: PresentationStrings) -> String? {
    // Telegram's own answer, "MM.YYYY", which it gives for a non-contact who wrote first.
    if let registrationDate = cachedData?.peerStatusSettings?.registrationDate {
        let components = registrationDate.components(separatedBy: ".")
        if components.count == 2, let month = Int32(components[0]), let year = Int32(components[1]), month >= 1, month <= 12 {
            return stringForMonth(strings: strings, month: month - 1, ofYear: year - 1900)
        }
    }
    switch date {
    case .loading:
        return nil
    case let .date(timestamp):
        return stringForDate(timestamp: timestamp, strings: strings)
    case .unknown:
        switch ayuEstimatedRegistrationDate(userId: userId) {
        case let .before(timestamp):
            return "раньше: \(monthString(timestamp: timestamp, strings: strings))"
        case let .about(timestamp):
            return "≈ \(monthString(timestamp: timestamp, strings: strings))"
        case let .after(timestamp):
            return "позже: \(monthString(timestamp: timestamp, strings: strings))"
        }
    }
}

public func ayuProfileRows(data: PeerInfoScreenData, extras: AyuProfileExtras, accountPeerId: EnginePeer.Id, strings: PresentationStrings) -> [AyuProfileRow] {
    guard let peer = data.peer else {
        return []
    }
    var rows: [AyuProfileRow] = []
    let rawId = peer.id.id._internalGetInt64Value()

    if AyuSettings.showPeerId {
        // The Bot API form.
        let botApiId: Int64
        if peer.id.namespace == Namespaces.Peer.CloudChannel {
            botApiId = -(1000000000000 + rawId)
        } else if peer.id.namespace == Namespaces.Peer.CloudGroup {
            botApiId = -rawId
        } else {
            botApiId = rawId
        }
        rows.append(AyuProfileRow(id: "ayuPeerId", label: "ID", value: "\(botApiId)"))
    }

    let cachedUserData = data.cachedData as? CachedUserData
    if AyuSettings.showDataCenter {
        var parts: [String] = []
        if let resource = peer.smallProfileImage?.resource as? CloudPeerPhotoSizeMediaResource {
            parts.append("DC\(resource.datacenterId)")
        }
        if let phoneCountry = cachedUserData?.peerStatusSettings?.phoneCountry, !phoneCountry.isEmpty {
            parts.append(phoneCountryString(phoneCountry, strings: strings))
        }
        if !parts.isEmpty {
            rows.append(AyuProfileRow(id: "ayuDataCenter", label: "дата-центр", value: parts.joined(separator: " · ")))
        }
    }

    if AyuSettings.showChatCreationDate, let timestamp = extras.creationTimestamp {
        rows.append(AyuProfileRow(id: "ayuCreationDate", label: "дата создания", value: stringForDate(timestamp: timestamp, strings: strings)))
    }

    if AyuSettings.showChatJoinDate, let timestamp = extras.joinTimestamp {
        rows.append(AyuProfileRow(id: "ayuJoinDate", label: "дата вступления в \(extras.joinedChatTitle ?? "чат")", value: stringForDate(timestamp: timestamp, strings: strings)))
    }

    if case let .user(user) = peer {
        if AyuSettings.showRegistrationDate, let value = registrationString(userId: rawId, cachedData: cachedUserData, date: extras.registrationDate, strings: strings) {
            rows.append(AyuProfileRow(id: "ayuRegistrationDate", label: "дата регистрации", value: value))
        }
        if user.flags.contains(.mutualContact), user.id != accountPeerId {
            rows.append(AyuProfileRow(id: "ayuMutualContact", label: "контакт", value: "взаимный"))
        }
    }
    return rows
}
