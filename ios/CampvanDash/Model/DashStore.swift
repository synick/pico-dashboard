import Foundation
import Observation
import UserNotifications

/// One shared connection to the van's dashboard server, used by the phone
/// screens and the CarPlay scene alike.
@MainActor
@Observable
final class DashStore {
    static let shared = DashStore()

    enum Link: Equatable { case notConfigured, connecting, live, failed(String) }

    private(set) var snapshot = Snapshot()
    private(set) var link: Link = .notConfigured
    private(set) var lastUpdate: Date?

    var serverURLString: String {
        didSet {
            UserDefaults.standard.set(serverURLString, forKey: Self.serverKey)
            restart()
        }
    }

    /// Called whenever a new snapshot arrives (CarPlay refreshes from this).
    var onSnapshot: [(Snapshot) -> Void] = []
    /// Called with alarms that just became active.
    var onNewAlarms: [([ActiveAlarm]) -> Void] = []

    private static let serverKey = "serverURL"
    /// Stored as the server address to read the monitor directly instead.
    static let directModeValue = "direct"
    private var direct: PicoDirectClient?
    private(set) var directStatus: PicoDirectClient.Status?

    /// True when the app reads the monitor itself, with no companion server:
    /// live readings only, no history, alarm rules or internet control.
    var isDirect: Bool { serverURLString == Self.directModeValue }
    private var task: URLSessionWebSocketTask?
    private var generation = 0
    private var retryDelay: Double = 1
    private var knownAlarmIDs: Set<String> = []
    private var watchdog: Task<Void, Never>?
    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 8
        cfg.waitsForConnectivity = false
        return URLSession(configuration: cfg)
    }()

    private init() {
        serverURLString = UserDefaults.standard.string(forKey: Self.serverKey) ?? ""
    }

    // MARK: - Server URL

    /// The base URL, with http:// assumed when no scheme was typed.
    var baseURL: URL? {
        var s = serverURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !isDirect else { return nil }
        if !s.contains("://") { s = "http://" + s }
        while s.hasSuffix("/") { s.removeLast() }
        guard let url = URL(string: s), url.host != nil else { return nil }
        return url
    }

    private var socketURL: URL? {
        guard let base = baseURL,
              var c = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        c.scheme = c.scheme == "https" ? "wss" : "ws"
        c.path = (c.path.isEmpty ? "" : c.path) + "/ws"
        return c.url
    }

    // MARK: - Live connection

    func start() {
        guard task == nil else { return }
        connect()
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                self?.checkStale()
            }
        }
    }

    func restart() {
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        retryDelay = 1
        connect()
    }

    private func connect() {
        generation += 1
        if isDirect {
            startDirect()
            return
        }
        stopDirect()
        guard let url = socketURL else {
            link = .notConfigured
            return
        }
        if link != .live { link = .connecting }
        let t = session.webSocketTask(with: url)
        task = t
        t.resume()
        receive(t, generation: generation)
    }

    private func receive(_ t: URLSessionWebSocketTask, generation gen: Int) {
        t.receive { [weak self] result in
            Task { @MainActor in
                guard let self, gen == self.generation else { return }
                switch result {
                case .success(let msg):
                    self.handle(msg)
                    self.receive(t, generation: gen)
                case .failure(let err):
                    self.scheduleRetry(err.localizedDescription)
                }
            }
        }
    }

    private func handle(_ msg: URLSessionWebSocketTask.Message) {
        let data: Data
        switch msg {
        case .data(let d): data = d
        case .string(let s): data = Data(s.utf8)
        @unknown default: return
        }
        guard let snap = try? JSONDecoder().decode(Snapshot.self, from: data) else { return }
        snapshot = snap
        lastUpdate = Date()
        link = .live
        retryDelay = 1

        let fresh = snap.alarms.filter { !knownAlarmIDs.contains($0.id) }
        knownAlarmIDs = Set(snap.alarms.map(\.id))
        if !fresh.isEmpty {
            notify(fresh)
            onNewAlarms.forEach { $0(fresh) }
        }
        onSnapshot.forEach { $0(snap) }
    }

    private func scheduleRetry(_ reason: String) {
        task = nil
        link = .failed(reason)
        let delay = retryDelay
        retryDelay = min(retryDelay * 2, 15)
        let gen = generation
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, gen == self.generation, self.task == nil else { return }
            self.connect()
        }
    }

    // MARK: - Direct mode

    private func startDirect() {
        guard direct == nil else { return }
        link = .connecting
        let d = PicoDirectClient()
        d.onSnapshot = { [weak self] snap in
            guard let self else { return }
            self.snapshot = snap
            self.lastUpdate = Date()
            self.onSnapshot.forEach { $0(snap) }
        }
        d.onStatus = { [weak self] st in
            guard let self else { return }
            self.directStatus = st
            switch st {
            case .listening, .readingDevices: self.link = .connecting
            case .live: self.link = .live
            case .failed(let why): self.link = .failed(why)
            }
        }
        direct = d
        d.start()
    }

    private func stopDirect() {
        direct?.stop()
        direct = nil
        directStatus = nil
    }

    /// The server pushes every second; a silent socket after a suspend is dead.
    private func checkStale() {
        guard !isDirect, link == .live, let last = lastUpdate, Date().timeIntervalSince(last) > 10 else { return }
        restart()
    }

    // MARK: - Alarms → notifications

    func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    private func notify(_ alarms: [ActiveAlarm]) {
        for a in alarms {
            let content = UNMutableNotificationContent()
            content.title = a.label
            content.body = "Now \(Fmt.num(a.value, 1, a.unit ?? "")), limit \(a.condition) \(Fmt.num(a.limit, 1, a.unit ?? ""))"
            if a.silent != true { content.sound = .defaultCritical }
            content.interruptionLevel = .timeSensitive
            let req = UNNotificationRequest(identifier: "alarm-\(a.id)", content: content, trigger: nil)
            UNUserNotificationCenter.current().add(req)
        }
    }

    // MARK: - REST

    struct APIError: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    private func request<T: Decodable>(_ path: String, method: String = "GET",
                                       query: [URLQueryItem] = [], body: Encodable? = nil) async throws -> T {
        guard let base = baseURL,
              var c = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        else {
            throw APIError(message: isDirect
                ? "This needs the companion server. Without it, Campvan shows live readings only."
                : "Set the server address in Settings.")
        }
        if !query.isEmpty { c.queryItems = query }
        var req = URLRequest(url: c.url!)
        req.httpMethod = method
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONEncoder().encode(body)
        }
        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let detail = (try? JSONDecoder().decode([String: String].self, from: data))?["detail"]
            throw APIError(message: detail ?? "Server answered \(http.statusCode).")
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private struct OK: Decodable {}

    func history(key: String, hours: Double, points: Int = 300) async throws -> HistoryResponse {
        try await request("api/history", query: [
            .init(name: "key", value: key), .init(name: "hours", value: String(hours)),
            .init(name: "points", value: String(points))])
    }

    func alarmRules() async throws -> AlarmsResponse { try await request("api/alarms") }

    func saveAlarmRules(_ rules: [AlarmRule]) async throws {
        struct Body: Encodable { var rules: [AlarmRule] }
        let _: OK = try await request("api/alarms", method: "PUT", body: Body(rules: rules))
    }

    func snooze(_ id: String, minutes: Int) async throws {
        let _: OK = try await request("api/alarms/\(id)/snooze", method: "POST",
                                      query: [.init(name: "minutes", value: String(minutes))])
        knownAlarmIDs.remove(id)
    }

    func dismiss(_ id: String) async throws {
        let _: OK = try await request("api/alarms/\(id)/dismiss", method: "POST")
    }

    func networkStatus() async throws -> NetworkStatus { try await request("api/network/status") }

    func setPrimary(_ feed: String) async throws -> NetworkStatus {
        struct Body: Encodable { var feed: String }
        return try await request("api/network/primary", method: "POST", body: Body(feed: feed))
    }

    func reconnectMonitor() async throws {
        let _: OK = try await request("api/pico/reconnect", method: "POST")
    }
}
