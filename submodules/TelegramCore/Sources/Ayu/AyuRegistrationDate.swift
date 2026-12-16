import Foundation
import Postbox
import SwiftSignalKit
#if canImport(DeviceCheck)
import DeviceCheck
#endif

/// When an account was registered, as far as it is known.
public enum AyuRegistrationDate: Equatable {
    /// Not answered yet.
    case loading
    /// The server has no answer (or is not asked): only an estimate by the id is possible.
    case unknown
    case date(Int32)
}

/// An estimate by the user id: ids grow with time, so a known id on each side bounds the date.
public enum AyuRegistrationEstimate: Equatable {
    case before(Int32)
    case about(Int32)
    case after(Int32)
}

/// (user id, registration time) points: the jobians/telegram-id-age (MIT) and bisnuray/telegram-account-age datasets,
/// smoothed so that time never goes back. Ids are not issued strictly in order: on points left out of the fit the
/// estimate is off by about a month before 2022 and two months after, and by four or five at worst in nine cases of ten.
private let ayuRegistrationPoints: [(id: Int64, timestamp: Int64)] = [
    (1000000, 1380326400), (2768409, 1383264000), (7679610, 1388448000), (11538514, 1391212800),
    (15835244, 1392854400), (23646077, 1393372800), (38015510, 1393632000), (44634663, 1399334400),
    (46145305, 1400112000), (54845238, 1411171200), (63263518, 1414368000), (101260938, 1425600000),
    (101323197, 1426204800), (103204956, 1432987200), (110306839, 1434283200), (116812045, 1437696000),
    (124872445, 1439769600), (127929227, 1442620800), (133909606, 1444176000), (143445125, 1448928000),
    (152079341, 1452211200), (171295414, 1457481600), (181783990, 1460246400), (222021233, 1465344000),
    (225034354, 1466208000), (278941742, 1473465600), (285253072, 1476748800), (294851037, 1479513600),
    (297621225, 1481846400), (328594461, 1485561600), (337808429, 1487635200), (341546272, 1487721600),
    (352940995, 1487894400), (369669043, 1490918400), (400169472, 1501459200), (616816630, 1529625600),
    (681896077, 1532821500), (761859866, 1542540300), (805158066, 1563148800), (925078064, 1563290000),
    (928636984, 1581513420), (1056293946, 1583034030), (1145856008, 1586342040), (1227964864, 1596127860),
    (1382531194, 1600188120), (1658586909, 1613148540), (1660971491, 1613329440), (1692464211, 1615402500),
    (1721844091, 1619293500), (1850686145, 1623780150), (1972424006, 1631669400), (2030606431, 1631992680),
    (2078711279, 1634321820), (2120496865, 1636714020), (2138472342, 1637590800), (5027173742, 1638921600),
    (5045293264, 1642032000), (5058656439, 1645833600), (5115611149, 1645963200), (5146957707, 1646006400),
    (5170390109, 1647043200), (5264321069, 1649116800), (5317829834, 1652024220), (5350664057, 1652687460),
    (5394432429, 1653264000), (5428357996, 1657497600), (5442755368, 1658534400), (5466828134, 1659009600),
    (5509500773, 1660030800), (5601951167, 1665100800), (5744374534, 1667088000), (5795660441, 1667692800),
    (5827119145, 1672876800), (5917717380, 1676419200), (6155707454, 1683936000), (6326011828, 1688688000),
    (6513268158, 1700870400), (6540611293, 1703937600), (6765129195, 1705190400), (7002435197, 1712361600),
    (7085776398, 1715299200), (7233152998, 1719748800), (7273085448, 1720051200), (7360501464, 1723896000),
    (7454492493, 1727827200), (7708562823, 1734566400), (7829910989, 1736985600), (7861486147, 1749081600),
    (8044853035, 1752019200), (8200159552, 1757635200), (8223980896, 1757678400), (8325327280, 1760313600),
    (8384648263, 1761177600), (8393200797, 1761350400), (8461610757, 1763942400), (8559682245, 1765843200),
    (8581974293, 1768608000), (8625334644, 1778025600), (8685059305, 1779062400), (8947299429, 1784980800),
    (8976922282, 1788566400)
]

public func ayuEstimatedRegistrationDate(userId: Int64) -> AyuRegistrationEstimate {
    var previous = ayuRegistrationPoints[0]
    if userId < previous.id {
        return .before(Int32(previous.timestamp))
    }
    for point in ayuRegistrationPoints.dropFirst() {
        if userId <= point.id {
            let progress = Double(userId - previous.id) / Double(point.id - previous.id)
            return .about(Int32(Double(previous.timestamp) + progress * Double(point.timestamp - previous.timestamp)))
        }
        previous = point
    }
    return .after(Int32(previous.timestamp))
}

// The dates come from Swiftgram's server, the way Swiftgram asks it (SGRegDate, SGAPI, SGAPIToken): the account signs
// in with the web app data of their bot, and the request carries this app's own DeviceCheck token.
private let swiftgramApiUrl = "https://api.swiftgram.app/v0"
private let swiftgramWebAppUrl = "https://my.swiftgram.app"
private let swiftgramBotUsername = "SwiftgramBot"
private let swiftgramTokenLifetime: Double = 30.0 * 60.0
/// After a refusal the server is left alone for this long.
private let swiftgramRetryInterval: Double = 10.0 * 60.0
private let registrationDateCacheKey = "ayu.registrationDateCache"
private let swiftgramStatusKey = "ayu.swiftgramStatus"

private struct SwiftgramAccess {
    var tokens: [Int64: (token: String, expiration: Double)] = [:]
    var blockedUntil: Double = 0.0
}

private let swiftgramAccess = Atomic<SwiftgramAccess>(value: SwiftgramAccess())

/// How Swiftgram's server last answered, for the AyuGram settings screen.
public func ayuSwiftgramStatus() -> String? {
    return UserDefaults.standard.string(forKey: swiftgramStatusKey)
}

private func setSwiftgramStatus(_ status: String) {
    UserDefaults.standard.set(status, forKey: swiftgramStatusKey)
}

private struct SwiftgramErrorResponse: Decodable {
    let error: String
}

/// The server refused or did not answer: the sign-in is made anew, and not before the retry interval.
private func blockSwiftgram(status: String) {
    setSwiftgramStatus(status)
    let _ = swiftgramAccess.modify { access in
        var access = access
        access.tokens = [:]
        access.blockedUntil = Date().timeIntervalSince1970 + swiftgramRetryInterval
        return access
    }
}

private struct SwiftgramRegDate: Decodable {
    let from: Int64
    let to: Int64
}

private func swiftgramToken(fromWebAppUrl url: String) -> String? {
    guard let hashIndex = url.firstIndex(of: "#") else {
        return nil
    }
    for parameter in url[url.index(after: hashIndex)...].split(separator: "&") {
        let parts = parameter.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        if parts.count == 2, parts[0] == "tgWebAppData" {
            return String(parts[1]).replacingOccurrences(of: "+", with: "%20").removingPercentEncoding
        }
    }
    return nil
}

private func swiftgramToken(engine: TelegramEngine) -> Signal<String?, NoError> {
    let accountId = engine.account.peerId.id._internalGetInt64Value()
    let now = Date().timeIntervalSince1970
    if let cached = swiftgramAccess.with({ $0.tokens[accountId] }), cached.expiration > now {
        return .single(cached.token)
    }
    return engine.peers.resolvePeerByName(name: swiftgramBotUsername, referrer: nil)
    |> mapToSignal { result -> Signal<EnginePeer?, NoError> in
        guard case let .result(peer) = result else {
            return .complete()
        }
        return .single(peer)
    }
    |> take(1)
    |> mapToSignal { bot -> Signal<String?, NoError> in
        guard let bot = bot else {
            return .single(nil)
        }
        return engine.messages.requestWebView(peerId: bot.id, botId: bot.id, url: swiftgramWebAppUrl, payload: nil, themeParams: nil, fromMenu: true, replyToMessageId: nil, threadId: nil)
        |> map { result -> String? in
            return swiftgramToken(fromWebAppUrl: result.url)
        }
        |> `catch` { _ -> Signal<String?, NoError> in
            return .single(nil)
        }
    }
    |> beforeNext { token in
        if let token = token {
            let _ = swiftgramAccess.modify { access in
                var access = access
                access.tokens[accountId] = (token, now + swiftgramTokenLifetime)
                return access
            }
        }
    }
}

private func deviceCheckToken() -> Signal<String?, NoError> {
    #if canImport(DeviceCheck)
    return Signal { subscriber in
        guard DCDevice.current.isSupported else {
            subscriber.putNext(nil)
            subscriber.putCompletion()
            return EmptyDisposable
        }
        DCDevice.current.generateToken { data, _ in
            subscriber.putNext(data?.base64EncodedString())
            subscriber.putCompletion()
        }
        return EmptyDisposable
    }
    #else
    return .single(nil)
    #endif
}

private func swiftgramRegistrationDate(userId: Int64, token: String, deviceToken: String) -> Signal<Int32?, NoError> {
    return Signal { subscriber in
        guard let url = URL(string: "\(swiftgramApiUrl)/regdate/\(userId)") else {
            subscriber.putNext(nil)
            subscriber.putCompletion()
            return EmptyDisposable
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10.0
        request.setValue("Token \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(deviceToken, forHTTPHeaderField: "Device-Token")
        let task = URLSession.shared.dataTask(with: request, completionHandler: { data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            var result: Int32?
            if status == 200 || status == 404 {
                setSwiftgramStatus(status == 200 ? "отвечает" : "отвечает, но этой даты у него нет")
            } else if (error as? URLError)?.code != .cancelled {
                if status == 0 {
                    blockSwiftgram(status: "не отвечает")
                } else {
                    let reason = data.flatMap { try? JSONDecoder().decode(SwiftgramErrorResponse.self, from: $0) }?.error
                    blockSwiftgram(status: "отказ \(status)" + (reason.flatMap { ", " + String($0.prefix(80)) } ?? ""))
                }
            }
            if status == 200, let data = data, let regDate = try? JSONDecoder().decode(SwiftgramRegDate.self, from: data) {
                result = Int32(clamping: regDate.from / 2 + regDate.to / 2)
            }
            Logger.shared.log("AyuRegistrationDate", "status \(status), has date: \(result != nil)")
            subscriber.putNext(result)
            subscriber.putCompletion()
        })
        task.resume()
        return ActionDisposable {
            task.cancel()
        }
    }
}

func ayuRegistrationDate(engine: TelegramEngine, userId: Int64) -> Signal<AyuRegistrationDate, NoError> {
    let cacheKey = "\(userId)"
    if let cache = UserDefaults.standard.dictionary(forKey: registrationDateCacheKey), let timestamp = cache[cacheKey] as? Int {
        return .single(.date(Int32(clamping: timestamp)))
    }
    if swiftgramAccess.with({ $0.blockedUntil }) > Date().timeIntervalSince1970 {
        return .single(.unknown)
    }
    let request = combineLatest(swiftgramToken(engine: engine), deviceCheckToken())
    |> mapToSignal { token, deviceToken -> Signal<Int32?, NoError> in
        guard let token = token, let deviceToken = deviceToken else {
            blockSwiftgram(status: token == nil ? "не удалось войти через @SwiftgramBot" : "телефон не выдал токен устройства")
            Logger.shared.log("AyuRegistrationDate", "has token: \(token != nil), has device token: \(deviceToken != nil)")
            return .single(nil)
        }
        return swiftgramRegistrationDate(userId: userId, token: token, deviceToken: deviceToken)
    }
    |> timeout(20.0, queue: Queue.concurrentDefaultQueue(), alternate: Signal<Int32?, NoError>.single(nil)
    |> beforeNext { _ in
        blockSwiftgram(status: "не ответил за 20 секунд")
    })
    |> deliverOnMainQueue
    |> map { timestamp -> AyuRegistrationDate in
        if let timestamp = timestamp {
            var cache = UserDefaults.standard.dictionary(forKey: registrationDateCacheKey) ?? [:]
            cache[cacheKey] = Int(timestamp)
            UserDefaults.standard.set(cache, forKey: registrationDateCacheKey)
            return .date(timestamp)
        } else {
            return .unknown
        }
    }
    return Signal<AyuRegistrationDate, NoError>.single(.loading)
    |> then(request)
}
