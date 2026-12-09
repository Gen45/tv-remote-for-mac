import AppKit
import SwiftUI

@main
@MainActor
struct TVRemoteApp: App {
    @NSApplicationDelegateAdaptor(TVRemoteAppDelegate.self) private var appDelegate
    @StateObject private var model = RemoteModel()

    var body: some Scene {
        Window("TV Remote", id: "remote") {
            RemoteView(model: model)
        }
        .windowResizability(.contentSize)
    }
}

final class TVRemoteAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}
