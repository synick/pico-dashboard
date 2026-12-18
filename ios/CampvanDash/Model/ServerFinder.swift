import Foundation
import Network
import Observation

/// A campvan-dash server found on the local network.
struct FoundServer: Identifiable, Hashable {
    var url: URL
    var name: String
    var version: String?
    var monitorOnline: Bool
    var viaBonjour: Bool
    var id: String { url.absoluteString }
}

/// Finds campvan-dash servers two ways at once:
/// - Bonjour: the server announces `_campvan._tcp` (needs host networking).
/// - A sweep of the phone's Wi-Fi subnet, asking each address for
///   `/api/health`. Slower, but works where multicast doesn't.
@MainActor
@Observable
final class ServerFinder {
    private(set) var servers: [FoundServer] = []
    private(set) var scanning = false
    private(set) var progress: Double = 0
    private(set) var note: String?

    /// Ports to try in the sweep: the server's default, plus the replay
    /// server's port in debug builds.
    static let ports: [Int] = {
        #if DEBUG
        return [8080, 8081]
        #else
        return [8080]
        #endif
    }()

    private var browser: NWBrowser?
    private var sweepTask: Task<Void, Never>?
    private var connections: [NWConnection] = []

    func start() {
        stop()
        servers = []
        note = nil
        scanning = true
        progress = 0
        startBonjour()
        sweepTask = Task { [weak self] in
            await self?.sweep()
            guard let self, !Task.isCancelled else { return }
            self.scanning = false
            self.progress = 1
            if self.servers.isEmpty {
                self.note = "Nothing found. Check the phone is on the van's Wi-Fi and Local Network access is allowed for Campvan in iOS Settings → Privacy & Security → Local Network."
            }
        }
    }

    func stop() {
        sweepTask?.cancel()
        sweepTask = nil
        browser?.cancel()
        browser = nil
        connections.forEach { $0.cancel() }
        connections = []
        scanning = false
    }

    // MARK: - Bonjour

    private func startBonjour() {
        let b = NWBrowser(for: .bonjour(type: "_campvan._tcp", domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            MainActor.assumeIsolated {
                for r in results {
                    if case let .service(name, _, _, _) = r.endpoint {
                        self?.resolve(r.endpoint, name: name)
                    }
                }
            }
        }
        b.start(queue: .main)
        browser = b
    }

    /// Connect to the service just long enough to learn its address.
    private func resolve(_ endpoint: NWEndpoint, name: String) {
        let params = NWParameters.tcp
        if let ip = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ip.version = .v4
        }
        let conn = NWConnection(to: endpoint, using: params)
        connections.append(conn)
        conn.stateUpdateHandler = { [weak self, weak conn] state in
            MainActor.assumeIsolated {
                guard let conn else { return }
                switch state {
                case .ready:
                    if case let .hostPort(host, port)? = conn.currentPath?.remoteEndpoint,
                       let url = Self.url(host: host, port: port) {
                        let label = name.replacingOccurrences(of: "campvan-dash on ", with: "")
                        Task { await self?.probe(url, name: label, viaBonjour: true) }
                    }
                    conn.cancel()
                case .failed, .waiting:
                    conn.cancel()
                default:
                    break
                }
            }
        }
        conn.start(queue: .main)
    }

    private nonisolated static func url(host: NWEndpoint.Host, port: NWEndpoint.Port) -> URL? {
        var h: String
        switch host {
        case .ipv4(let a): h = "\(a)"
        case .ipv6(let a): h = "[\(a)]"
        case .name(let n, _): h = n
        @unknown default: return nil
        }
        if let pct = h.firstIndex(of: "%") { h = String(h[..<pct]) }   // drop "%en0"
        return URL(string: "http://\(h):\(port.rawValue)")
    }

    // MARK: - Subnet sweep

    private func sweep() async {
        let hosts = LocalNetwork.ipv4Interfaces().flatMap(LocalNetwork.hosts(in:))
        var targets: [URL] = []
        #if targetEnvironment(simulator)
        // The simulator shares the Mac's network: try a server on the Mac itself first.
        for p in Self.ports { targets.append(URL(string: "http://127.0.0.1:\(p)")!) }
        #endif
        for h in Set(hosts).sorted() {
            for p in Self.ports { if let u = URL(string: "http://\(h):\(p)") { targets.append(u) } }
        }
        guard !targets.isEmpty else {
            note = "Not connected to Wi-Fi, so only Bonjour can search."
            return
        }

        let total = Double(targets.count)
        var done = 0.0
        var next = targets.makeIterator()
        await withTaskGroup(of: (URL, Health?).self) { group in
            func add() -> Bool {
                guard let u = next.next() else { return false }
                group.addTask { (u, await Self.health(u, timeout: 1.2)) }
                return true
            }
            for _ in 0..<64 { if !add() { break } }
            while let (url, health) = await group.next() {
                if Task.isCancelled { group.cancelAll(); return }
                done += 1
                progress = done / total
                if let health { record(url, name: url.host() ?? url.absoluteString, health: health, viaBonjour: false) }
                _ = add()
            }
        }
    }

    // MARK: - Health check

    struct Health: Decodable {
        var ok: Bool
        var service: String?
        var online: Bool?
        var mode: String?
        var version: String?

        /// Older servers lack "service"; they still answer with mode + online.
        var isCampvan: Bool { ok && (service == "campvan-dash" || (service == nil && mode != nil && online != nil)) }
    }

    private static let probeSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 2
        cfg.timeoutIntervalForResource = 3
        cfg.waitsForConnectivity = false
        cfg.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: cfg)
    }()

    /// Ask one address for /api/health, giving up after `timeout` seconds
    /// whatever URLSession's own timers do (an absent host can stall far longer).
    nonisolated static func health(_ base: URL, timeout: TimeInterval) async -> Health? {
        await withTaskGroup(of: Health?.self) { group in
            group.addTask { await fetchHealth(base, timeout: timeout) }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeout))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    private nonisolated static func fetchHealth(_ base: URL, timeout: TimeInterval) async -> Health? {
        var req = URLRequest(url: base.appendingPathComponent("api/health"))
        req.timeoutInterval = timeout
        guard let (data, resp) = try? await probeSession.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let h = try? JSONDecoder().decode(Health.self, from: data), h.isCampvan
        else { return nil }
        return h
    }

    private func probe(_ url: URL, name: String, viaBonjour: Bool) async {
        if let h = await Self.health(url, timeout: 3) {
            record(url, name: name, health: h, viaBonjour: viaBonjour)
        }
    }

    private func record(_ url: URL, name: String, health: Health, viaBonjour: Bool) {
        if let i = servers.firstIndex(where: { $0.url.host() == url.host() && $0.url.port == url.port }) {
            if viaBonjour { servers[i].name = name; servers[i].viaBonjour = true }
            return
        }
        servers.append(FoundServer(url: url, name: name, version: health.version,
                                   monitorOnline: health.online ?? false, viaBonjour: viaBonjour))
        servers.sort { ($0.viaBonjour ? 0 : 1, $0.name) < ($1.viaBonjour ? 0 : 1, $1.name) }
    }
}

/// The phone's own Wi-Fi / Ethernet IPv4 networks.
enum LocalNetwork {
    struct IPv4Net: Hashable { var address: UInt32; var mask: UInt32 }

    static func ipv4Interfaces() -> [IPv4Net] {
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return [] }
        defer { freeifaddrs(ifap) }
        var out: [IPv4Net] = []
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let i = p.pointee
            guard let sa = i.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET), let nm = i.ifa_netmask
            else { continue }
            let flags = Int32(i.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            // Wi-Fi and Ethernet only: not cellular (pdp_ip) or VPN (utun).
            let name = String(cString: i.ifa_name)
            guard name.hasPrefix("en") else { continue }
            let addr = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let mask = nm.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            if isPrivate(addr) { out.append(IPv4Net(address: addr, mask: mask)) }
        }
        return Array(Set(out))
    }

    /// Every host address on the network. Networks bigger than /22 are
    /// narrowed to the /24 around the phone, to keep the sweep quick.
    static func hosts(in net: IPv4Net) -> [String] {
        var mask = net.mask
        if mask.nonzeroBitCount < 22 { mask = 0xFFFF_FF00 }
        let base = net.address & mask
        let broadcast = base | ~mask
        guard broadcast > base &+ 1 else { return [] }
        return (base + 1 ..< broadcast).filter { $0 != net.address || isSimulator }.map(dotted)
    }

    private static var isSimulator: Bool {
        #if targetEnvironment(simulator)
        true
        #else
        false
        #endif
    }

    static func isPrivate(_ a: UInt32) -> Bool {
        let b0 = a >> 24, b1 = (a >> 16) & 0xFF
        return b0 == 10 || (b0 == 172 && (16...31).contains(b1)) || (b0 == 192 && b1 == 168)
    }

    static func dotted(_ a: UInt32) -> String {
        "\(a >> 24).\((a >> 16) & 0xFF).\((a >> 8) & 0xFF).\(a & 0xFF)"
    }
}
