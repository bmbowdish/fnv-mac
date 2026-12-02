// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Braden Bowdish
// The installer's pages: a list of them on the left, one at a time on the right, Back and Continue at the bottom.
import Combine
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
  @EnvironmentObject var installer: Installer

  var body: some View {
    HStack(spacing: 0) {
      Sidebar()
        .frame(width: 200)
      Divider()
      VStack(spacing: 0) {
        Group {
          switch installer.page {
          case .welcome: WelcomePage()
          case .requirements: RequirementsPage()
          case .game: GamePage()
          case .options: OptionsPage()
          case .install: InstallPage()
          case .finish: FinishPage()
          }
        }
        // long lines are hard to read: a wide window keeps the page at a readable width
        .frame(maxWidth: 820, maxHeight: .infinity, alignment: .topLeading)
        .padding(28)
        .frame(maxWidth: .infinity, alignment: .leading)
        Divider()
        BottomBar()
          .padding(.horizontal, 20)
          .padding(.vertical, 14)
      }
    }
  }
}

struct Sidebar: View {
  @EnvironmentObject var installer: Installer

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      BoxIcon(size: 84)
        .padding(.bottom, 16)
      ForEach(Installer.Page.allCases, id: \.self) { page in
        let current = page == installer.page
        let past = page.rawValue < installer.page.rawValue
        HStack(spacing: 10) {
          Circle()
            .fill(current ? Color.accentColor : past ? Color.secondary : Color.secondary.opacity(0.3))
            .frame(width: 8, height: 8)
          Text(page.title)
            .fontWeight(current ? .semibold : .regular)
            .foregroundStyle(current ? .primary : .secondary)
        }
        .padding(.vertical, 6)
      }
      Spacer()
    }
    .padding(24)
    .frame(maxHeight: .infinity, alignment: .top)
    .background(.background.secondary)
  }
}

struct BottomBar: View {
  @EnvironmentObject var installer: Installer

  var body: some View {
    HStack {
      if let back = backPage {
        Button("Back") { installer.page = back }
          .controlSize(.large)
      }
      Spacer()
      switch installer.page {
      case .welcome:
        Button("Continue") { installer.page = .requirements }
          .primary()
      case .requirements:
        Button("Continue") { installer.page = .game }
          .primary()
          .disabled(!installer.requirementsMet)
      case .game:
        Button("Continue") { installer.page = .options }
          .primary()
          .disabled(installer.game?.usable != true)
      case .options:
        Button("Install") { installer.startInstall() }
          .primary()
          .disabled(installer.codeDirProblem != nil)
      case .install:
        if installer.running {
          Button("Stop") { installer.stop() }
            .controlSize(.large)
        } else if installer.failure != nil {
          Button("Copy Details") { installer.copyDetails() }
            .controlSize(.large)
          Button("Try Again") { installer.run() }
            .primary()
        }
      case .finish:
        Button("Quit") { NSApp.terminate(nil) }
          .controlSize(.large)
      }
    }
  }

  private var backPage: Installer.Page? {
    switch installer.page {
    case .welcome, .finish: nil
    case .install: installer.running ? nil : .options
    default: Installer.Page(rawValue: installer.page.rawValue - 1)
    }
  }
}

extension View {
  func primary() -> some View {
    buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
  }
}

struct PageTitle: View {
  let text: String
  var body: some View {
    Text(text).font(.title).fontWeight(.semibold).padding(.bottom, 6)
  }
}

// MARK: - Welcome

struct WelcomePage: View {
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      PageTitle(text: "Play Fallout: New Vegas on your Mac")
      Text(
        "This installer builds the game so it runs on your Mac by itself, with no Windows and no emulator. "
          + "It does all the work. You just answer a few questions."
      )
      .fixedSize(horizontal: false, vertical: true)
      VStack(alignment: .leading, spacing: 12) {
        Text("You'll need:").fontWeight(.semibold)
        Need(icon: "opticaldisc", text: "Your own copy of the game, the PC version from GOG")
        Need(icon: "wifi", text: "An internet connection")
        Need(icon: "internaldrive", text: "About 4 GB of free storage space")
        Need(icon: "powerplug", text: "Some time. The first install often takes 30 minutes or more, so keep your Mac plugged in")
      }
      .padding(16)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
      Text(
        "Why so long? Your Mac rebuilds the game from your own copy. Nothing from the game is downloaded, "
          + "which is also why you need to own it."
      )
      .font(.callout)
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
    }
  }
}

struct Need: View {
  let icon: String
  let text: String
  var body: some View {
    HStack(spacing: 12) {
      Image(systemName: icon).frame(width: 22).foregroundStyle(.orange)
      Text(text)
    }
  }
}

// MARK: - Requirements

struct RequirementsPage: View {
  @EnvironmentObject var installer: Installer
  @State private var askedForTools = false
  /// While Apple's developer tools are missing the page checks again every few seconds, so it notices when they arrive.
  private let timer = Timer.publish(every: 5, on: .main, in: .common).autoconnect()

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      PageTitle(text: "Checking your Mac")
      if installer.requirements.isEmpty {
        ProgressView("Checking…")
      }
      ForEach(installer.requirements) { r in
        HStack(alignment: .top, spacing: 12) {
          Image(systemName: icon(r.state))
            .font(.title2)
            .foregroundStyle(color(r.state))
            .frame(width: 28)
          VStack(alignment: .leading, spacing: 3) {
            Text(r.title).fontWeight(.semibold)
            Text(r.detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if r.id == "clt" && r.state == .missing {
              toolsHelp.padding(.top, 6)
            }
          }
        }
      }
      if installer.requirementsMet {
        Label("Your Mac is ready. Click Continue.", systemImage: "hand.thumbsup.fill")
          .foregroundStyle(.green)
          .padding(.top, 8)
      }
    }
    .onAppear { installer.checkRequirements() }
    .onReceive(timer) { _ in
      if !installer.requirementsMet && !installer.checking { installer.checkRequirements() }
    }
  }

  @ViewBuilder private var toolsHelp: some View {
    VStack(alignment: .leading, spacing: 8) {
      Button("Install Developer Tools") {
        installer.installCommandLineTools()
        askedForTools = true
      }
      .buttonStyle(.borderedProminent)
      if askedForTools {
        Text(
          "A box from Apple should pop up. Click Install, then Agree. It downloads for about 5 to 15 minutes. "
            + "Leave this window open: it will notice by itself when they're done."
        )
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text("Waiting for the developer tools…").font(.callout).foregroundStyle(.secondary)
        }
      }
    }
  }

  private func icon(_ s: Requirement.State) -> String {
    switch s {
    case .ok: "checkmark.circle.fill"
    case .warning: "exclamationmark.triangle.fill"
    case .missing: "xmark.circle.fill"
    }
  }

  private func color(_ s: Requirement.State) -> Color {
    switch s {
    case .ok: .green
    case .warning: .orange
    case .missing: .red
    }
  }
}

// MARK: - Game folder

struct GamePage: View {
  @EnvironmentObject var installer: Installer
  @State private var dropping = false
  @State private var showHelp = false

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      PageTitle(text: "Where's your game?")
      Text("Find your Fallout New Vegas folder: the one with a file named FalloutNV.exe and a folder named Data inside.")
        .fixedSize(horizontal: false, vertical: true)

      VStack(spacing: 10) {
        Image(systemName: "folder.fill")
          .font(.system(size: 38))
          .foregroundStyle(dropping ? Color.accentColor : .secondary)
        Text("Drag the game folder here").font(.headline)
        Button("or Choose Folder…") { installer.chooseGameFolder() }
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, 22)
      .background(
        RoundedRectangle(cornerRadius: 12)
          .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [7]))
          .foregroundStyle(dropping ? Color.accentColor : .secondary.opacity(0.5))
      )
      .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
        guard let p = providers.first else { return false }
        _ = p.loadObject(ofClass: URL.self) { url, _ in
          guard let url else { return }
          Task { @MainActor in
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
            // someone may drop FalloutNV.exe itself rather than its folder
            installer.gameDir = isDir.boolValue ? url : url.deletingLastPathComponent()
          }
        }
        return true
      }

      if let dir = installer.gameDir, let game = installer.game {
        GameResult(dir: dir, game: game)
      }

      DisclosureGroup("I don't have the game on my Mac yet", isExpanded: $showHelp) {
        Text(
          "Buy Fallout: New Vegas on GOG.com and install it on a Windows PC with GOG Galaxy. Then copy the whole "
            + "game folder to your Mac, with a USB drive or over the network. It's usually in "
            + "C:\\Program Files (x86)\\GOG Galaxy\\Games\\Fallout New Vegas. Put it anywhere on your Mac, "
            + "like your Documents folder."
        )
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 6)
      }
      .font(.callout)
    }
  }
}

struct GameResult: View {
  let dir: URL
  let game: GameReport

  var body: some View {
    HStack(alignment: .top, spacing: 12) {
      Image(systemName: game.usable ? "checkmark.circle.fill" : "xmark.circle.fill")
        .font(.title2)
        .foregroundStyle(game.usable ? .green : .red)
      VStack(alignment: .leading, spacing: 4) {
        Text(headline).fontWeight(.semibold)
        Text(dir.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        if let detail {
          Text(detail).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        if game.usable && game.steam {
          Text("This looks like the Steam version. It hasn't been tested; the GOG version is the one known to work.")
            .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
      }
    }
  }

  private var headline: String {
    if game.usable { return "Found it! This is the right version of the game." }
    if game.missing.contains("FalloutNV.exe") { return "That doesn't look like the game folder." }
    if !game.missing.isEmpty { return "This game folder is missing some files." }
    return "This is a different version of the game."
  }

  private var detail: String? {
    if game.usable { return nil }
    if game.missing.contains("FalloutNV.exe") {
      return "There's no FalloutNV.exe in it. Try the folder one level up or down."
    }
    if !game.missing.isEmpty {
      return "Missing: \(game.missing.joined(separator: ", ")). Copy the whole game folder again, everything in it."
    }
    return "Yours is version \(game.exeVersion ?? "unknown"); this needs \(GameReport.wantedVersion), "
      + "the latest PC version. Update the game in GOG Galaxy, then copy it over again."
  }
}

// MARK: - Options

struct OptionsPage: View {
  @EnvironmentObject var installer: Installer
  @State private var advanced = false

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      PageTitle(text: "Ready to install")
      Text("Click Install to start. You can use your Mac for other things while it works.")
      VStack(alignment: .leading, spacing: 12) {
        Toggle(isOn: $installer.copyToApplications) {
          VStack(alignment: .leading) {
            Text("Put the game in my Applications folder")
            Text("So you can open it from Launchpad or the Applications folder, like any app.")
              .font(.callout).foregroundStyle(.secondary)
          }
        }
        Toggle(isOn: $installer.buildModManager) {
          VStack(alignment: .leading) {
            Text("Also install FNV Mod Manager")
            Text("An app for adding mods to the game. Leave it on if you're not sure.")
              .font(.callout).foregroundStyle(.secondary)
          }
        }
      }
      .toggleStyle(.checkbox)

      DisclosureGroup("Advanced", isExpanded: $advanced) {
        VStack(alignment: .leading, spacing: 10) {
          if installer.embeddedCheckout == nil {
            LabeledContent("Code folder") {
              HStack {
                Text(installer.codeDir.path).lineLimit(1).truncationMode(.middle)
                Button("Change…") { installer.chooseCodeFolder() }
              }
            }
          } else {
            LabeledContent("Code folder") {
              Text(installer.codeDir.path).lineLimit(1).truncationMode(.middle)
            }
          }
          if let p = installer.codeDirProblem {
            Text(p).foregroundStyle(.red).font(.callout)
          }
          if installer.hasTranslation {
            Toggle("Convert the game again, even if it was converted before", isOn: $installer.translateAgain)
              .toggleStyle(.checkbox)
          }
        }
        .padding(.top, 8)
      }
      // a problem with the code folder blocks Install, so it is shown even with Advanced closed
      .onAppear { if installer.codeDirProblem != nil { advanced = true } }
    }
  }
}

// MARK: - Install

struct InstallPage: View {
  @EnvironmentObject var installer: Installer
  @State private var showDetails = false

  var body: some View {
    // the bar and the list of steps always stay in view; the details fill only the room left under them
    VStack(alignment: .leading, spacing: 14) {
      PageTitle(text: installer.failure == nil ? "Installing…" : "The install stopped")

      if let failure = installer.failure {
        Label {
          Text(failure).fixedSize(horizontal: false, vertical: true)
        } icon: {
          Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
      } else {
        VStack(alignment: .leading, spacing: 6) {
          ProgressView(value: installer.overallProgress)
          Text(String(format: "%.0f%% done", installer.overallProgress * 100))
            .font(.callout).foregroundStyle(.secondary)
        }
      }

      VStack(alignment: .leading, spacing: showDetails ? 4 : 8) {
        ForEach(installer.steps) { StepRow(step: $0) }
      }
      .font(showDetails ? .callout : .body)

      Button {
        withAnimation(.easeInOut(duration: 0.2)) { showDetails.toggle() }
      } label: {
        Label(showDetails ? "Hide details" : "Show details", systemImage: showDetails ? "chevron.down" : "chevron.right")
          .font(.callout)
      }
      .buttonStyle(.plain)
      .foregroundStyle(.secondary)

      if showDetails {
        LogView(lines: installer.log)
          .frame(minHeight: 80, maxHeight: .infinity)
      } else {
        Spacer(minLength: 0)
      }
    }
  }
}

struct StepRow: View {
  let step: Step

  var body: some View {
    HStack(spacing: 10) {
      Group {
        switch step.state {
        case .waiting: Image(systemName: "circle").foregroundStyle(.tertiary)
        case .running: ProgressView().controlSize(.small)
        case .done, .skipped: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        }
      }
      .frame(width: 18)
      Text(step.title)
        .fontWeight(step.state == .running ? .semibold : .regular)
        .foregroundStyle(step.state == .waiting ? .secondary : .primary)
      if !step.note.isEmpty {
        Text(step.note).font(.callout).foregroundStyle(.secondary)
      }
      Spacer()
      if step.state == .running, let started = step.started {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
          Text(duration(ctx.date.timeIntervalSince(started)))
            .monospacedDigit().font(.callout).foregroundStyle(.secondary)
        }
      }
    }
  }

  private func duration(_ t: TimeInterval) -> String {
    let s = Int(t)
    return s >= 3600
      ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
  }
}

struct LogView: View {
  let lines: [String]

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 1) {
          ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
            Text(line)
              .font(.system(size: 11, design: .monospaced))
              .textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading)
              .id(i)
          }
        }
        .padding(8)
      }
      .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
      .onChange(of: lines.count) { _, n in proxy.scrollTo(n - 1, anchor: .bottom) }
      .onAppear { proxy.scrollTo(lines.count - 1, anchor: .bottom) }
    }
  }
}

// MARK: - Finish

struct FinishPage: View {
  @EnvironmentObject var installer: Installer

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Image(systemName: "checkmark.seal.fill").font(.system(size: 48)).foregroundStyle(.green)
      PageTitle(text: "All done!")
      Text(whereItIs).fixedSize(horizontal: false, vertical: true)
      Button {
        installer.open(installer.installedApp)
      } label: {
        Label("Play Fallout: New Vegas", systemImage: "play.fill").padding(.horizontal, 8)
      }
      .primary()
      VStack(alignment: .leading, spacing: 8) {
        Text("Good to know").fontWeight(.semibold)
        Text("• A settings window opens before the game. Pick your screen size there, then click Play.")
        if installer.installedModManager != nil {
          Text("• To add mods, open FNV Mod Manager, or click Mods… in that settings window.")
        }
        Text("• If the game ever asks where your game folder is, choose the same folder you picked here.")
      }
      .font(.callout)
      .fixedSize(horizontal: false, vertical: true)
      HStack {
        Button("Show in Finder") { installer.reveal(installer.installedApp) }
        if installer.installedModManager != nil {
          Button("Open FNV Mod Manager") { installer.open(installer.installedModManager) }
        }
      }
    }
  }

  private var whereItIs: String {
    let folder = installer.installedApp?.deletingLastPathComponent().path ?? ""
    if folder.hasSuffix("/Applications") {
      return "Fallout: New Vegas is in your Applications folder. Open it from there or from Launchpad any time."
    }
    return "Fallout: New Vegas is ready. It's in \(folder)."
  }
}
