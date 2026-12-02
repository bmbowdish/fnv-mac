// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Braden Bowdish
// FNV Mac Installer: builds the Mac port of Fallout: New Vegas from the player's own copy of the game, step by step,
// for someone who has never opened Terminal.
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
  weak var installer: Installer?

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

  /// No size saved yet (the first launch): the window would open as big as the screen, since the pages stretch.
  private var firstLaunch = false

  func applicationWillFinishLaunching(_ notification: Notification) {
    firstLaunch = UserDefaults.standard.string(forKey: "NSWindow Frame main") == nil
  }

  @MainActor
  func applicationDidFinishLaunching(_ notification: Notification) {
    guard firstLaunch else { return }
    DispatchQueue.main.async {
      guard let window = NSApp.windows.first(where: { $0.isVisible }) else { return }
      window.setContentSize(NSSize(width: 780, height: 540))
      window.center()
    }
  }

  /// Quitting during the build asks first, and stops what is running.
  @MainActor
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard let installer, installer.running else { return .terminateNow }
    let alert = NSAlert()
    alert.messageText = "Stop installing?"
    alert.informativeText =
      "The game isn't finished yet. If you quit now, open the installer again later and it picks up where it left off."
    alert.addButton(withTitle: "Keep Installing")
    alert.addButton(withTitle: "Quit")
    if alert.runModal() == .alertFirstButtonReturn { return .terminateCancel }
    installer.stop()
    return .terminateNow
  }
}

@main
struct FNVInstallerApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
  @StateObject private var installer = Installer()

  init() {
    // build.sh: FNV Mac Installer --render-icon <file.png> writes the app's icon and quits
    let args = CommandLine.arguments
    if let i = args.firstIndex(of: "--render-icon"), i + 1 < args.count {
      exit(BoxIcon.render(to: args[i + 1]) ? 0 : 1)
    }
  }

  var body: some Scene {
    Window("Fallout: New Vegas for Mac", id: "main") {
      ContentView()
        .environmentObject(installer)
        .frame(minWidth: 780, idealWidth: 780, minHeight: 540, idealHeight: 540)
        .onAppear { appDelegate.installer = installer }
    }
    .windowResizability(.contentMinSize)
    .defaultSize(width: 780, height: 540)
    .commands {
      CommandGroup(replacing: .newItem) {}
    }
  }
}

