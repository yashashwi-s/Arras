#if !ARRAS_APP_STORE
import Foundation

/// Minimal, stateless migration counter for the final Direct (GitHub) 2.6.0 release.
///
/// Sends no installation ID, OS version, hardware info, photo data, or persistent queue.
/// Only counts explicit "Move to App Store" clicks and confirmed import completions so
/// migration conversion can be observed while retiring the Direct edition.
enum MigrationTelemetry {
    enum Event: String, Encodable {
        case moveClicked = "move_clicked"
        case migrationCompleted = "migration_completed"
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

    static let completionPingSentKey = "migration.completionPingSent"

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 5
        return URLSession(configuration: config)
    }()

    static var endpointURL: URL? {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: "ArrasMigrationCounterURL") as? String,
              let url = URL(string: raw),
              url.scheme?.lowercased() == "https" else {
            return nil
        }
        return url
    }

    static func recordMoveClicked(source: Source) {
        send(Payload(event: .moveClicked, source: source, version: Constants.version))
    }

    static func recordMigrationCompleted(defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: completionPingSentKey) else { return }
        defaults.set(true, forKey: completionPingSentKey)
        send(Payload(event: .migrationCompleted, source: .handoff, version: Constants.version))
    }

    private static func send(_ payload: Payload) {
        let env = ProcessInfo.processInfo.environment
        guard env["ARRAS_UNIT_TESTING"] != "1",
              !CommandLine.arguments.contains("--ui-testing"),
              let url = endpointURL,
              let body = try? JSONEncoder().encode(payload) else {
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        session.dataTask(with: request) { _, _, _ in }.resume()
    }
}
#endif
