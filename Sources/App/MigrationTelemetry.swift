#if !ARRAS_APP_STORE
import Foundation

/// Anonymous move counter for the final direct (GitHub) 2.6.0 release.
///
/// Each copy counts at most once for choosing Move to App Store and once for a finished
/// move, so the totals read as Macs rather than clicks. A payload holds only the event,
/// where it came from and the app version: no installation ID, OS version, hardware or
/// photo data. This version gets no updates, so a count that can't be delivered stays
/// pending and is tried again at the next launch instead of being lost.
@MainActor
enum MigrationTelemetry {
    enum Event: String, Encodable, CaseIterable {
        case moveClicked = "move_clicked"
        case migrationCompleted = "migration_completed"

        var sentKey: String { "migration.counter.\(rawValue).sent" }
        /// Holds the source while the count is undelivered.
        var pendingKey: String { "migration.counter.\(rawValue).pending" }
        var attemptsKey: String { "migration.counter.\(rawValue).attempts" }
    }

    enum Source: String, Encodable {
        case farewell
        case banner
        case menu
        case handoff
    }

    private struct Payload: Encodable {
        let event: Event
        let source: Source
        let version: String
    }

    /// Delivers one encoded payload and reports the HTTP status, or nil when none arrived.
    typealias Transport = @MainActor (URLRequest, @escaping @MainActor (Int?) -> Void) -> Void

    static let maxAttempts = 20
    private static var inFlight: Set<Event> = []

    private final class RefuseRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 5
        return URLSession(configuration: config, delegate: RefuseRedirects(), delegateQueue: nil)
    }()

    static var endpointURL: URL? {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: "ArrasMigrationCounterURL") as? String,
              let url = URL(string: raw),
              url.scheme?.lowercased() == "https" else {
            return nil
        }
        return url
    }

    private static var isSuppressed: Bool {
        ProcessInfo.processInfo.environment["ARRAS_UNIT_TESTING"] == "1"
            || CommandLine.arguments.contains("--ui-testing")
    }

    static func recordMoveClicked(source: Source) {
        guard !isSuppressed else { return }
        record(.moveClicked, source: source, defaults: .standard, endpoint: endpointURL, transport: liveTransport)
    }

    static func recordMigrationCompleted() {
        guard !isSuppressed else { return }
        record(.migrationCompleted, source: .handoff, defaults: .standard, endpoint: endpointURL, transport: liveTransport)
    }

    /// Retries counts that an earlier launch couldn't deliver. Sends nothing otherwise.
    static func deliverPendingAtLaunch() {
        guard !isSuppressed else { return }
        deliverPending(defaults: .standard, endpoint: endpointURL, transport: liveTransport)
    }

    static func record(_ event: Event, source: Source, defaults: UserDefaults, endpoint: URL?,
                       transport: Transport) {
        guard !defaults.bool(forKey: event.sentKey) else { return }
        // The first choice wins: it says what made this person move.
        if defaults.string(forKey: event.pendingKey) == nil {
            defaults.set(source.rawValue, forKey: event.pendingKey)
        }
        deliverPending(defaults: defaults, endpoint: endpoint, transport: transport)
    }

    static func deliverPending(defaults: UserDefaults, endpoint: URL?, transport: Transport) {
        guard let endpoint else { return }
        for event in Event.allCases where !inFlight.contains(event) && !defaults.bool(forKey: event.sentKey) {
            guard let source = defaults.string(forKey: event.pendingKey).flatMap(Source.init(rawValue:)),
                  let body = try? JSONEncoder().encode(
                    Payload(event: event, source: source, version: Constants.version)) else { continue }
            let attempts = defaults.integer(forKey: event.attemptsKey)
            guard attempts < maxAttempts else { continue }
            defaults.set(attempts + 1, forKey: event.attemptsKey)
            inFlight.insert(event)
            transport(request(to: endpoint, body: body)) { status in
                inFlight.remove(event)
                guard isFinal(status) else { return }
                defaults.set(true, forKey: event.sentKey)
                defaults.removeObject(forKey: event.pendingKey)
                defaults.removeObject(forKey: event.attemptsKey)
            }
        }
    }

    /// Counted, or refused in a way that another try can't change. Anything else (offline,
    /// rate limited, a missing route or a server fault) is worth trying again.
    static func isFinal(_ status: Int?) -> Bool {
        guard let status else { return false }
        return (200..<300).contains(status) || [400, 403, 410, 413, 415, 422].contains(status)
    }

    private static func request(to url: URL, body: Data) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Arras-Migration/1", forHTTPHeaderField: "User-Agent")
        request.httpBody = body
        return request
    }

    private static let liveTransport: Transport = { request, completion in
        session.dataTask(with: request) { _, response, _ in
            let status = (response as? HTTPURLResponse)?.statusCode
            Task { @MainActor in completion(status) }
        }.resume()
    }
}
#endif
