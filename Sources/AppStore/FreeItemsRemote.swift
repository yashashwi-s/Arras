import AppKit
import Foundation

// MARK: - Remote Free Items

/// Refreshes which Pro items are free from a static JSON file in the public repository, so
/// the developer can change the free set (for example Snow for a holiday) without shipping an
/// update. The request carries no identifier, account, cookie or credential; the response is a
/// short public list validated by `FreeItemsConfig.decode`. Failures keep the cached list.
@MainActor
final class FreeItemsRemote {
    static let shared = FreeItemsRemote()

    static let url = URL(string: "https://raw.githubusercontent.com/yashashwi-s/Arras/main/free-items.json")!
    static let maximumResponseBytes = 32_768
    /// Checked at launch, after wake, and at most this often while running.
    static let refreshInterval: TimeInterval = 6 * 3600

    typealias Transport = @Sendable (URLRequest) async throws -> (status: Int, data: Data)

    private let transport: Transport
    private weak var store: ArrasProStore?
    private var timer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var inFlight: Task<Void, Never>?
    private(set) var lastAttempt: Date?

    init(transport: @escaping Transport = FreeItemsRemote.fetch) {
        self.transport = transport
    }

    func start(store: ArrasProStore) {
        self.store = store
        guard timer == nil else { return }
        refresh()
        let timer = Timer(timeInterval: Self.refreshInterval, repeats: true) { _ in
            Task { @MainActor in FreeItemsRemote.shared.refresh() }
        }
        timer.tolerance = 30 * 60
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { _ in
            Task { @MainActor in
                // Long timers do not count sleep, so a time-boxed entry may have ended meanwhile.
                FreeItemsRemote.shared.store?.refreshFreeItemsWindow()
                FreeItemsRemote.shared.refresh(minimumAge: 15 * 60)
            }
        }
    }

    /// Fetches the list unless one was attempted within `minimumAge`.
    func refresh(minimumAge: TimeInterval = 60) {
        if let lastAttempt, Date().timeIntervalSince(lastAttempt) < minimumAge { return }
        guard inFlight == nil else { return }
        lastAttempt = Date()
        let transport = transport
        inFlight = Task { @MainActor [weak self] in
            defer { self?.inFlight = nil }
            guard let config = await Self.load(transport: transport) else { return }
            self?.store?.applyFreeItems(config)
        }
    }

    nonisolated static func load(transport: Transport) async -> FreeItemsConfig? {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Arras-FreeItems/1", forHTTPHeaderField: "User-Agent")
        guard let response = try? await transport(request), response.status == 200,
              response.data.count <= maximumResponseBytes else { return nil }
        return FreeItemsConfig.decode(response.data)
    }

    // MARK: - Hardened Transport

    private final class RefuseRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    nonisolated static func fetch(_ request: URLRequest) async throws -> (status: Int, data: Data) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 8
        let session = URLSession(configuration: configuration, delegate: RefuseRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < maximumResponseBytes else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return (http.statusCode, data)
    }
}
