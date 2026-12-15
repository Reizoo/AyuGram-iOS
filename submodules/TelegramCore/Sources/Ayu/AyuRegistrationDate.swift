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

/// Known (user id, registration time) points, from the public telegram-account-age-estimator table. Its points that go
/// back in time are left out, and so is its last one (5.5 billion, 2024), which does not fit the ids of those years.
private let ayuRegistrationPoints: [(id: Int64, timestamp: Int64)] = [
    (2768409, 1383264000), (7679610, 1388448000), (11538514, 1391212000), (15835244, 1392940000),
    (23646077, 1393459000), (38015510, 1393632000), (44634663, 1399334000), (46145305, 1400198000),
    (54845238, 1411257000), (63263518, 1414454000), (101260938, 1425600000), (101323197, 1426204000),
    (111220210, 1429574000), (122600695, 1437782000), (124872445, 1439856000), (130029930, 1441324000),
    (133909606, 1444176000), (157242073, 1446768000), (171295414, 1457481000), (181783990, 1460246000),
    (222021233, 1465344000), (225034354, 1466208000), (278941742, 1473465000), (285253072, 1476835000),
    (294851037, 1479600000), (297621225, 1481846000), (328594461, 1482969000), (337808429, 1487707000),
    (341546272, 1487782000), (352940995, 1487894000), (369669043, 1490918000), (400169472, 1501459000),
    (805158066, 1563208000), (1974255900, 1634000000)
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

private struct SwiftgramAccess {
    var tokens: [Int64: (token: String, expiration: Double)] = [:]
    var blockedUntil: Double = 0.0
}

private let swiftgramAccess = Atomic<SwiftgramAccess>(value: SwiftgramAccess())

/// The server refused or did not answer: the sign-in is made anew, and not before the retry interval.
private func blockSwiftgram() {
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
            if status != 200 && status != 404 && (error as? URLError)?.code != .cancelled {
                blockSwiftgram()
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
            blockSwiftgram()
            Logger.shared.log("AyuRegistrationDate", "has token: \(token != nil), has device token: \(deviceToken != nil)")
            return .single(nil)
        }
        return swiftgramRegistrationDate(userId: userId, token: token, deviceToken: deviceToken)
    }
    |> timeout(20.0, queue: Queue.concurrentDefaultQueue(), alternate: .single(nil))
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
