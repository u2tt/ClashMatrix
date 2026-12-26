import SwiftUI
import AppKit

@main
struct ClashMatrixApp: App {
    @StateObject private var model = AppModel()
    @AppStorage("appearance") private var appearance: String = "system"

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 980, minHeight: 620)
                .onAppear { Self.applyAppearance(appearance) }
                .onChange(of: appearance) { _, newValue in Self.applyAppearance(newValue) }
        }
        .windowResizability(.contentMinSize)
        .commands {
            CommandMenu("测试") {
                Button("开始测试") { model.startTest() }
                    .keyboardShortcut("r", modifiers: [.command])
                Button("停止测试") { model.stopTest() }
                    .keyboardShortcut(".", modifiers: [.command])
            }
        }

        Settings {
            SettingsSheet()
                .environmentObject(model)
        }
        .keyboardShortcut(",", modifiers: [.command])
    }

    /// 日 / 夜 / 跟随系统. Setting NSApp.appearance covers the window chrome,
    /// sheets and the AppKit splitter too — preferredColorScheme would only
    /// reach the SwiftUI content.
    static func applyAppearance(_ value: String) {
        switch value {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: NSApp.appearance = nil
        }
    }
}
