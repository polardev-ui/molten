import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct MoltenVMApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var store = VMStore()
    @StateObject private var runner = VMRunner()

    var body: some Scene {
        WindowGroup("MoltenVM") {
            ContentView()
                .environmentObject(store)
                .environmentObject(runner)
                .preferredColorScheme(.dark)
                .frame(minWidth: 860, minHeight: 620)
                .tint(Theme.accent)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1040, height: 800)
    }
}
