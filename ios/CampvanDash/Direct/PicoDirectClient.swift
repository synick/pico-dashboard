import Foundation
import Network

/// Reads the van's monitor directly, without the companion server, the way
/// backend/simarine/client.py does:
/// - listens for its UDP broadcasts on 43210 (sensor state about 10x/s);
/// - reads the device list (names, capacities) in a short TCP exchange on
///   5001, then closes it, because the monitor serves one TCP client at a
///   time and its own phone app needs that slot too.
///
/// On a real iPhone, receiving broadcasts needs Apple's multicast
/// networking entitlement (com.apple.developer.networking.multicast).
@MainActor
final class PicoDirectClient {
    enum Status: Equatable {
        case listening            // nothing heard yet
        case readingDevices(String)
        case live(String)
        case failed(String)
    }

    private(set) var status: Status = .listening
    private(set) var monitorIP: String?
    var onSnapshot: ((Snapshot) -> Void)?
    var onStatus: ((Status) -> Void)?

    private var devices: [PicoDevice] = []
    private var slotsUsed = 0
    private var state: [Int: PicoProtocol.Value] = [:]
    private var lastSeen: Date?
    private var socketFD: Int32 = -1
    private var readSource: DispatchSourceRead?
    private var ticker: Task<Void, Never>?
    private var discovering = false
    private var discoveryBackoff: TimeInterval = 5
    private var nextDiscoveryAt = Date.distantPast

    static let offlineAfter: TimeInterval = 15
    static let rediscoverEvery: TimeInterval = 600

    // MARK: - Lifecycle

    func start() {
        guard socketFD < 0 else { return }
        do {
            try openSocket()
        } catch {
            setStatus(.failed("Can't listen on UDP \(PicoProtocol.udpPort): \(error.localizedDescription)"))
            return
        }
        setStatus(.listening)
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                self?.tick()
            }
        }
    }

    func stop() {
        ticker?.cancel(); ticker = nil
        readSource?.cancel(); readSource = nil
        socketFD = -1
        state = [:]; lastSeen = nil
    }

    private func setStatus(_ s: Status) {
        guard s != status else { return }
        status = s
        onStatus?(s)
    }

    // MARK: - UDP

    private func openSocket() throws {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = PicoProtocol.udpPort.bigEndian
        addr.sin_addr.s_addr = INADDR_ANY
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard rc == 0 else {
            let err = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            close(fd)
            throw err
        }
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        src.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.readDatagrams(fd) }
        }
        src.setCancelHandler { close(fd) }
        src.resume()
        socketFD = fd
        readSource = src
    }

    private func readDatagrams(_ fd: Int32) {
        var buf = [UInt8](repeating: 0, count: 4096)
        var from = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let n = withUnsafeMutablePointer(to: &from) { fp in
            fp.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buf, buf.count, 0, $0, &len) }
        }
        guard n > 0 else { return }
        let ip = String(cString: inet_ntoa(from.sin_addr))
        handle(Array(buf[0..<n]), from: ip)
    }

    func handle(_ data: [UInt8], from ip: String) {
        guard let frame = try? PicoProtocol.parseFrame(data) else { return }
        if monitorIP == nil {
            monitorIP = ip
            nextDiscoveryAt = .distantPast
        }
        guard ip == monitorIP, frame.msgType == PicoProtocol.msgSensorState,
              let props = try? PicoProtocol.parseProperties(frame.payload) else { return }
        state = props.values
        lastSeen = Date()
        if !devices.isEmpty, let maxSlot = props.values.keys.max(), maxSlot >= slotsUsed {
            nextDiscoveryAt = .distantPast      // layout changed: re-read devices
        }
    }

    // MARK: - Once a second

    private func tick() {
        let now = Date()
        let online = lastSeen.map { now.timeIntervalSince($0) < Self.offlineAfter } ?? false
        if let ip = monitorIP, !discovering, now >= nextDiscoveryAt { discover(ip) }
        if let ip = monitorIP {
            if online && !devices.isEmpty { setStatus(.live(ip)) }
            else if !online && !devices.isEmpty { setStatus(.failed("The monitor at \(ip) went quiet.")) }
        }
        guard !devices.isEmpty else { return }
        onSnapshot?(PicoDecoder.snapshot(devices: devices, state: state, online: online,
                                         lastSeenAgo: lastSeen.map { now.timeIntervalSince($0) }))
    }

    // MARK: - TCP device list

    private func discover(_ ip: String) {
        discovering = true
        if devices.isEmpty { setStatus(.readingDevices(ip)) }
        Task { [weak self] in
            do {
                let found = try await Self.readDevices(ip: ip)
                guard let self else { return }
                var devs = found
                self.slotsUsed = PicoDevice.assignSlots(&devs)
                self.devices = devs
                self.discoveryBackoff = 5
                self.nextDiscoveryAt = Date().addingTimeInterval(Self.rediscoverEvery)
            } catch {
                guard let self else { return }
                if self.devices.isEmpty {
                    self.setStatus(.failed("Heard the monitor at \(ip) but couldn't read its devices: \(error.localizedDescription). Is its phone app connected? It serves one app at a time."))
                }
                self.nextDiscoveryAt = Date().addingTimeInterval(self.discoveryBackoff)
                self.discoveryBackoff = min(self.discoveryBackoff * 2, 60)
            }
            self?.discovering = false
        }
    }

    /// Count the devices, then ask for each one's properties, on one TCP connection.
    nonisolated static func readDevices(ip: String) async throws -> [PicoDevice] {
        let conn = TCPExchange(host: ip, port: PicoProtocol.tcpPort)
        try await conn.open()
        defer { conn.close() }
        let count = try PicoProtocol.parseDeviceCount(
            PicoProtocol.parseFrame(try await conn.ask(PicoProtocol.deviceCountRequest())))
        var out: [PicoDevice] = []
        for id in 0..<count {
            let f = try PicoProtocol.parseFrame(try await conn.ask(PicoProtocol.deviceInfoRequest(id)))
            out.append(PicoDevice(id: id, props: try PicoProtocol.parseProperties(f.payload)))
        }
        return out
    }
}

/// One request/response TCP conversation with a 5 s timeout per step.
final class TCPExchange: @unchecked Sendable {
    private let conn: NWConnection
    private let queue = DispatchQueue(label: "pico.tcp")

    init(host: String, port: UInt16) {
        conn = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
    }

    func open() async throws {
        try await withTimeout(5) { [conn, queue] in
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                let once = Once()
                conn.stateUpdateHandler = { st in
                    switch st {
                    case .ready: once.run { c.resume() }
                    case .failed(let e), .waiting(let e): once.run { c.resume(throwing: e) }
                    case .cancelled: once.run { c.resume(throwing: CancellationError()) }
                    default: break
                    }
                }
                conn.start(queue: queue)
            }
        }
    }

    func close() { conn.cancel() }

    /// Send a request and read one whole frame back.
    func ask(_ request: [UInt8]) async throws -> [UInt8] {
        try await withTimeout(5) { [conn] in
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                conn.send(content: Data(request), completion: .contentProcessed { e in
                    if let e { c.resume(throwing: e) } else { c.resume() }
                })
            }
            var buf: [UInt8] = []
            while true {
                let chunk: Data = try await withCheckedThrowingContinuation { c in
                    conn.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, done, err in
                        if let err { c.resume(throwing: err) }
                        else if let data, !data.isEmpty { c.resume(returning: data) }
                        else if done { c.resume(throwing: PicoProtocol.ProtocolError("connection closed")) }
                        else { c.resume(returning: Data()) }
                    }
                }
                buf += chunk
                if let want = PicoProtocol.expectedLength(buf), buf.count >= want {
                    return Array(buf[0..<want])
                }
            }
        }
    }
}

/// Runs its closure the first time only (continuations must resume once).
final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func run(_ f: () -> Void) {
        lock.lock(); defer { lock.unlock() }
        guard !done else { return }
        done = true
        f()
    }
}

struct TimeoutError: LocalizedError {
    var errorDescription: String? { "timed out" }
}

func withTimeout<T: Sendable>(_ seconds: Double, _ op: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await op() }
        group.addTask {
            try await Task.sleep(for: .seconds(seconds))
            throw TimeoutError()
        }
        let result = try await group.next()!
        group.cancelAll()
        return result
    }
}
