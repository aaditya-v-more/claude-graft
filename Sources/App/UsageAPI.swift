import Foundation

/// Reads a plan's live limits from Anthropic's own endpoint, the one Claude
/// Code uses. Better than the figures a profile writes to disk in every way
/// that matters: exact reset times rather than times worked out from history,
/// and current values even for a profile that is not running.
enum UsageAPI {
    static let endpoint = URL(string: "https://api.anthropic.com/api/oauth/usage")!

    /// Every request carrying a borrowed token goes through this. The shared
    /// session's cache stores each request beside its answer, `Authorization`
    /// header and all, in a file under Caches that anything running as the
    /// person can read without asking the keychain.
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        return URLSession(configuration: configuration, delegate: DirectRequests(), delegateQueue: nil)
    }()

    // A redirect must never replay a request carrying a login or a one-time code.
    private final class DirectRequests: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func perform(_ request: URLRequest, attempt: Progress? = nil) throws -> (data: Data?, response: HTTPURLResponse) {
        var result: Result<(Data?, HTTPURLResponse), Error>?
        let finished = DispatchSemaphore(value: 0)
        let task = session.dataTask(with: request) { data, response, error in
            if let error { result = .failure(error) }
            else if let http = response as? HTTPURLResponse { result = .success((data, http)) }
            else { result = .failure(Failure.unreadable) }
            finished.signal()
        }
        attempt?.cancellationHandler = { task.cancel() }
        defer { attempt?.cancellationHandler = nil }
        guard attempt?.isCancelled != true else { task.cancel(); throw URLError(.cancelled) }
        task.resume()
        // A timed-out caller must not read a result the completion is still writing.
        guard finished.wait(timeout: .now() + request.timeoutInterval + 5) == .success else {
            task.cancel()
            throw URLError(.timedOut)
        }
        guard let result else { throw Failure.unreadable }
        return try result.get()
    }

    struct Reading: Equatable {
        /// Nil when the account has no five-hour limit.
        var fiveHour: Int?
        var week: Int
        var fiveHourReset: Date?
        var weekReset: Date?
        var plan: String?
        var fable: Int? = nil
        var fableReset: Date? = nil
    }

    enum Failure: LocalizedError {
        /// Carries `Retry-After` when the service sends one, so a caller can
        /// wait exactly as long as it was asked to.
        case http(Int, retryAfter: TimeInterval?)
        case unreadable

        var errorDescription: String? {
            switch self {
            case .http(401, _), .http(403, _):
                return L10n.text("That login was refused. Open the profile once so Claude can renew it.")
            case .http(429, _):
                return L10n.text("Anthropic is rate-limiting usage checks. The last figures stay on screen.")
            case .http(let code, _):
                return L10n.format("The usage service answered %ld.", code)
            case .unreadable:
                return L10n.text("The usage service sent something unexpected.")
            }
        }
    }

    /// Blocking; call it off the main thread.
    static func fetch(token: String, timeout: TimeInterval = 10) throws -> Reading {
        guard let reading = reading(from: try answer(endpoint, token: token, timeout: timeout))
        else { throw Failure.unreadable }
        return reading
    }

    static let whose = URL(string: "https://api.anthropic.com/api/oauth/profile")!

    /// Whose login a token is, for the address shown beside a Claude.
    /// Blocking, like `fetch`.
    static func identity(token: String, timeout: TimeInterval = 10) -> (account: String, address: String)? {
        (try? answer(whose, token: token, timeout: timeout)).flatMap(identity(from:))
    }

    static func identity(from body: [String: Any]) -> (account: String, address: String)? {
        guard let account = body["account"] as? [String: Any],
              let uuid = account["uuid"] as? String,
              let address = (account["email"] ?? account["email_address"]) as? String,
              !uuid.isEmpty, !address.isEmpty
        else { return nil }
        return (uuid, address)
    }

    /// The account and organization a login Graft did not make belongs to:
    /// Pi's. Blocking, like `fetch`.
    static func owner(token: String, timeout: TimeInterval = 10) -> CommandLineLogin.Account? {
        (try? answer(whose, token: token, timeout: timeout)).flatMap(owner(from:))
    }

    static func owner(from body: [String: Any]) -> CommandLineLogin.Account? {
        guard let account = body["account"] as? [String: Any],
              let uuid = account["uuid"] as? String, !uuid.isEmpty else { return nil }
        let organization = body["organization"] as? [String: Any]
        return CommandLineLogin.Account(account: uuid,
                                        organization: (organization?["uuid"] as? String)?.lowercased(),
                                        email: (account["email"] ?? account["email_address"]) as? String,
                                        organizationName: organization?["name"] as? String)
    }

    private static func answer(_ url: URL, token: String, timeout: TimeInterval) throws -> [String: Any] {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token.trimmingCharacters(in: .whitespacesAndNewlines))",
                         forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")

        let (payload, http) = try perform(request)
        let code = http.statusCode
        guard code == 200 else {
            let header = http.value(forHTTPHeaderField: "Retry-After")
            throw Failure.http(code, retryAfter: PoolLimits.retryDelay(header))
        }
        guard let payload,
              let body = try? JSONSerialization.jsonObject(with: payload) as? [String: Any]
        else { throw Failure.unreadable }
        return body
    }

    /// Separated from the request so the shape of the answer can be tested.
    static func reading(from body: [String: Any]) -> Reading? {
        // Since November 2026 an account with no five-hour limit is sent
        // `five_hour: null`, or no key at all, while a limited one gets the
        // window even idle, at zero. Anything else there is an answer this
        // cannot read, and reading it as no limit would hide a real one.
        let sent = body["five_hour"].map { !($0 is NSNull) } ?? false
        let session = window(body["five_hour"])
        if sent, session == nil { return nil }
        let weekly = window(body["seven_day"])
        if let value = body["seven_day"], !(value is NSNull), weekly == nil { return nil }
        guard session != nil || weekly != nil else { return nil }
        let fable = fableWindow(body["limits"])
        return Reading(fiveHour: session?.used,
                       week: weekly?.used ?? 0,
                       fiveHourReset: session?.resets,
                       weekReset: weekly?.resets,
                       plan: (body["subscription_type"] as? String)?.capitalized,
                       fable: fable?.used,
                       fableReset: fable?.resets)
    }

    private static func window(_ value: Any?) -> (used: Int, resets: Date?)? {
        guard let object = value as? [String: Any],
              let used = percentage(object["utilization"])
        else { return nil }
        return (used, date(object["resets_at"]))
    }

    private static func fableWindow(_ value: Any?) -> (used: Int, resets: Date?)? {
        guard let limits = value as? [[String: Any]],
              let limit = limits.first(where: {
                  guard $0["kind"] as? String == "weekly_scoped",
                        let scope = $0["scope"] as? [String: Any],
                        let model = scope["model"] as? [String: Any],
                        let name = model["display_name"] as? String
                  else { return false }
                  return name.localizedCaseInsensitiveContains("fable")
              }),
              let used = percentage(limit["percent"])
                ?? percentage(limit["utilization"])
        else { return nil }
        return (used, date(limit["resets_at"]))
    }

    // JSON booleans bridge to NSNumber too, and must not count as a reading.
    private static func number(_ value: Any?) -> Double? {
        guard let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() else { return nil }
        return value.doubleValue
    }

    private static func percentage(_ value: Any?) -> Int? {
        guard let used = number(value), used >= 0 else { return nil }
        return Int(exactly: used.rounded())
    }

    /// `resets_at` comes back as an ISO timestamp, occasionally as epoch seconds.
    private static func date(_ value: Any?) -> Date? {
        if let text = value as? String {
            let withFraction = ISO8601DateFormatter()
            withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return withFraction.date(from: text) ?? ISO8601DateFormatter().date(from: text)
        }
        return PoolLimits.reset(number(value))
    }
}
