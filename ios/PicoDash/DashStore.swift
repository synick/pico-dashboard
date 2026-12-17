import Foundation
import Observation

/// Polls pico-dash every couple of seconds. One shared instance feeds both
/// the phone screen and CarPlay.
@MainActor
@Observable
final class DashStore {
    static let shared = DashStore()

    enum Status: Equatable { case idle, connecting, live, failed(String) }

    var snapshot = Snapshot()
    var status: Status = .idle {
        didSet { if status != oldValue { listeners.values.forEach { $0(snapshot) } } }
    }
    var lastUpdate: Date?
    /// Where pico-dash runs, e.g. http://raspberrypi.local:8080
    var server: String {
        didSet { UserDefaults.standard.set(server, forKey: "server"); restart() }
    }

    private var task: Task<Void, Never>?
    private var listeners: [UUID: (Snapshot) -> Void] = [:]

    private init() {
        server = UserDefaults.standard.string(forKey: "server") ?? ""
    }

    var configured: Bool { URL(string: normalized(server))?.host != nil }

    func start() { if task == nil { restart() } }

    func restart() {
        task?.cancel()
        status = configured ? .connecting : .idle
        guard configured else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.poll()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    /// CarPlay templates subscribe here; called on every new snapshot.
    @discardableResult
    func observe(_ f: @escaping (Snapshot) -> Void) -> UUID {
        let id = UUID(); listeners[id] = f; f(snapshot); return id
    }
    func stopObserving(_ id: UUID) { listeners[id] = nil }

    private func poll() async {
        guard let url = URL(string: normalized(server) + "/api/stats") else { return }
        var req = URLRequest(url: url, timeoutInterval: 5)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let snap = try JSONDecoder().decode(Snapshot.self, from: data)
            snapshot = snap
            lastUpdate = Date()
            status = .live
            listeners.values.forEach { $0(snap) }
        } catch is CancellationError {
        } catch {
            status = .failed(Self.plain(error))
        }
    }

    func normalized(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty, !t.contains("://") { t = "http://" + t }
        while t.hasSuffix("/") { t.removeLast() }
        return t
    }

    private static func plain(_ e: Error) -> String {
        switch (e as? URLError)?.code {
        case .timedOut?, .cannotConnectToHost?, .cannotFindHost?, .networkConnectionLost?:
            return "Can't reach the dashboard. Is your phone on the same Wi-Fi?"
        case .notConnectedToInternet?: return "Your phone isn't on Wi-Fi."
        case .badServerResponse?, .badURL?: return "That address isn't a pico-dash dashboard."
        default: return e is DecodingError ? "That address isn't a pico-dash dashboard." : e.localizedDescription
        }
    }
}
