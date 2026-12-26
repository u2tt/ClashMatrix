import Foundation

@main
struct EmbeddedConfigSelfCheck {
    @MainActor
    static func main() throws {
        let source = """
        unified-delay: true
        tcp-concurrent: true
        ipv6: false
        dns:
          enable: true
          enhanced-mode: fake-ip
          nameserver:
            - 223.5.5.5
        sniffer:
          enable: true
          sniff:
            TLS:
              ports: [443]
        external-controller: 0.0.0.0:9090
        secret: source-secret
        proxies:
          - name: test-node
            type: socks5
            server: 127.0.0.1
            port: 1080
        rules:
          - DOMAIN,example.com,DIRECT
        """
        try check(source, contains: [
            "unified-delay: true", "tcp-concurrent: true", "ipv6: false",
            "dns:\n  enable: true", "sniffer:\n  enable: true",
            "external-controller: 127.0.0.1:", "secret: clashmatrix-local",
            "rules:\n  - MATCH,DIRECT"
        ], excludes: ["0.0.0.0:9090", "source-secret", "DOMAIN,example.com"])

        let minimal = """
        proxies:
          - name: test-node
            type: socks5
            server: 127.0.0.1
            port: 1080
        """
        try check(minimal, contains: ["unified-delay: true", "tcp-concurrent: true"])
        try checkImportStopsEmbeddedCore()
        checkReconnectStopsEmbeddedCore()
        let client = MihomoClient(kind: .tcp("127.0.0.1:1"), secret: "")
        let maxConnections = (Mirror(reflecting: client).children.first { $0.label == "session" }?.value as? URLSession)?
            .configuration.httpMaximumConnectionsPerHost ?? 0
        guard maxConnections >= 64 else {
            fatalError("MihomoClient allows only \(maxConnections) connections per host")
        }
        print("Embedded config self-check passed")
    }

    @MainActor
    private static func checkImportStopsEmbeddedCore() throws {
        let model = AppModel()
        model.usingEmbedded = true
        model.connected = true
        model.controllerPath = .embedded
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ClashMatrixTest-\(UUID().uuidString).yaml")
        defer { try? FileManager.default.removeItem(at: url) }
        try "proxies:\n  - name: fixture\n    type: socks5\n    server: 127.0.0.1\n    port: 1080\n".write(to: url, atomically: true, encoding: .utf8)
        model.importSubscriptionFile(at: url)
        guard !model.usingEmbedded && model.controllerPath == .none else {
            fatalError("Importing a subscription leaves the old embedded core selected")
        }
    }

    @MainActor
    private static func checkReconnectStopsEmbeddedCore() {
        let model = AppModel()
        model.usingEmbedded = true
        model.connected = true
        model.controllerPath = .embedded
        model.connect()
        guard !model.usingEmbedded && model.controllerPath == .none else {
            fatalError("Reconnect leaves the embedded core selected")
        }
    }

    private static func check(_ source: String, contains fragments: [String], excludes: [String] = []) throws {
        let manager = EmbeddedMihomoManager()
        defer { manager.stop() }
        let configURL = try manager.prepareConfig(fromSourceYAML: source)
        let output = try String(contentsOf: configURL, encoding: .utf8)
        for fragment in fragments where !output.contains(fragment) {
            fatalError("Missing config fragment: \(fragment)")
        }
        for fragment in excludes where output.contains(fragment) {
            fatalError("Unexpected config fragment: \(fragment)")
        }
    }
}
