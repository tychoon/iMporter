import AppKit
import SwiftUI

@main
struct PhotoFlowApp: App {

    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    @StateObject private var library = CameraLibrary()
    @StateObject private var importer = ImportManager()

    var body: some Scene {
        WindowGroup("iMporter — iPhone 素材筛选导入") {
            ContentView()
                .environmentObject(library)
                .environmentObject(importer)
                .task {
                    NSApp.activate(ignoringOtherApps: true)
                }
        }
        .windowToolbarStyle(.unifiedCompact)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .sidebar) {
                Button("重新检测设备") {
                    library.rescan()
                }
                .keyboardShortcut("r", modifiers: .command)
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}
