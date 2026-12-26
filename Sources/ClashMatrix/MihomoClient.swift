import Foundation

enum ControllerError: LocalizedError {
    case unreachable(String)
    case http(Int, String)
    var errorDescription: String? {
        switch self {
        case .unreachable(let m): return m
        case .http(let c, let m): return "HTTP \(c): \(m)"
        }
    }
}

enum ControllerKind: Equatable {
    case tcp(String)
    case unix(String)
}

final class MihomoClient {
    let kind: ControllerKind
    let secret: String
    private let session: URLSession

    init(kind: ControllerKind, secret: String) {
        self.kind = kind
        self.secret = secret
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpMaximumConnectionsPerHost = 128
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 20
        self.session = URLSession(configuration: cfg)
    }

    private func request(path: String, query: [URLQueryItem] = []) throws -> URLRequest {
        let base: URL
        switch kind {
        case .tcp(let addr):
            base = URL(string: "http://\(addr)")!
        case .unix:
            base = URL(string: "http://localhost")!
        }
        var comps = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        comps.path = path
        comps.queryItems = query.isEmpty ? nil : query
        var req = URLRequest(url: comps.url!)
        if !secret.isEmpty {
            req.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        }
        if case .unix(let sock) = kind {
            // URLSession has no unix-socket support; socket mode is handled in MihomoSocketClient.
            _ = sock
        }
        return req
    }

    func version() async throws -> String {
        let req = try request(path: "/version")
        let (data, resp) = try await session.data(for: req)
        try check(resp, data)
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let v = obj["version"] as? String {
            return v
        }
        return String(decoding: data, as: UTF8.self)
    }

    func proxies() async throws -> [String: MihomoProxy] {
        let req = try request(path: "/proxies")
        let (data, resp) = try await session.data(for: req)
        try check(resp, data)
        return try JSONDecoder().decode(MihomoProxiesResponse.self, from: data).proxies
    }

    func delay(proxyName: String, url: String, timeoutMs: Int) async throws -> Int {
        let path = "/proxies/" + proxyName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!
        let req = try request(path: path + "/delay", query: [
            URLQueryItem(name: "url", value: url),
            URLQueryItem(name: "timeout", value: String(timeoutMs)),
        ])
        // URLSession's configured timeout is 15s; the mihomo-side deadline is
        // shorter, but give the core a little headroom so a slow-but-valid
        // result isn't cut off by the client first.
        let (data, resp) = try await session.data(for: req)
        try check(resp, data)
        let decoded = try JSONDecoder().decode(MihomoDelayResponse.self, from: data)
        guard let d = decoded.delay, d > 0 else { throw ControllerError.http(503, "无延迟结果") }
        return d
    }

    private func check(_ resp: URLResponse, _ data: Data) throws {
        guard let http = resp as? HTTPURLResponse else { return }
        if (200...299).contains(http.statusCode) { return }
        let body = String(decoding: data, as: UTF8.self)
        throw ControllerError.http(http.statusCode, String(body.prefix(160)))
    }
}

/// HTTP-over-Unix-socket client for Verge's IPC socket (used when TCP is disabled).
/// Speaks minimal HTTP/1.1: GET only.
final class MihomoSocketClient {
    let socketPath: String
    let secret: String
    /// Per-request deadline for connect/recv. Without it a hung core stalls
    /// the whole test run (and the UI) indefinitely.
    var timeoutSeconds: TimeInterval = 10
    init(socketPath: String, secret: String) {
        self.socketPath = socketPath
        self.secret = secret
    }

    private static func percentEncodeQuery(_ value: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    /// Blocking socket I/O must NOT run on Swift's cooperative thread pool:
    /// Task.detached there is capped at core count (10 on this Mac), so 32
    /// "concurrent" delay requests were really 10 at a time — results came in
    /// slow bursts of ~10 and a full matrix took >90s. An OperationQueue
    /// spawns real threads for blocking work, so all 32 requests are in flight.
    private static let ioQueue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 128
        q.qualityOfService = .userInitiated
        return q
    }()

    private func get(path: String, query: [URLQueryItem] = [], timeoutSeconds overrideTimeout: TimeInterval? = nil) async throws -> Data {
        var fullPath = path
        if !query.isEmpty {
            let qs = query.map { "\(Self.percentEncodeQuery($0.name))=\(Self.percentEncodeQuery($0.value ?? ""))" }
                .joined(separator: "&")
            fullPath += "?" + qs
        }
        let effectiveTimeout = overrideTimeout ?? timeoutSeconds
        // Capture value types only: the socket wait runs off the main actor so
        // a slow core never blocks scrolling/UI during a test run.
        let socketPath = self.socketPath
        let secret = self.secret
        return try await withCheckedThrowingContinuation { cont in
            Self.ioQueue.addOperation {
                do {
                    let data = try Self.fetch(socketPath: socketPath, secret: secret,
                                               fullPath: fullPath, timeoutSeconds: effectiveTimeout)
                    cont.resume(returning: data)
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    private static func fetch(socketPath: String, secret: String, fullPath: String, timeoutSeconds: TimeInterval) throws -> Data {
                do {
                    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
                    guard fd >= 0 else { throw ControllerError.unreachable("socket() 失败") }
                    defer { close(fd) }
                    var addr = sockaddr_un()
                    addr.sun_family = sa_family_t(AF_UNIX)
                    let pathBytes = Array(socketPath.utf8)
                    guard pathBytes.count < MemoryLayout.size(ofValue: addr.sun_path) else {
                        throw ControllerError.unreachable("socket 路径过长")
                    }
                    // Timeouts so a silent peer can't hang the test forever.
                    var tv = timeval(tv_sec: Int(timeoutSeconds), tv_usec: 0)
                    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
                    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
                    withUnsafeMutablePointer(to: &addr.sun_path) { sunPtr in
                        let buf = UnsafeMutableRawPointer(sunPtr).assumingMemoryBound(to: CChar.self)
                        for (i, b) in pathBytes.enumerated() { buf[i] = CChar(bitPattern: b) }
                    }
                    let bindRes = withUnsafePointer(to: &addr) { ptr in
                        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                            connect(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
                        }
                    }
                    guard bindRes == 0 else {
                        throw ControllerError.unreachable("连接 Unix socket 失败（Verge 核心未运行？）")
                    }
                    var req = "GET \(fullPath) HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\nAccept: application/json\r\n"
                    if !secret.isEmpty {
                        req += "Authorization: Bearer \(secret)\r\n"
                    }
                    req += "\r\n"
                    let bytes = Array(req.utf8)
                    let sentTotal: Int = bytes.withUnsafeBufferPointer { buf in
                        var sent = 0
                        while sent < buf.count {
                            let n = send(fd, buf.baseAddress!.advanced(by: sent), buf.count - sent, 0)
                            if n <= 0 { break }
                            sent += n
                        }
                        return sent
                    }
                    guard sentTotal == bytes.count else { throw ControllerError.unreachable("发送请求失败") }
                    var data = Data()
                    var chunk = [UInt8](repeating: 0, count: 8192)
                    while true {
                        let n = recv(fd, &chunk, chunk.count, 0)
                        if n > 0 { data.append(contentsOf: chunk[0..<n]) } else { break }
                    }
                    return data
                } catch {
                    throw error
                }
    }

    private func bodyAndStatus(_ raw: Data) throws -> (Int, Data) {
        guard let sep = raw.range(of: Data([13, 10, 13, 10])) else {
            throw ControllerError.unreachable("响应格式异常")
        }
        let head = String(decoding: raw[..<sep.lowerBound], as: UTF8.self)
        let firstLine = head.components(separatedBy: "\r\n").first ?? ""
        let parts = firstLine.split(separator: " ")
        let status = parts.count >= 2 ? (Int(parts[1]) ?? 0) : 0
        var body = Data(raw[sep.upperBound...])
        // Handle chunked transfer-encoding.
        if head.lowercased().contains("transfer-encoding: chunked") {
            var decoded = Data()
            var rest = body
            while let idx = rest.range(of: Data([13, 10])) {
                let sizeStr = String(decoding: rest[..<idx.lowerBound], as: UTF8.self)
                let size = Int(sizeStr.trimmingCharacters(in: .whitespaces), radix: 16) ?? 0
                if size == 0 { break }
                let start = idx.upperBound
                let end = min(start + size, rest.count)
                decoded.append(rest[start..<end])
                let next = end + 2
                rest = next <= rest.count ? Data(rest[next...]) : Data()
            }
            body = decoded
        }
        return (status, body)
    }

    func version() async throws -> String {
        let raw = try await get(path: "/version")
        let (status, body) = try bodyAndStatus(raw)
        guard (200...299).contains(status) else {
            throw ControllerError.http(status, String(decoding: body, as: UTF8.self))
        }
        if let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
           let v = obj["version"] as? String { return v }
        return String(decoding: body, as: UTF8.self)
    }

    func proxies() async throws -> [String: MihomoProxy] {
        let raw = try await get(path: "/proxies")
        let (status, body) = try bodyAndStatus(raw)
        guard (200...299).contains(status) else {
            throw ControllerError.http(status, String(decoding: body, as: UTF8.self))
        }
        return try JSONDecoder().decode(MihomoProxiesResponse.self, from: body).proxies
    }

    func delay(proxyName: String, url: String, timeoutMs: Int) async throws -> Int {
        // Bound the socket wait by the core-side deadline (+headroom) so a
        // hung core fails this cell instead of stalling the whole run.
        let bound = max(5, Double(timeoutMs) / 1000.0 + 3)
        let encName = proxyName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? proxyName
        let raw = try await get(path: "/proxies/\(encName)/delay", query: [
            URLQueryItem(name: "url", value: url),
            URLQueryItem(name: "timeout", value: String(timeoutMs)),
        ], timeoutSeconds: bound)
        let (status, body) = try bodyAndStatus(raw)
        guard (200...299).contains(status) else {
            throw ControllerError.http(status, "测试失败")
        }
        let decoded = try JSONDecoder().decode(MihomoDelayResponse.self, from: body)
        guard let d = decoded.delay, d > 0 else { throw ControllerError.http(503, "无延迟结果") }
        return d
    }
}

/// Owns the standalone verge-mihomo process used as fallback when Verge's
/// controller is not reachable. Writes a sanitized temp config derived from
/// the selected subscription file.
final class EmbeddedMihomoManager {
    private(set) var process: Process?
    private(set) var port: Int = 19090
    private var workDir: URL?
    var isRunning: Bool { process?.isRunning ?? false }
    var binaryPath: String? { LocalClashDiscovery.mihomoBinaryPath }
    var configPath: String? { workDir?.appendingPathComponent("config.yaml").path }

    func stop() {
        if let p = process {
            process = nil
            p.terminate()
            // Reap promptly but never block the main actor indefinitely.
            DispatchQueue.global(qos: .background).async {
                p.waitUntilExit()
            }
        }
        // Always remove the temp work dir (holds node credentials), even if
        // start() failed after prepareConfig() wrote it.
        if let dir = workDir {
            try? FileManager.default.removeItem(at: dir)
            workDir = nil
        }
    }

    /// Keeps proxy definitions and latency-relevant DNS/sniffer settings while
    /// replacing local listeners, credentials, and routing rules.
    func prepareConfig(fromSourceYAML yaml: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClashMatrix-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        workDir = dir

        var proxiesBlock = ""
        var groupsBlock = ""
        var settingsBlock = ""
        var hasUnifiedDelay = false
        var hasTCPConcurrent = false
        var mode = "Rule"

        var section: String? = nil
        for rawLine in yaml.components(separatedBy: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            let isTopLevel = !rawLine.hasPrefix(" ") && !rawLine.hasPrefix("\t") && !trimmed.isEmpty && !trimmed.hasPrefix("#")
            if isTopLevel, let colon = trimmed.firstIndex(of: ":") {
                let key = String(trimmed[..<colon]).trimmingCharacters(in: .whitespaces)
                section = key
                if key == "mode" {
                    let v = MiniYAML.topLevelValue(yaml, key: "mode") ?? ""
                    if !v.isEmpty { mode = v }
                } else if ["unified-delay", "tcp-concurrent", "ipv6", "dns", "sniffer"].contains(key) {
                    settingsBlock += rawLine + "\n"
                    if key == "unified-delay" { hasUnifiedDelay = true }
                    if key == "tcp-concurrent" { hasTCPConcurrent = true }
                }
                continue
            }
            switch section {
            case "proxies": proxiesBlock += rawLine + "\n"
            case "proxy-groups": groupsBlock += rawLine + "\n"
            case "dns", "sniffer": settingsBlock += rawLine + "\n"
            default: break
            }
        }

        if proxiesBlock.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw ControllerError.unreachable("订阅中未找到 proxies 节点")
        }
        let port = nextFreePort(startingAt: 19090)
        self.port = port

        var out = ""
        out += "mixed-port: \(LocalClashDiscovery.mixedPort() + 1000)\n"
        out += "allow-lan: false\n"
        out += "bind-address: 127.0.0.1\n"
        out += "mode: \(mode)\n"
        out += "log-level: warning\n"
        out += "external-controller: 127.0.0.1:\(port)\n"
        out += "secret: clashmatrix-local\n"
        out += settingsBlock
        if !hasUnifiedDelay { out += "unified-delay: true\n" }
        if !hasTCPConcurrent { out += "tcp-concurrent: true\n" }
        out += "proxies:\n" + proxiesBlock
        if !groupsBlock.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            out += "proxy-groups:\n" + groupsBlock
        }
        out += "rules:\n  - MATCH,DIRECT\n"

        let cfg = dir.appendingPathComponent("config.yaml")
        try out.write(to: cfg, atomically: true, encoding: .utf8)
        return cfg
    }

    func start(withConfigAt configURL: URL) throws {
        guard let bin = binaryPath else {
            throw ControllerError.unreachable("未找到 verge-mihomo 二进制")
        }
        // Replace any previous instance before starting a new one.
        if let old = process {
            process = nil
            old.terminate()
            DispatchQueue.global(qos: .background).async { old.waitUntilExit() }
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin)
        p.arguments = ["-d", workDir?.path ?? configURL.deletingLastPathComponent().path,
                       "-f", configURL.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        process = p
    }

    private func nextFreePort(startingAt start: Int) -> Int {
        var port = start
        while port < start + 100 {
            var addr = sockaddr_in()
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = in_port_t(UInt16(port)).bigEndian
            addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            if fd < 0 { port += 1; continue }
            let res = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            close(fd)
            if res == 0 { return port }
            port += 1
        }
        return start
    }
}
