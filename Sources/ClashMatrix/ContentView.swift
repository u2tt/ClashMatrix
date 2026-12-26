import SwiftUI
import AppKit

/// Live (non-persisted) drag width for the node column. While dragging we
/// mutate ONLY this value — publishing the persisted `@AppStorage` width on
/// every mouse-move rebuilt the whole matrix and the scroll view kept
/// resetting its offset (the visible “shaking”). @AppStorage is written
/// once, on mouse-up.
final class NodeColumnDragState: ObservableObject {
    @Published var liveWidth: Double?
    var onCommit: ((Double) -> Void)?

    func begin(from width: Double) {
        liveWidth = width
    }

    func preview(delta: Double, from width: Double) {
        liveWidth = min(720, max(160, width + delta))
    }

    func end() {
        if let w = liveWidth { onCommit?(w) }
        liveWidth = nil
    }
}

/// AppKit splitter handle: one native tracking/drag loop for the whole
/// matrix height. SwiftUI DragGesture per-row was the jitter source — each
/// row owned its own gesture and the content frame kept resizing under the
/// scroll view. Here mouse events drive the drag directly and the SwiftUI
/// tree only follows the committed/live width, once per move, in one place.
struct ColumnSplitter: NSViewRepresentable {
    var width: Double
    @ObservedObject var dragState: NodeColumnDragState

    func makeNSView(context: Context) -> SplitterView {
        let v = SplitterView()
        v.width = width
        v.dragState = dragState
        v.toolTip = "拖动调整节点列宽度，双击恢复默认"
        return v
    }

    func updateNSView(_ nsView: SplitterView, context: Context) {
        nsView.width = width
        nsView.dragState = dragState
    }

    final class SplitterView: NSView {
        var width: Double = 300
        var dragState: NodeColumnDragState?
        private var startX: CGFloat = 0
        private var startWidth: Double = 0
        private var dragging = false

        override var acceptsFirstResponder: Bool { true }

        // Full bounds are the hot zone: the strip is ~24pt wide, centered on
        // the real column boundary (see ColumnSplitter usage). No custom
        // hitTest — NSView's default accepts the whole frame.

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .resizeLeftRight)
        }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                dragState?.begin(from: 300)
                dragState?.end()
                return
            }
            window?.makeFirstResponder(self)
            startX = event.locationInWindow.x
            startWidth = width
            dragging = true
            dragState?.begin(from: width)
        }

        override func mouseDragged(with event: NSEvent) {
            guard dragging else { return }
            let delta = Double(event.locationInWindow.x - startX)
            dragState?.preview(delta: delta, from: startWidth)
        }

        override func mouseUp(with event: NSEvent) {
            guard dragging else { return }
            dragging = false
            dragState?.end()
        }

        override func draw(_ dirtyRect: NSRect) {
            // Invisible at rest — same as NSTableView's resize handle.
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @State private var showSettings = false
    @State private var showAddTarget = false
    @State private var newTargetName = ""
    @State private var newTargetURL = ""
    @State private var importURLText = ""
    @AppStorage("nodeColumnWidth") private var nodeColumnWidth: Double = 300
    @StateObject private var dragState = NodeColumnDragState()

    var body: some View {
        HSplitView {
            sidebar
                .frame(minWidth: 220, idealWidth: 260, maxWidth: 320)

            VStack(spacing: 0) {
                toolbar
                Divider()
                matrix
            }
            .frame(minWidth: 640)
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    showSettings = true
                } label: {
                    Label("控制器设置", systemImage: "gearshape")
                }
            }
        }
        .sheet(isPresented: $showSettings) {
            SettingsSheet()
                .environmentObject(model)
        }
        .sheet(isPresented: $showAddTarget) {
            addTargetSheet
        }
        .onAppear {
            dragState.onCommit = { nodeColumnWidth = $0 }
            model.connect()
        }
        .onDisappear {
            model.stopTest()
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("订阅来源")
                .font(.headline)
            Text("自动识别 Clash Verge Rev 的订阅")
                .font(.caption)
                .foregroundStyle(.secondary)

            // Hide the sidebar List's own grey backdrop so it matches the
            // window background, then just draw a thin box around it.
            List(model.subscriptions, selection: Binding(
                get: { model.selectedSubID },
                set: { newValue in
                    guard newValue != model.selectedSubID else { return }
                    model.selectedSubID = newValue
                    model.onSubscriptionSelectionChange()
                })) { sub in
                VStack(alignment: .leading, spacing: 2) {
                    Text(sub.name).lineLimit(1)
                    Text(sub.detailText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .tag(sub.id)
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.secondary.opacity(0.3), lineWidth: 1)
            )
            .frame(minHeight: 140)

            if model.subscriptions.isEmpty {
                Text("未发现 Verge 订阅\n可在下方粘贴订阅链接导入")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            Text("导入订阅链接")
                .font(.subheadline.bold())
            TextField("https://…/subscribe?token=…", text: $importURLText)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11))
            HStack {
                Button("拉取并导入") {
                    model.importSubscriptionURL(importURLText)
                }
                .disabled(importURLText.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("选择文件…") {
                    model.importSubscriptionFile()
                }
            }

            Divider()

            HStack(spacing: 6) {
                Circle()
                    .fill(model.connected ? Color.green : Color.red)
                    .frame(width: 9, height: 9)
                Text(model.statusText)
                    .font(.caption)
                    .lineLimit(3)
                    .foregroundStyle(.secondary)
                    .help(model.statusText)
            }

            VStack(alignment: .leading, spacing: 6) {
                if model.usingEmbedded {
                    Button("停止内置核心") { model.stopEmbeddedCore() }
                } else {
                    Button("连接 Verge 核心") { model.connect() }
                    Button("启动内置核心测试") { model.startEmbeddedCore() }
                }
                Button("刷新订阅列表") { model.refreshDiscovery() }
                    .font(.caption)
            }
            .controlSize(.small)

            Spacer()
        }
        .padding(12)
    }

    // MARK: - Toolbar

    private var toolbar: some View {
        HStack(spacing: 10) {
            if model.isTesting {
                Button("停止", role: .destructive) { model.stopTest() }
                ProgressView().controlSize(.small)
            } else {
                Button("开始测试") { model.startTest() }
                    .keyboardShortcut("r", modifiers: [.command])
            }

            Toggle(isOn: $model.sortByAverage) {
                Text("按平均延迟排序").lineLimit(1).fixedSize()
            }
            .toggleStyle(.switch)
            .controlSize(.small)

            Spacer(minLength: 4)

            // Shrinks to 80pt before anything else is squeezed — at the
            // minimum window size the labels used to wrap vertically
            // (按/平/均/…) and 站点预设 truncated.
            TextField("搜索节点", text: $model.searchText)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 80, idealWidth: 150, maxWidth: 150)

            Button("+ 网站") { showAddTarget = true }.fixedSize()
            Menu("站点预设") {
                Button("默认") { model.resetTargetsToDefaults() }
                Menu("国家") {
                    ForEach(["中国", "日本", "美国", "全球"], id: \.self) { region in
                        Button(region) { model.applyPreset(group: region) }
                    }
                }
                Button("全部（36站）") { model.applyAllPresets() }
            }
            .fixedSize()
            .help("切换测试列：默认精选 / 按国家（ipure.dev/link）/ 全部 36 站")
            Button("清空") { model.clearResults() }.fixedSize()
            Button("导出 CSV") { model.saveCSVToDownloads() }.fixedSize()
        }
        .padding(10)
    }

    // MARK: - Matrix

    private var contentHeight: CGFloat {
        CGFloat(max(1, model.filteredNodes.count)) * 37 + 31
    }

    private var matrix: some View {
        // Lazy grids: only visible rows are built. Cell results are pushed
        // through per-cell CellTokens (see CellView), so this container never
        // needs to re-render on result writes — only gridRevision (reset/
        // clear) and structural changes (nodes/targets/width) rebuild it.
        ScrollView([.vertical, .horizontal]) {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                Section {
                    ForEach(Array(model.filteredNodes.enumerated()), id: \.element.id) { pair in
                        nodeRow(pair.element, index: pair.offset)
                        Divider().opacity(0.35)
                    }
                    if model.filteredNodes.isEmpty {
                        VStack(spacing: 8) {
                            Text("暂无节点")
                                .font(.title3)
                            Text("请先选择订阅，或粘贴订阅链接导入。")
                                .foregroundStyle(.secondary)
                        }
                        .frame(width: nodeColumnWidth + CGFloat(model.targets.count) * 84 + 76,
                               alignment: .center)
                        .frame(maxWidth: .infinity, minHeight: 240)
                    }
                } header: {
                    headerRow
                }
            }
            .frame(minWidth: nodeColumnWidth + CGFloat(model.targets.count) * 84 + 76,
                   alignment: .leading)
            .overlay(alignment: .topLeading) {
                // Single AppKit splitter over the full content height. During
                // a drag only the hairline preview moves (at liveWidth);
                // columns keep the committed width until mouse-up, so the
                // scroll view never resizes mid-gesture (that was the shaking).
                // The overlay sits OUTSIDE the LazyVStack's minWidth frame so
                // the hit strip can't shift the layout; zIndex keeps it above
                // the cell backgrounds (overlay content is behind cells otherwise).
                ZStack(alignment: .topLeading) {
                    if let live = dragState.liveWidth {
                        Rectangle()
                            .fill(Color.accentColor.opacity(0.7))
                            .frame(width: 2, height: contentHeight)
                            // True boundary = node text frame + 8pt padding on
                            // each side + 5pt spacer = columnWidth + 21.
                            // Center the 2pt hairline on it (21 - 1).
                            .offset(x: live + 20)
                    }
                    ColumnSplitter(width: nodeColumnWidth, dragState: dragState)
                        .frame(width: 24, height: contentHeight)
                        // Center the 24pt strip on that same boundary (21 - 12).
                        .offset(x: nodeColumnWidth + 9)
                }
                .zIndex(1)
            }
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private func sortArrow(for column: AppModel.SortColumn) -> String {
        guard model.sortColumn == column else { return "" }
        return model.sortDirection == .ascending ? " ↑" : " ↓"
    }

    private var headerRow: some View {
        HStack(spacing: 0) {
            Text("节点 \\ 网站")
                .font(.caption.bold())
                .frame(width: nodeColumnWidth, alignment: .leading)
                .padding(.horizontal, 8)
            Spacer().frame(width: 5)
            ForEach(model.targets) { t in
                Button {
                    model.toggleSort(column: .target(t.id))
                } label: {
                    Text(t.name + sortArrow(for: .target(t.id)))
                        .font(.caption.bold())
                        .lineLimit(1)
                        .frame(width: 84, height: 30)
                }
                .buttonStyle(.plain)
                .help("点击按此列延迟排序（\(t.url)）")
                .contextMenu {
                    Button("删除此列", role: .destructive) { model.removeTarget(t) }
                }
            }
            Button {
                model.toggleSort(column: .average)
            } label: {
                Text("平均" + sortArrow(for: .average))
                    .font(.caption.bold())
                    .frame(width: 76, height: 30)
            }
            .buttonStyle(.plain)
            .help("点击按平均延迟排序")
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func nodeRow(_ node: ProxyNode, index: Int) -> some View {
        NodeRowView(node: node, targets: model.targets,
                    nodeColumnWidth: nodeColumnWidth, model: model,
                    rowIndex: index,
                    gridRevision: model.gridRevision)
    }

    // MARK: - Sheets

    private var addTargetSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("添加测试网站").font(.headline)
            TextField("名称，如：Bilibili", text: $newTargetName)
            TextField("URL，如：https://www.bilibili.com", text: $newTargetURL)
            HStack {
                Spacer()
                Button("取消") { showAddTarget = false }
                Button("添加") {
                    model.addTarget(name: newTargetName, url: newTargetURL)
                    newTargetName = ""; newTargetURL = ""
                    showAddTarget = false
                }
                .disabled(newTargetName.isEmpty || newTargetURL.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 380)
    }
}

struct SettingsSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("appearance") private var appearance = "system"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("mihomo 控制器设置").font(.headline)
            Text("默认从 Clash Verge 配置自动读取，也可手动修改后点「重新连接」。")
                .font(.caption)
                .foregroundStyle(.secondary)
            Form {
                TextField("控制地址", text: $model.controllerAddress)
                SecureField("Secret", text: $model.controllerSecret)
                Picker("测试并发", selection: $model.concurrency) {
                    ForEach([4, 8, 10, 16, 32, 64], id: \.self) { Text("\($0)") }
                }
                Picker("单次超时", selection: $model.timeoutMs) {
                    Text("3秒").tag(3000)
                    Text("5秒").tag(5000)
                    Text("8秒").tag(8000)
                }
                Picker("外观", selection: $appearance) {
                    Text("日").tag("light")
                    Text("夜").tag("dark")
                    Text("跟随系统").tag("system")
                }
                .pickerStyle(.segmented)
            }
            Text("当前状态：\(model.statusText)")
                .font(.caption)
            Text("参考 ipure.dev/link：36 站以并发 10 运行，每站最多采样 3 次取中位数、单次超时 4 秒（浏览器 fetch，直连目标站点）。本应用改为经 mihomo 逐节点测试，速度会慢于浏览器直连。")
                .font(.caption2)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("重新连接") {
                    model.connect()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 440)
    }
}

/// One matrix row. Does NOT hold @EnvironmentObject: SwiftUI invalidates
/// every view importing an ObservableObject when ANY of its @Published
/// properties changes, so per-row environment access rebuilt all rows on
/// every cell result. The row takes plain values + revision tokens; only
/// RowAvgLabel (row token) and CellView (cell token) re-render on change.
private struct NodeRowView: View, Equatable {
    let node: ProxyNode
    let targets: [TargetSite]
    let nodeColumnWidth: Double
    let model: AppModel
    /// Row index in filteredNodes — part of Equatable identity so a pure
    /// reorder (sort click) still forces re-render.
    let rowIndex: Int
    /// Whole-grid reset counter — part of identity so resetGrid() forces
    /// every row to re-read (cells were wiped underneath).
    let gridRevision: Int

    static func == (lhs: NodeRowView, rhs: NodeRowView) -> Bool {
        lhs.node == rhs.node && lhs.targets == rhs.targets
            && lhs.nodeColumnWidth == rhs.nodeColumnWidth
            && lhs.rowIndex == rhs.rowIndex
            && lhs.gridRevision == rhs.gridRevision
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 1) {
                Text(node.name)
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .help(node.name)
                Text(node.type)
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
            }
            .frame(width: nodeColumnWidth, alignment: .leading)
            .padding(.horizontal, 8)

            Spacer().frame(width: 5)

            ForEach(targets) { t in
                CellView(node: node, target: t, model: model,
                         token: model.cellToken(CellKey(node: node.name, targetID: t.id)),
                         gridRevision: gridRevision)
            }

            RowAvgLabel(node: node, model: model,
                        token: model.rowToken(node.name),
                        gridRevision: gridRevision)
                .frame(width: 76, height: 34)
        }
        .frame(height: 36)
    }
}

/// 平均 column label: observes ONLY this row's token, so a cell result in
/// the row repaints one label — never the row's other cells or other rows.
private struct RowAvgLabel: View {
    let node: ProxyNode
    let model: AppModel
    @ObservedObject var token: CellToken
    let gridRevision: Int

    var body: some View {
        let _ = gridRevision
        Text(model.rowText(node))
            .font(.system(size: 11, design: .monospaced))
    }
}

/// One cell. Observes ONLY its own token (and the grid-reset counter), so a
/// result landing here re-renders exactly this view — independent of any
/// parent rebuild, which LazyVStack does not reliably provide.
private struct CellView: View {
    let node: ProxyNode
    let target: TargetSite
    let model: AppModel
    @ObservedObject var token: CellToken
    let gridRevision: Int

    var body: some View {
        let _ = gridRevision
        let state = model.state(node: node, target: target)
        let bg: Color
        let text: String
        switch state {
        case .idle:
            bg = Color.secondary.opacity(0.08); text = "—"
        case .testing:
            bg = Color.orange.opacity(0.18); text = "测试中"
        case .done(let ms):
            bg = latencyColor(ms); text = "\(ms) ms"
        case .failed:
            bg = Color.red.opacity(0.16); text = "失败"
        }
        return Text(text)
            .font(.system(size: 11, design: .monospaced))
            .frame(width: 84, height: 36)
            .background(bg)
            .help(helpText(state: state))
    }

    private func helpText(state: CellState) -> String {
        switch state {
        case .done(let ms): return "\(node.name) → \(target.name)\n\(target.url)\n\(ms) ms"
        case .failed(let m): return "\(node.name) → \(target.name)\n失败：\(m)\n\(target.url)"
        default: return "\(node.name) → \(target.name)\n\(target.url)"
        }
    }

    private func latencyColor(_ ms: Int) -> Color {
        switch ms {
        case ..<100: return Color.green.opacity(0.28)
        case ..<250: return Color.yellow.opacity(0.30)
        case ..<500: return Color.orange.opacity(0.30)
        default: return Color.red.opacity(0.24)
        }
    }
}

#Preview {
    ContentView().environmentObject(AppModel())
}
