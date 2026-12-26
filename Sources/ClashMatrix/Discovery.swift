import Foundation

/// Minimal YAML reader for the subset used by Clash Verge profiles.yaml and
/// subscription files: top-level keys, two-space `items:` list with scalar
/// fields, and `proxies:` `- name:` / `type:` pairs. Not a general YAML parser.
enum MiniYAML {
    private static func scalar(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("'") && s.hasSuffix("'") && s.count >= 2 {
            s = String(s.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
        } else if s.hasPrefix("\"") && s.hasSuffix("\"") && s.count >= 2 {
            s = String(s.dropFirst().dropLast())
        }
        return s
    }

    private static func value(afterKey line: String, key: String) -> String? {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.hasPrefix(key + ":") else { return nil }
        return scalar(String(t.dropFirst(key.count + 1)))
    }

    /// Parses profiles.yaml items (remote subscriptions).
    static func parseProfiles(_ text: String) -> [(uid: String, name: String, file: String, url: String, type: String)] {
        var out: [(uid: String, name: String, file: String, url: String, type: String)] = []
        var cur: [String: String] = [:]
        var inItems = false
        func flush() {
            guard let uid = cur["uid"], !uid.isEmpty else { return }
            out.append((uid: uid,
                        name: cur["name"] ?? uid,
                        file: cur["file"] ?? "",
                        url: cur["url"] ?? "",
                        type: cur["type"] ?? ""))
            cur = [:]
        }
        for rawLine in text.components(separatedBy: "\n") {
            let line = rawLine
            if line.hasPrefix("items:") { inItems = true; continue }
            guard inItems else { continue }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("- ") || trimmed == "-" {
                flush()
                let rest = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if let v = value(afterKey: rest, key: "uid") { cur["uid"] = v }
                continue
            }
            for key in ["uid", "name", "file", "url", "type"] {
                if let v = value(afterKey: trimmed, key: key) {
                    cur[key] = v
                }
            }
            // A new top-level key ends the items block.
            if !line.hasPrefix(" ") && !line.hasPrefix("\t") && !trimmed.isEmpty && !line.hasPrefix("items:") {
                flush()
                inItems = false
            }
        }
        flush()
        return out
    }

    /// Extracts a `key: value` pair from a YAML flow mapping body such as
    /// `{ name: 'X, Y', type: vmess, server: a }`. Splits on top-level commas
    /// (outside quotes/braces), then matches `key:`. Returns the unquoted value.
    private static func flowValue(in body: String, key: String) -> String? {
        // Strip the outer braces first: splitting with depth starting at 0
        // would treat `{` as nesting level 1 and never split top-level commas.
        var inner = body.trimmingCharacters(in: .whitespaces)
        if inner.hasPrefix("{") { inner = String(inner.dropFirst()) }
        if inner.hasSuffix("}") { inner = String(inner.dropLast()) }
        var parts: [String] = []
        var depth = 0
        var inSingle = false
        var inDouble = false
        var cur = ""
        for ch in inner {
            if inSingle {
                cur.append(ch)
                if ch == "'" { inSingle = false }
                continue
            }
            if inDouble {
                cur.append(ch)
                if ch == "\"" { inDouble = false }
                continue
            }
            switch ch {
            case "'": inSingle = true; cur.append(ch)
            case "\"": inDouble = true; cur.append(ch)
            case "{", "[": depth += 1; cur.append(ch)
            case "}", "]": depth -= 1; cur.append(ch)
            case "," where depth == 0:
                parts.append(cur); cur = ""
            default: cur.append(ch)
            }
        }
        if !cur.trimmingCharacters(in: .whitespaces).isEmpty { parts.append(cur) }
        for part in parts {
            let t = part.trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix(key + ":") else { continue }
            return scalar(String(t.dropFirst(key.count + 1)))
        }
        return nil
    }

    /// Parses `proxies:` entries from a subscription / runtime config.
    /// Supported item forms:
    ///   proxies:
    ///     -
    ///       name: X
    ///       type: Y
    ///   proxies:
    ///   - name: X
    ///   proxies:
    ///     - { name: X, type: Y, server: ... }   (flow mapping, one line)
    static func parseProxyNames(_ text: String) -> [(name: String, type: String)] {
        var out: [(name: String, type: String)] = []
        var inProxies = false
        var curName: String? = nil
        var curType = ""

        func flush() {
            if let n = curName, !n.isEmpty {
                out.append((name: n, type: curType.isEmpty ? "Unknown" : curType))
            }
            curName = nil
            curType = ""
        }

        for rawLine in text.components(separatedBy: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed == "proxies:" || trimmed.hasPrefix("proxies: ") {
                inProxies = true
                continue
            }
            guard inProxies else { continue }
            // End of block: top-level key with no indent.
            if !rawLine.hasPrefix(" ") && !rawLine.hasPrefix("\t") && !trimmed.isEmpty && !trimmed.hasPrefix("-") {
                flush()
                inProxies = false
                continue
            }
            if trimmed == "-" {
                flush()
                continue
            }
            if trimmed.hasPrefix("- ") {
                flush()
                let rest = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if rest.hasPrefix("{") {
                    // Flow mapping on one line: - { name: X, type: Y, ... }
                    if let v = flowValue(in: rest, key: "name") { curName = v }
                    if let v = flowValue(in: rest, key: "type") { curType = v }
                } else if let v = value(afterKey: rest, key: "name") { curName = v }
                else if let v = value(afterKey: rest, key: "type") { curType = v }
                continue
            }
            if let v = value(afterKey: trimmed, key: "name") {
                // A fresh `name:` at proxy-item indent starts a new entry.
                // Items are indented deeper than the `-` marker; nested keys
                // like `ws-opts:` fields never use bare `name:` except the item itself
                // (exception: nested maps such as `reality-opts` don't have name).
                if curName != nil && curType != "" {
                    flush()
                }
                curName = v
            } else if let v = value(afterKey: trimmed, key: "type") {
                curType = v
            }
        }
        flush()
        return out
    }

    /// Reads a single top-level scalar such as `secret:` or `external-controller:`.
    static func topLevelValue(_ text: String, key: String) -> String? {
        for rawLine in text.components(separatedBy: "\n") {
            if rawLine.hasPrefix(key + ":") {
                return value(afterKey: rawLine, key: key)
            }
        }
        return nil
    }
}

enum LocalClashDiscovery {
    static let appSupportDir: URL = {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/io.github.clash-verge-rev.clash-verge-rev")
    }()

    static func fileText(_ name: String) -> String? {
        let url = appSupportDir.appendingPathComponent(name)
        return try? String(contentsOf: url, encoding: .utf8)
    }

    static func currentProfileID() -> String? {
        fileText("profiles.yaml").flatMap { MiniYAML.topLevelValue($0, key: "current") }
    }

    static func vergeConfigValue(_ key: String) -> String? {
        guard let text = fileText("clash-verge.yaml") else { return nil }
        return MiniYAML.topLevelValue(text, key: key)
    }

    static func baseConfigValue(_ key: String) -> String? {
        guard let text = fileText("config.yaml") else { return nil }
        return MiniYAML.topLevelValue(text, key: key)
    }

    static func secret() -> String {
        let s = vergeConfigValue("secret") ?? baseConfigValue("secret") ?? ""
        return s.isEmpty ? "set-your-secret" : s
    }

    static func controllerAddress() -> String {
        let addr = vergeConfigValue("external-controller") ?? ""
        if !addr.isEmpty { return addr }
        let base = baseConfigValue("external-controller") ?? ""
        if !base.isEmpty { return base }
        return "127.0.0.1:9097"
    }

    static func unixSocketPath() -> String? {
        // Newer Verge runs mihomo via a privileged service: its socket lives
        // under /var/run/clash-verge-service/users/<uid>/ and is not recorded
        // in the yaml configs (the recorded TMPDIR path belongs to sidecar mode).
        let uid = getuid()
        let serviceSock = "/var/run/clash-verge-service/users/\(uid)/verge-mihomo.sock"
        if FileManager.default.fileExists(atPath: serviceSock) {
            return serviceSock
        }
        let p = vergeConfigValue("external-controller-unix") ?? baseConfigValue("external-controller-unix") ?? ""
        if !p.isEmpty && FileManager.default.fileExists(atPath: p) {
            return p
        }
        return nil
    }

    static func mixedPort() -> Int {
        let v = vergeConfigValue("mixed-port") ?? baseConfigValue("mixed-port") ?? "7897"
        return Int(v) ?? 7897
    }

    /// All profiles recorded by Clash Verge Rev, plus node names from each local file.
    static func discoverSubscriptions() -> [SubscriptionSource] {
        guard let profilesText = fileText("profiles.yaml") else { return [] }
        let profilesDir = appSupportDir.appendingPathComponent("profiles")
        var out: [SubscriptionSource] = []
        for item in MiniYAML.parseProfiles(profilesText) where item.type == "remote" || item.type == "local" {
            guard !item.file.isEmpty else { continue }
            let fileURL = profilesDir.appendingPathComponent(item.file)
            guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { continue }
            let nodes = realNodes(from: MiniYAML.parseProxyNames(text))
            if nodes.isEmpty { continue }
            out.append(SubscriptionSource(
                id: item.uid,
                name: item.name,
                file: item.file,
                detail: "\(item.file) · \(nodes.count) 节点",
                nodes: nodes))
        }
        return out
    }

    static func runtimeConfigNodes() -> [ProxyNode] {
        guard let text = fileText("clash-verge.yaml") else { return [] }
        return realNodes(from: MiniYAML.parseProxyNames(text))
    }

    static func realNodes(from pairs: [(name: String, type: String)]) -> [ProxyNode] {
        let groupTypes: Set<String> = ["Selector", "URLTest", "Fallback", "LoadBalance", "Relay",
                                        "Compatible", "Direct", "Reject", "Pass", "PassRule", "RejectDrop", "select", "url-test", "fallback", "load-balance"]
        var seen = Set<String>()
        var out: [ProxyNode] = []
        for p in pairs {
            if groupTypes.contains(p.type) { continue }
            if p.name == "DIRECT" || p.name == "REJECT" || p.name == "COMPATIBLE"
                || p.name == "PASS" || p.name == "PASS-RULE" || p.name == "REJECT-DROP" { continue }
            if isInfoName(p.name) { continue }
            if seen.contains(p.name) { continue }
            seen.insert(p.name)
            out.append(ProxyNode(name: p.name, type: p.type))
        }
        return out
    }

    static func isInfoName(_ name: String) -> Bool {
        let markers = ["剩余流量", "流量剩余", "距离下次", "套餐到期", "到期时间", "重置剩余", "官网", "续费", "过期"]
        return markers.contains { name.contains($0) }
    }

    static var mihomoBinaryPath: String? {
        let candidates = [
            "/Applications/Clash Verge.app/Contents/MacOS/verge-mihomo",
            "/Applications/Clash Verge.app/Contents/MacOS/verge-mihomo-alpha",
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}
