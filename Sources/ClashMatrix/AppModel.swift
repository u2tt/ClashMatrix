import Foundation
import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Per-cell / per-row invalidation token. This is the ONLY subscription
/// channel for matrix results: each CellView observes its own token, so a
/// result landing in one cell re-renders exactly that cell — parent-driven
/// rebuilds can't be relied on (LazyVStack caches realized rows).
final class CellToken: ObservableObject {
    @Published var revision = 0
}

@MainActor
final class AppModel: ObservableObject {
    // Subscriptions
    @Published var subscriptions: [SubscriptionSource] = []
    @Published var selectedSubID: String?
    @Published var manualNodes: [ProxyNode] = []
    @Published var usingEmbedded = false

    // Targets
    @Published var targets: [TargetSite] = []

    // Matrix results: key = CellKey(node, target). Deliberately NOT
    // @Published: SwiftUI's ObservableObject has no per-key granularity —
    // publishing here invalidates EVERY view holding @EnvironmentObject
    // (all rows import the whole model), so each cell result rebuilt the
    // entire matrix. Cells subscribe via per-cell revision counters below.
    var cells: [CellKey: CellState] = [:]

    /// Row averages computed alongside `cells` so the matrix doesn't rescan
    /// state for every row on every render — plain storage too, read through
    /// the per-row revision token.
    var rowAvg: [String: Double] = [:]

    /// Per-cell revision counters: incremented only when that cell changes,
    /// so only that cell's wrapper re-renders.
    var cellRevisions: [CellKey: Int] = [:]
    /// Stable per-cell / per-row tokens observed by CellView / RowAvgLabel.
    var cellTokens: [CellKey: CellToken] = [:]
    var rowTokens: [String: CellToken] = [:]

    func cellToken(_ key: CellKey) -> CellToken {
        if let t = cellTokens[key] { return t }
        let t = CellToken()
        cellTokens[key] = t
        return t
    }

    func rowToken(_ node: String) -> CellToken {
        if let t = rowTokens[node] { return t }
        let t = CellToken()
        rowTokens[node] = t
        return t
    }
    /// Per-row revision counters for the average label.
    var rowRevisions: [String: Int] = [:]
    /// Bumped when the whole grid is cleared/reset (headers, empty state);
    /// ContentView's matrix observes this to re-read cell state.
    @Published var gridRevision = 0

    // Controller
    @Published var controllerAddress: String = LocalClashDiscovery.controllerAddress()
    @Published var controllerSecret: String = LocalClashDiscovery.secret()
    @Published var statusText: String = "未连接"
    @Published var connected = false
    @Published var isTesting = false

    @Published var concurrency: Int = 8 {
        didSet { UserDefaults.standard.set(concurrency, forKey: "concurrency") }
    }
    @Published var timeoutMs: Int = 5000 {
        didSet { UserDefaults.standard.set(timeoutMs, forKey: "timeoutMs") }
    }
    @Published var sortByAverage = false {
        didSet { UserDefaults.standard.set(sortByAverage, forKey: "sortByAverage") }
    }
    @Published var searchText = ""

    enum SortColumn: Equatable {
        case none
        case average
        case target(UUID)
    }
    enum SortDirection: Equatable { case ascending, descending }
    @Published var sortColumn: SortColumn = .none
    @Published var sortDirection: SortDirection = .ascending

    enum ControllerPath: Equatable {
        case none
        case tcp
        case unix
        case embedded
    }
    @Published var controllerPath: ControllerPath = .none

    // Embedded core
    private let embedded = EmbeddedMihomoManager()
    private var socketClient: MihomoSocketClient?
    private var tcpClient: MihomoClient?
    private var testTask: Task<Void, Never>?

    /// Removes embedded-core work dirs left by a crash / forced kill.
    /// Anything younger than an hour may belong to a running instance.
    private static func cleanupStaleTempDirs() {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: fm.temporaryDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey]
        ) else { return }
        let cutoff = Date().addingTimeInterval(-3600)
        for url in items where url.lastPathComponent.hasPrefix("ClashMatrix-") {
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            if modified < cutoff { try? fm.removeItem(at: url) }
        }
    }

    var selectedSubscription: SubscriptionSource? {
        subscriptions.first { $0.id == selectedSubID }
    }

    var sourceNodes: [ProxyNode] {
        selectedSubscription?.nodes ?? manualNodes
    }

    var nodes: [ProxyNode] {
        if usingEmbedded { return sourceNodes }
        if controllerPath != .none, let live = liveNodes, !live.isEmpty {
            return live
        }
        return sourceNodes
    }

    @Published var liveNodes: [ProxyNode]?

    func delayValue(node: ProxyNode, target: TargetSite) -> Double {
        if case .done(let ms) = state(node: node, target: target) {
            return Double(ms)
        }
        return .infinity
    }

    /// Tap a column header: asc → desc → off. The “平均” header sorts by the
    /// row average; a site header sorts by that column's latency. Nodes with
    /// no measurement always sink to the bottom in ascending order.
    func toggleSort(column: SortColumn) {
        if sortColumn == column {
            switch sortDirection {
            case .ascending: sortDirection = .descending
            case .descending:
                sortColumn = .none
                sortDirection = .ascending
            }
        } else {
            sortColumn = column
            sortDirection = .ascending
        }
        // Keep the legacy toggle in sync for the persisted preference.
        sortByAverage = (sortColumn == .average)
    }

    var filteredNodes: [ProxyNode] {
        var list = nodes
        if !searchText.trimmingCharacters(in: .whitespaces).isEmpty {
            list = list.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
        }
        switch sortColumn {
        case .average:
            list = sorted(list, by: { avg($0) })
        case .target(let id):
            if let t = targets.first(where: { $0.id == id }) {
                list = sorted(list, by: { delayValue(node: $0, target: t) })
            }
        case .none:
            if sortByAverage {
                list = sorted(list, by: { avg($0) })
            }
        }
        return list
    }

    private func sorted(_ list: [ProxyNode], by value: (ProxyNode) -> Double) -> [ProxyNode] {
        switch sortDirection {
        case .ascending:
            return list.sorted { value($0) < value($1) }
        case .descending:
            // Keep unmeasured (.infinity) last in both directions.
            return list.sorted {
                let a = value($0), b = value($1)
                if a.isInfinite && b.isInfinite { return $0.name < $1.name }
                if a.isInfinite { return false }
                if b.isInfinite { return true }
                return a > b
            }
        }
    }

    func avg(_ node: ProxyNode) -> Double {
        rowAvg[node.name] ?? .infinity
    }

    func rowText(_ node: ProxyNode) -> String {
        let a = rowAvg[node.name] ?? .infinity
        return a.isFinite ? "\(Int(a.rounded())) ms 平均" : "—"
    }

    /// Recomputes one row's average from `cells`. Called when that row's
    /// cells change, never during view body evaluation.
    private func recomputeRowAvg(_ nodeName: String) {
        var sum = 0
        var count = 0
        for t in targets {
            if case .done(let ms) = cells[CellKey(node: nodeName, targetID: t.id)] ?? .idle {
                sum += ms
                count += 1
            }
        }
        rowAvg[nodeName] = count > 0 ? Double(sum) / Double(count) : .infinity
    }

    private func setCell(_ key: CellKey, _ state: CellState) {
        let old = cells[key]
        cells[key] = state
        guard old != state else { return }
        cellRevisions[key, default: 0] &+= 1
        let before = rowAvg[key.node]
        recomputeRowAvg(key.node)
        if rowAvg[key.node] != before {
            rowRevisions[key.node, default: 0] &+= 1
        }
        // Notify ONLY the views observing this cell's / row's token.
        cellToken(key).revision &+= 1
        if rowAvg[key.node] != before {
            rowToken(key.node).revision &+= 1
        }
    }

    func state(node: ProxyNode, target: TargetSite) -> CellState {
        cells[CellKey(node: node.name, targetID: target.id)] ?? .idle
    }

    init() {
        Self.cleanupStaleTempDirs()
        // Quitting the app must not leave the embedded mihomo running or its
        // temp config (with node credentials) behind. onDisappear doesn't
        // fire on Cmd+Q, so hook termination directly.
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.stopTest()
                self?.embedded.stop()
            }
        }
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "concurrency") != nil {
            concurrency = defaults.integer(forKey: "concurrency")
        }
        if defaults.object(forKey: "timeoutMs") != nil {
            timeoutMs = defaults.integer(forKey: "timeoutMs")
        }
        sortByAverage = defaults.bool(forKey: "sortByAverage")
        if sortByAverage {
            sortColumn = .average
            sortDirection = .ascending
        }
        loadTargets()
        refreshDiscovery()
    }

    // MARK: - Persistence (UserDefaults)

    private func loadTargets() {
        if let data = UserDefaults.standard.data(forKey: "targets"),
           let decoded = try? JSONDecoder().decode([TargetSite].self, from: data),
           !decoded.isEmpty {
            targets = decoded
        } else {
            targets = TargetSite.defaults
        }
    }

    func saveTargets() {
        if let data = try? JSONEncoder().encode(targets) {
            UserDefaults.standard.set(data, forKey: "targets")
        }
    }

    // MARK: - Discovery

    func refreshDiscovery() {
        let subs = LocalClashDiscovery.discoverSubscriptions()
        // Keep imported (file/URL) entries the user added this session; a
        // refresh only re-reads Verge's own list. Live-synced nodes now live
        // in `liveNodes`, so subscription node lists stay pure file data.
        let imported = subscriptions.filter { $0.id.hasPrefix("file-") || $0.id.hasPrefix("url-") }
        subscriptions = subs + imported
        if selectedSubID == nil || !subscriptions.contains(where: { $0.id == selectedSubID }) {
            // Prefer the subscription matching Verge's current profile.
            let chosen = LocalClashDiscovery.currentProfileID()
                .flatMap { current in subscriptions.first { $0.id == current } } ?? subscriptions.first
            selectedSubID = chosen?.id
        }
    }

    func importSubscriptionFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.yaml, .plainText]
        panel.prompt = "导入"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importSubscriptionFile(at: url)
    }

    func importSubscriptionFile(at url: URL) {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            statusText = "读取文件失败"
            return
        }
        let nodes = LocalClashDiscovery.realNodes(from: MiniYAML.parseProxyNames(text))
        if nodes.isEmpty {
            statusText = "未在文件中找到 proxies 节点"
            return
        }
        let sub = SubscriptionSource(id: "file-\(url.lastPathComponent)",
                                     name: url.lastPathComponent,
                                     file: url.lastPathComponent,
                                     detail: "\(nodes.count) 节点",
                                     nodes: nodes)
        subscriptions.removeAll { $0.id == sub.id }
        subscriptions.append(sub)
        selectedSubID = sub.id
        manualNodes = nodes
        importedYAMLs[sub.id] = text
        onSubscriptionSelectionChange()
        statusText = "已导入 \(sub.name)，点「开始测试」进行测试"
    }

    func importSubscriptionURL(_ urlString: String) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.scheme == "http" || url.scheme == "https" else {
            statusText = "订阅链接格式不正确"
            return
        }
        classifyImport(url: url)
    }

    private func classifyImport(url: URL) {
        statusText = "正在拉取订阅…"
        Task { @MainActor in
            do {
                var req = URLRequest(url: url)
                req.setValue("clash-verge/v2.4.0", forHTTPHeaderField: "User-Agent")
                let (data, _) = try await URLSession.shared.data(for: req)
                let text = String(decoding: data, as: UTF8.self)
                let nodes = LocalClashDiscovery.realNodes(from: MiniYAML.parseProxyNames(text))
                if nodes.isEmpty {
                    statusText = "订阅内容中未找到节点（可能不是 Clash YAML）"
                    return
                }
                let name = url.host ?? "订阅"
                let sub = SubscriptionSource(id: "url-\(abs(hashValue(of: url)))",
                                             name: name,
                                             file: "",
                                             detail: "\(nodes.count) 节点（链接导入）",
                                             nodes: nodes)
                subscriptions.removeAll { $0.id == sub.id }
                subscriptions.append(sub)
                selectedSubID = sub.id
                manualNodes = nodes
                importedYAMLs[sub.id] = text
                onSubscriptionSelectionChange()
                statusText = "已导入 \(nodes.count) 个节点，点「开始测试」进行测试"
            } catch {
                statusText = "拉取订阅失败：\(error.localizedDescription)"
            }
        }
    }

    private func hashValue(of url: URL) -> Int { url.absoluteString.hashValue }
    private var importedYAMLs: [String: String] = [:]

    // MARK: - Controller connection

    private func makeClients() {
        tcpClient = MihomoClient(kind: .tcp(controllerAddress), secret: controllerSecret)
        if let sock = LocalClashDiscovery.unixSocketPath() {
            socketClient = MihomoSocketClient(socketPath: sock, secret: controllerSecret)
        } else {
            socketClient = nil
        }
    }

    func connect() {
        if usingEmbedded { stopEmbeddedCore() }
        makeClients()
        Task { @MainActor in
            statusText = "连接中…"
            // Try TCP first (only meaningful when Verge's External Controller is on).
            if let tcp = tcpClient {
                do {
                    let v = try await tcp.version()
                    connected = true
                    usingEmbedded = false
                    controllerPath = .tcp
                    statusText = "已连接 mihomo \(v)（TCP）"
                    await refreshNodesFromController()
                    return
                } catch {
                    // fall through to unix socket
                }
            }
            if let sock = socketClient {
                do {
                    let v = try await sock.version()
                    connected = true
                    usingEmbedded = false
                    controllerPath = .unix
                    statusText = "已连接 mihomo \(v)（Unix Socket）"
                    await refreshNodesFromController()
                    return
                } catch {
                    statusText = "Verge 核心未开放控制接口。"
                    connected = false
                    controllerPath = .none
                }
            } else {
                statusText = "Verge 核心未开放控制接口。"
                connected = false
                controllerPath = .none
            }
        }
    }

    private func refreshNodesFromController() async {
        // Prefer live nodes from the controller (handles providers & groups);
        // fall back to subscription-file nodes by filtering to those present.
        // When connected via the Verge live core, the live list is authoritative:
        // subscription files on disk may lag behind (enhancements/providers),
        // so filtering local nodes down to live would wrongly drop nodes.
        // Embedded core runs exactly the selected subscription file; the live
        // Verge core already reflects the current profile + enhancements, and
        // whichever transport succeeded is authoritative for node sync.
        let live: [String: MihomoProxy]?
        if usingEmbedded, let tcp = tcpClient {
            live = try? await tcp.proxies()
        } else if controllerPath == .tcp, let tcp = tcpClient {
            live = try? await tcp.proxies()
        } else if let sock = socketClient {
            live = try? await sock.proxies()
        } else if let tcp = tcpClient {
            live = try? await tcp.proxies()
        } else {
            live = nil
        }
        guard let live else { return }
        let groupTypes: Set<String> = ["Selector", "URLTest", "Fallback", "LoadBalance", "Relay",
                                        "Compatible", "Direct", "Reject", "Pass", "PassRule", "RejectDrop"]
        let builtins: Set<String> = ["DIRECT", "REJECT", "COMPATIBLE", "PASS", "PASS-RULE", "REJECT-DROP"]
        let liveNames = live.keys.filter { name in
            let t = live[name]?.type ?? ""
            return !groupTypes.contains(t) && !builtins.contains(name) && !LocalClashDiscovery.isInfoName(name)
        }
        if !liveNames.isEmpty {
            if usingEmbedded {
                // Embedded core runs exactly the selected subscription file:
                // keep the file's node order, intersected with live.
                let merged = nodes.filter { liveNames.contains($0.name) }
                if !merged.isEmpty, merged.count != nodes.count {
                    if let idx = subscriptions.firstIndex(where: { $0.id == selectedSubID }) {
                        subscriptions[idx].nodes = merged
                    } else {
                        manualNodes = merged
                    }
                }
            } else {
                // The live core is authoritative for the matrix (it already
                // reflects the current profile + enhancements), but it is
                // stored separately so switching subscriptions — or stopping
                // the embedded core — never corrupts the file node lists.
                let fresh = liveNames
                    .map { ProxyNode(name: $0, type: live[$0]?.type ?? "") }
                    .sorted { $0.name < $1.name }
                let before = self.liveNodes?.map(\.name) ?? []
                self.liveNodes = fresh
                if Set(before) != Set(fresh.map(\.name)) {
                    statusText += "（已同步核心节点 \(fresh.count) 个）"
                }
            }
        }
    }

    // MARK: - Embedded core

    func startEmbeddedCore(andStartTest: Bool = false) {
        Task { @MainActor in
            statusText = "正在准备内置核心…"
            do {
                let yaml: String
                if let sub = selectedSubscription {
                    yaml = try loadYAML(for: sub)
                } else {
                    statusText = "请先选择一个订阅"
                    return
                }
                let cfg = try embedded.prepareConfig(fromSourceYAML: yaml)
                try embedded.start(withConfigAt: cfg)
                tcpClient = MihomoClient(kind: .tcp("127.0.0.1:\(embedded.port)"), secret: "clashmatrix-local")
                socketClient = nil
                // Wait until controller responds.
                var ok = false
                for _ in 0..<20 {
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    do {
                        _ = try await tcpClient!.version()
                        ok = true
                        break
                    } catch { continue }
                }
                if ok {
                    connected = true
                    usingEmbedded = true
                    controllerPath = .embedded
                    statusText = "内置 mihomo 已启动（端口 \(embedded.port)）"
                    await refreshNodesFromController()
                    if andStartTest { startTest() }
                } else {
                    embedded.stop()
                    makeClients()
                    statusText = "内置核心启动失败，请查看错误或改用 Verge 控制接口"
                }
            } catch {
                embedded.stop()
                makeClients()
                statusText = "启动内置核心失败：\(error.localizedDescription)"
            }
        }
    }

    func stopEmbeddedCore() {
        stopTest()
        embedded.stop()
        connected = false
        usingEmbedded = false
        controllerPath = .none
        liveNodes = nil
        statusText = "内置核心已停止"
    }

    private func loadYAML(for sub: SubscriptionSource) throws -> String {
        let dir = LocalClashDiscovery.appSupportDir.appendingPathComponent("profiles")
        // SubscriptionSource from discovery stores file name in detail prefix "file · N 节点" — instead re-read by matching id via profiles.yaml.
        if let text = LocalClashDiscovery.fileText("profiles.yaml") {
            for item in MiniYAML.parseProfiles(text) where item.uid == sub.id && !item.file.isEmpty {
                let url = dir.appendingPathComponent(item.file)
                return try String(contentsOf: url, encoding: .utf8)
            }
        }
        if let yaml = importedYAMLs[sub.id] { return yaml }
        throw ControllerError.unreachable("找不到订阅源文件")
    }

    // MARK: - Testing

    func onSubscriptionSelectionChange() {
        // Switching sources invalidates the matrix (results belong to the
        // previous node set) and, for the embedded core, changes the config
        // it should be running — stop it rather than testing the wrong file.
        stopTest()
        clearResults()
        if usingEmbedded {
            stopEmbeddedCore()
            if selectedSubID == LocalClashDiscovery.currentProfileID() {
                connect()
            }
        } else {
            // Live Verge core: keep showing the SELECTED subscription's own
            // node list. Re-syncing the core-wide list here asynchronously
            // made the matrix flash to the new source and then snap back to
            // the same 41-node core list. Only fall back to the live sync
            // when the selected file yielded no nodes at all.
            liveNodes = nil
            if connected, sourceNodes.isEmpty {
                Task { @MainActor in await refreshNodesFromController() }
            }
        }
    }

    func startTest() {
        if !usingEmbedded,
           let selectedSubID,
           selectedSubID != LocalClashDiscovery.currentProfileID() {
            startEmbeddedCore(andStartTest: true)
            return
        }
        guard connected || usingEmbedded else {
            statusText = "尚未连接 mihomo，请先连接或启动内置核心"
            return
        }
        guard !targets.isEmpty, !nodes.isEmpty else { return }
        // Switching away from an embedded test config is handled by
        // onSubscriptionSelectionChange; here just cancel any running test.
        stopTest()
        // Clear stale results from the previous run / node set.
        resetGrid()
        isTesting = true
        statusText = "测试中…"
        let currentNodes = nodes
        let currentTargets = targets
        let conc = max(1, concurrency)
        let timeout = timeoutMs

        testTask = Task { @MainActor in
            let startedAt = Date()
            // Row-major order (node → all targets), same as the original UX:
            // rows fill left-to-right as each node's results arrive. With
            // concurrency actually reaching 32 (see MihomoSocketClient's
            // OperationQueue) completions spread out and trickle in.
            var work: [(ProxyNode, TargetSite)] = []
            for n in currentNodes { for t in currentTargets { work.append((n, t)) } }
            for (n, t) in work { setCell(CellKey(node: n.name, targetID: t.id), .testing) }

            await withTaskGroup(of: (CellKey, CellState).self) { group in
                var idx = 0
                func launch() {
                    guard idx < work.count else { return }
                    let (n, t) = work[idx]
                    idx += 1
                    let k = CellKey(node: n.name, targetID: t.id)
                    let nodeName = n.name
                    let targetURL = t.url
                    group.addTask {
                        let result: CellState
                        do {
                            let ms = try await self.performDelay(node: nodeName, targetURL: targetURL, timeoutMs: timeout)
                            result = .done(ms: ms)
                        } catch {
                            result = .failed("超时/失败")
                        }
                        return (k, result)
                    }
                }
                for _ in 0..<conc { launch() }
                while let (k, state) = await group.next() {
                    if Task.isCancelled { break }
                    setCell(k, state)
                    if !Task.isCancelled { launch() }
                }
                group.cancelAll()
            }
            isTesting = false
            if Task.isCancelled {
                statusText = "测试已停止"
            } else {
                let secs = Date().timeIntervalSince(startedAt)
                statusText = String(format: "测试完成（%.1f 秒）", secs)
            }
        }
    }

    func stopTest() {
        testTask?.cancel()
        testTask = nil
        isTesting = false
    }

    private func performDelay(node: String, targetURL: String, timeoutMs: Int) async throws -> Int {
        // Use only the transport that actually connected — retrying on the
        // other one would double-test failing nodes and blur the result.
        switch controllerPath {
        case .embedded, .tcp:
            if let tcp = tcpClient {
                return try await tcp.delay(proxyName: node, url: targetURL, timeoutMs: timeoutMs)
            }
            throw ControllerError.unreachable("无可用控制器")
        case .unix:
            if let sock = socketClient {
                return try await sock.delay(proxyName: node, url: targetURL, timeoutMs: timeoutMs)
            }
            throw ControllerError.unreachable("无可用控制器")
        case .none:
            if let tcp = tcpClient {
                return try await tcp.delay(proxyName: node, url: targetURL, timeoutMs: timeoutMs)
            }
            if let sock = socketClient {
                return try await sock.delay(proxyName: node, url: targetURL, timeoutMs: timeoutMs)
            }
            throw ControllerError.unreachable("无可用控制器")
        }
    }

    func clearResults() {
        stopTest()
        resetGrid()
    }

    /// Wipes cells/averages and bumps every token so observers re-read.
    private func resetGrid() {
        cells.removeAll()
        rowAvg.removeAll()
        cellRevisions.removeAll(keepingCapacity: true)
        rowRevisions.removeAll(keepingCapacity: true)
        for t in cellTokens.values { t.revision &+= 1 }
        for t in rowTokens.values { t.revision &+= 1 }
        gridRevision &+= 1
    }

    // MARK: - Targets CRUD

    func addTarget(name: String, url: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        let u = url.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, !u.isEmpty else { return }
        targets.append(TargetSite(name: n, url: u.hasPrefix("http") ? u : "https://" + u, group: "自定义"))
        saveTargets()
    }

    /// Adds every ipure.link site not already present (matched by name).
    func addAllIPureLinkSites() {
        let existing = Set(targets.map { $0.name })
        let fresh = TargetSite.ipureLinkSites.filter { !existing.contains($0.name) }
        targets.append(contentsOf: fresh)
        saveTargets()
    }

    /// Region presets from ipure.dev/link: replace columns with that region's sites.
    func applyPreset(group: String) {
        let sites = TargetSite.ipureLinkSites.filter { $0.group == group }
        guard !sites.isEmpty else { return }
        stopTest()
        targets = sites
        saveTargets()
    }

    func applyAllPresets() {
        stopTest()
        targets = TargetSite.ipureLinkSites
        saveTargets()
    }

    func resetTargetsToDefaults() {
        stopTest()
        targets = TargetSite.defaults
        saveTargets()
    }

    func removeTarget(_ t: TargetSite) {
        stopTest()
        targets.removeAll { $0.id == t.id }
        saveTargets()
    }

    // MARK: - Export

    func exportCSV() -> String {
        var lines: [String] = []
        let header = ["节点"] + targets.map(\.name)
        lines.append(header.map(csvEscape).joined(separator: ","))
        for n in nodes {
            var row = [n.name]
            for t in targets {
                switch state(node: n, target: t) {
                case .done(let ms): row.append("\(ms)")
                case .failed: row.append("FAIL")
                case .testing: row.append("...")
                case .idle: row.append("")
                }
            }
            lines.append(row.map(csvEscape).joined(separator: ","))
        }
        return lines.joined(separator: "\n")
    }

    func saveCSVToDownloads() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType.commaSeparatedText]
        panel.nameFieldStringValue = "clashmatrix-latency.csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? exportCSV().write(to: url, atomically: true, encoding: .utf8)
    }

    private func csvEscape(_ s: String) -> String {
        if s.contains(",") || s.contains("\"") || s.contains("\n") {
            return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return s
    }
}
