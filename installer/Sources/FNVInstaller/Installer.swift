// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Braden Bowdish
// The installer's state, and the build it runs: the README's Install steps, one after another.
import AppKit
import Foundation

struct Step: Identifiable {
  enum Kind { case code, python, config, translate, compile, app, modManager, copy }
  enum State { case waiting, running, done, skipped, failed }
  let kind: Kind
  var id: Kind { kind }
  var title: String
  var note = ""
  var state = State.waiting
  /// nil: no measure of how far along it is
  var progress: Double?
  var started: Date?
  var finished: Date?
}

@MainActor
final class Installer: ObservableObject {
  enum Page: Int, CaseIterable {
    case welcome, requirements, game, options, install, finish
    var title: String {
      switch self {
      case .welcome: "Introduction"
      case .requirements: "Requirements"
      case .game: "Game Folder"
      case .options: "Options"
      case .install: "Build"
      case .finish: "Done"
      }
    }
  }

  static let repoURL = "https://github.com/bmbowdish/fnv-mac"
  static let appName = "Fallout New Vegas.app"
  static let modManagerName = "FNV Mod Manager.app"

  @Published var page = Page.welcome

  @Published var requirements: [Requirement] = []
  @Published var checking = false
  var requirementsMet: Bool { !requirements.isEmpty && !requirements.contains { $0.state == .missing } }

  @Published var gameDir: URL? { didSet { inspectGame() } }
  @Published var game: GameReport?

  /// The checkout this app was built in; when there is one, the build uses it.
  let embeddedCheckout = enclosingCheckout()
  @Published var codeDir: URL
  @Published var buildModManager = true
  @Published var copyToApplications = true
  @Published var translateAgain = false

  @Published var steps: [Step] = []
  @Published var log: [String] = []
  @Published var running = false
  @Published var failure: String?
  @Published var installedApp: URL?
  @Published var installedModManager: URL?

  private var job: Job?
  private var activity: NSObjectProtocol?
  private var logHandle: FileHandle?
  static let logURL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Logs/FNV Mac Installer.log")

  init() {
    let d = UserDefaults.standard
    codeDir =
      embeddedCheckout
      ?? d.string(forKey: "codeDir").map { URL(fileURLWithPath: $0) }
      ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("fnv-mac")
    // the game folder: the one chosen here before, the checkout's local.mk, or one found in the usual places
    if let p = d.string(forKey: "gameDir") ?? localMkValue("GAME_DIR") {
      gameDir = URL(fileURLWithPath: p)
    } else {
      gameDir = Self.findGame()
    }
    inspectGame()
  }

  // MARK: Requirements

  func checkRequirements() {
    checking = true
    let dir = codeDir
    Task.detached {
      let r = Requirements.check(codeDir: dir)
      await MainActor.run {
        self.requirements = r
        self.checking = false
      }
    }
  }

  /// Opens Apple's installer for the command line tools (it runs on its own; "Check Again" sees the result).
  func installCommandLineTools() {
    Shell.capture(["xcode-select", "--install"])
  }

  // MARK: Game folder

  func inspectGame() {
    game = gameDir.map(GameReport.inspect)
  }

  func chooseGameFolder() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.message = "Choose the game's folder: the one with FalloutNV.exe and Data in it."
    panel.prompt = "Choose"
    if let gameDir { panel.directoryURL = gameDir }
    if panel.runModal() == .OK, let url = panel.url { gameDir = url }
  }

  /// A folder with FalloutNV.exe in it, in or one level under the places a copied game usually goes.
  static func findGame() -> URL? {
    let fm = FileManager.default
    let home = fm.homeDirectoryForCurrentUser
    let roots =
      ["Games", "Desktop", "Downloads", "Documents", "Applications"].map { home.appendingPathComponent($0) }
      + [URL(fileURLWithPath: "/Applications")]
    for root in roots {
      if fm.fileExists(atPath: root.appendingPathComponent("FalloutNV.exe").path) { return root }
      let kids = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
      for k in kids where fm.fileExists(atPath: k.appendingPathComponent("FalloutNV.exe").path) { return k }
    }
    return nil
  }

  // MARK: Where the code goes

  /// nil when the folder will do: it holds the code already, or it is empty or not there yet.
  var codeDirProblem: String? {
    if isCheckout(codeDir) { return nil }
    let fm = FileManager.default
    var isDir: ObjCBool = false
    if fm.fileExists(atPath: codeDir.path, isDirectory: &isDir) {
      if !isDir.boolValue { return "There is a file with that name." }
      let kids = ((try? fm.contentsOfDirectory(atPath: codeDir.path)) ?? []).filter { $0 != ".DS_Store" }
      if !kids.isEmpty { return "This folder has other things in it. Choose an empty folder, or a new one." }
    }
    if codeDir.path.contains(" ") { return "The build can't work in a folder whose path has spaces in it." }
    return nil
  }

  func chooseCodeFolder() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = true
    panel.message = "Choose where the port's code goes. A folder named fnv-mac is made in it."
    panel.prompt = "Choose"
    if panel.runModal() == .OK, let url = panel.url {
      codeDir = isCheckout(url) ? url : url.appendingPathComponent("fnv-mac")
    }
  }

  var hasTranslation: Bool {
    FileManager.default.fileExists(atPath: codeDir.appendingPathComponent("gen/tables.c").path)
  }

  // MARK: The build

  func startInstall() {
    guard let gameDir else { return }
    let d = UserDefaults.standard
    d.set(gameDir.path, forKey: "gameDir")
    if embeddedCheckout == nil { d.set(codeDir.path, forKey: "codeDir") }
    var s: [Step] = [
      Step(kind: .code, title: isCheckout(codeDir) ? "Download the rest of the port" : "Download the port"),
      Step(kind: .python, title: "Set up the build tools"),
      Step(kind: .config, title: "Connect to your game"),
      Step(kind: .translate, title: "Convert the game (the longest step)"),
      Step(kind: .compile, title: "Build the game"),
      Step(kind: .app, title: "Make the app"),
    ]
    if buildModManager { s.append(Step(kind: .modManager, title: "Build FNV Mod Manager")) }
    if copyToApplications { s.append(Step(kind: .copy, title: "Put it in your Applications folder")) }
    steps = s
    log = []
    page = .install
    run()
  }

  /// Runs the steps not done yet: from the start, or from the one that failed.
  func run() {
    guard !running else { return }
    running = true
    failure = nil
    openLog()
    activity = ProcessInfo.processInfo.beginActivity(
      options: [.userInitiated, .idleSystemSleepDisabled], reason: "Building Fallout: New Vegas")
    Task {
      for i in steps.indices where steps[i].state != .done && steps[i].state != .skipped {
        steps[i].state = .running
        steps[i].started = Date()
        steps[i].finished = nil
        steps[i].note = ""
        steps[i].progress = nil
        append("==> \(steps[i].title)")
        let ok = await perform(i)
        steps[i].finished = Date()
        if job?.stopped == true {
          steps[i].state = .failed
          failure = "You stopped the install. Click Try Again to pick up where it left off."
          break
        }
        if !ok {
          steps[i].state = .failed
          if failure == nil { failure = diagnose(steps[i]) }
          break
        }
        if steps[i].state == .running { steps[i].state = .done }
      }
      job = nil
      running = false
      if let activity { ProcessInfo.processInfo.endActivity(activity) }
      activity = nil
      try? logHandle?.close()
      logHandle = nil
      if failure == nil {
        page = .finish
        NSApp.requestUserAttention(.informationalRequest)
      }
    }
  }

  func stop() { job?.stop() }

  /// How much of the whole install is done, from 0 to 1: each step weighted by about how long it takes.
  var overallProgress: Double {
    func weight(_ k: Step.Kind) -> Double {
      switch k {
      case .code: 8
      case .python: 4
      case .config: 1
      case .translate: 30
      case .compile: 50
      case .app: 3
      case .modManager: 3
      case .copy: 1
      }
    }
    let total = steps.reduce(0) { $0 + weight($1.kind) }
    guard total > 0 else { return 0 }
    let done = steps.reduce(0.0) { sum, s in
      switch s.state {
      case .done, .skipped: sum + weight(s.kind)
      case .running: sum + weight(s.kind) * (s.progress ?? 0.3)
      default: sum
      }
    }
    return done / total
  }

  /// A plain-words reason for a failed step, from the end of its output.
  private func diagnose(_ step: Step) -> String {
    let tail = log.suffix(80).joined(separator: "\n").lowercased()
    if tail.contains("could not resolve host") || tail.contains("failed to connect")
      || tail.contains("network is unreachable") || tail.contains("connection")
        && (step.kind == .code || step.kind == .python)
    {
      return "Couldn't reach the internet. Check your Wi-Fi, then click Try Again."
    }
    if tail.contains("no space left") {
      return "Your Mac ran out of storage space. Free up some space (about 4 GB), then click Try Again."
    }
    if tail.contains("xcrun: error") || tail.contains("invalid active developer path") {
      return "Apple's developer tools aren't working. Go back to Requirements and install them again."
    }
    return "Something went wrong while doing \"\(step.title.lowercased())\". Click Try Again. "
      + "If it fails again, click Copy Details and send them to whoever is helping you, "
      + "or post them in an issue on the project's GitHub page."
  }

  /// The end of the log, to paste into a message asking for help.
  func copyDetails() {
    let text = "FNV Mac Installer: \(failure ?? "")\n\n" + log.suffix(200).joined(separator: "\n")
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }

  private func perform(_ i: Int) async -> Bool {
    let q = Self.quote
    switch steps[i].kind {
    case .code:
      var script = "set -e\n"
      if !isCheckout(codeDir) {
        if let p = codeDirProblem { failure = p; return false }
        try? FileManager.default.createDirectory(
          at: codeDir.deletingLastPathComponent(), withIntermediateDirectories: true)
        script += "git clone --progress \(q(Self.repoURL)) \(q(codeDir.path))\n"
      }
      let existing = isCheckout(codeDir)
      script += "cd \(q(codeDir.path))\n"
      var subs = ["framework", "extension"]
      if buildModManager { subs.append("fnv-mac-mod-manager") }
      let third = ["third_party/dxvk", "third_party/dxbc-spirv", "third_party/spirv-cross"]
      if existing && embeddedCheckout == nil {
        // an install stopped while git was checking out leaves a submodule cloned but with its files gone, sometimes
        // not even at the pinned commit: submodule update sees nothing to do and the build can't find them (d3d9.h).
        // A submodule missing files is checked out again at its pinned commit (--force: even when it is there
        // already); the port itself just gets its missing files back.
        script += #"""
          n=$(git diff HEAD --name-only --diff-filter=D | wc -l | tr -d " ")
          if [ "$n" != 0 ]; then
            echo "Putting back $n missing files in the port"
            git diff HEAD -z --name-only --diff-filter=D | xargs -0 git checkout HEAD --
          fi
          git submodule foreach --quiet --recursive '
            n=$(git diff HEAD --name-only --diff-filter=D | wc -l | tr -d " ")
            if [ "$n" != 0 ]; then
              echo "Putting back $n missing files in $displaypath"
              git -C "$toplevel" -c advice.detachedHead=false submodule update --init --recursive --force -- "$sm_path"
            fi'

          """#
        // a checkout made before (not the one this app was built in: that one is someone's work) moves up to the newest
        // main, so installing again brings the fixes (#15 was an old build installed again). Only fast-forwards, and
        // only a checkout on main with no changes or commits of its own: anything else stays as it is, with a note.
        let populatedSubs = subs.filter { populated($0) }
        let populatedThird = third.filter { populated("framework/" + $0) }
        script += """
          update_code() {
            local branch old new
            branch=$(git symbolic-ref -q --short HEAD || true)
            if [ "$branch" != main ]; then
              echo "Not updating the code: it's on ${branch:-a detached commit}, not main."; return 0
            fi
            if [ -n "$(git status --porcelain --untracked-files=no --ignore-submodules=none)" ]; then
              echo "Not updating the code: it has changes of its own."; return 0
            fi
            if ! git fetch --quiet origin main; then
              echo "Couldn't check for a newer version of the code: building the one that's here."; return 0
            fi
            old=$(git rev-parse --short HEAD); new=$(git rev-parse --short FETCH_HEAD)
            if [ "$old" = "$new" ]; then echo "The code is up to date ($old)."; return 0; fi
            if ! git merge-base --is-ancestor HEAD FETCH_HEAD; then
              echo "Not updating the code: it has commits of its own."; return 0
            fi
            git merge --ff-only --quiet FETCH_HEAD
            echo "Updated the code from $old to $new."

          """
        if !populatedSubs.isEmpty {
          script += "    git -c advice.detachedHead=false submodule update --init --progress "
            + populatedSubs.map(q).joined(separator: " ") + "\n"
        }
        if !populatedThird.isEmpty {
          script += "    git -C framework -c advice.detachedHead=false submodule update --init --recursive "
            + "--progress "
            + populatedThird.map(q).joined(separator: " ") + "\n"
        }
        script += "}\nupdate_code\n"
      }
      // only the parts not checked out yet: a checkout someone works in keeps its submodules as they are
      for sub in subs where !populated(sub) {
        script += "git -c advice.detachedHead=false submodule update --init --progress \(sub)\n"
      }
      let missing = third.filter { !populated("framework/" + $0) }
      if !missing.isEmpty {
        script +=
          "git -C framework -c advice.detachedHead=false submodule update --init --recursive --progress "
          + missing.joined(separator: " ") + "\n"
      }
      script += "echo 'The code is in place.'\n"
      // git's output in plain words: what it is fetching, and how far along
      let names = [
        "framework": "the game engine", "extension": "the script extender",
        "fnv-mac-mod-manager": "the Mod Manager", "dxvk": "the graphics parts", "dxbc-spirv": "the graphics parts",
        "spirv-cross": "the graphics parts",
      ]
      var part = "the port"
      let ok = await sh(script, in: URL(fileURLWithPath: "/"), step: i) { line, step in
        if let r = line.range(of: "Cloning into '") {
          let last = String(line[r.upperBound...].prefix { $0 != "'" }.split(separator: "/").last ?? "")
          part = names[last] ?? "the port"
        }
        for (prefix, verb) in [("Receiving objects:", "Downloading"), ("Resolving deltas:", "Unpacking")] {
          if line.hasPrefix(prefix), let pct = line.dropFirst(prefix.count).split(separator: "%").first,
            let n = Double(pct.trimmingCharacters(in: .whitespaces))
          {
            step.note = "\(verb) \(part): \(Int(n))%"
          }
        }
      }
      steps[i].note = ""
      return ok

    case .python:
      guard let py = Requirements.python else {
        failure = "Apple's developer tools are missing. Go back to Requirements and install them."
        return false
      }
      let pip = ".venv/bin/python3 -m pip install --progress-bar off"
      let script = """
        set -e
        if [ ! -x .venv/bin/python3 ]; then echo "Making .venv from \(py.path) (Python \(py.version))"; \(q(py.path)) -m venv .venv; fi
        if .venv/bin/python3 -c 'import capstone' 2>/dev/null; then echo 'capstone is installed'; else \(pip) capstone; fi
        if .venv/bin/python3 -c 'import lief' 2>/dev/null; then echo 'lief is installed'; \
        else \(pip) lief || echo 'lief would not install: the icon comes from FalloutNV.ico instead'; fi
        # make boot builds the shader converter's libraries with these; Homebrew's are used when they're there
        for tool in meson ninja cmake; do
          if command -v $tool >/dev/null || [ -x .venv/bin/$tool ]; then echo "$tool is installed"; else \(pip) $tool; fi
        done
        """
      return await sh(script, step: i)

    case .config:
      do {
        let lief =
          Shell.capture([".venv/bin/python3", "-c", "import lief"], in: codeDir).status == 0
        try writeLocalMk(withIcon: !lief)
        append("local.mk: GAME_DIR = \(gameDir?.path ?? "")")
        return true
      } catch {
        failure = "Could not write local.mk: \(error.localizedDescription)"
        return false
      }

    case .translate:
      if !translateAgain && translationIsCurrent() {
        steps[i].state = .skipped
        steps[i].note = "Already translated from this copy of the game"
        append("The translation is up to date: skipped.")
        return true
      }
      // the translator counts the files it writes for the game's executable: "  120/222 files"
      var mainDone = false
      let ok = await sh("make gen", step: i) { line, step in
        if line.hasPrefix("translated ") { mainDone = true; step.progress = 0.95 }
        guard !mainDone else { return }
        let parts = line.trimmingCharacters(in: .whitespaces).split(separator: " ")
        if parts.count == 2, parts[1] == "files" {
          let nm = parts[0].split(separator: "/")
          if nm.count == 2, let n = Double(nm[0]), let m = Double(nm[1]), m > 0 {
            step.progress = max(step.progress ?? 0, 0.95 * n / m)
            step.note = "\(Int(n)) of \(Int(m)) files"
          }
        }
      }
      if ok, let gameDir {
        try? FileManager.default.createDirectory(
          at: codeDir.appendingPathComponent("build"), withIntermediateDirectories: true)
        try? (gameDir.path + "\n").write(to: translatedStamp, atomically: true, encoding: .utf8)
      }
      return ok

    case .compile:
      let total = objectsToBuild()
      let cpus = ProcessInfo.processInfo.activeProcessorCount
      var done = 0
      if total > 0 { steps[i].progress = 0 }
      // after the PATH's own, the meson, ninja and cmake the build tools step put in .venv
      return await sh("PATH=\"$PATH:$PWD/.venv/bin\" make -j\(cpus) boot", step: i) { line, step in
        guard total > 0, line.contains(" -c gen/") || line.contains(" -c modgen/") else { return }
        done += 1
        step.progress = min(Double(done) / Double(total), 1)
        step.note = "\(min(done, total)) of \(total) files"
      }

    case .app:
      let ok = await sh("make app", step: i)
      if ok { installedApp = codeDir.appendingPathComponent("build/\(Self.appName)") }
      return ok

    case .modManager:
      let ok = await sh("./fnv-mac-mod-manager/build.sh", step: i)
      if ok { installedModManager = codeDir.appendingPathComponent("fnv-mac-mod-manager/build/\(Self.modManagerName)") }
      return ok

    case .copy:
      let fm = FileManager.default
      var dest = URL(fileURLWithPath: "/Applications")
      if !fm.isWritableFile(atPath: dest.path) {
        dest = fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
      }
      var script = "set -e\nmkdir -p \(q(dest.path))\n"
      var apps: [(URL, URL)] = []
      for src in [installedApp, installedModManager].compactMap({ $0 }) {
        let to = dest.appendingPathComponent(src.lastPathComponent)
        apps.append((src, to))
        script += "rm -rf \(q(to.path))\nditto \(q(src.path)) \(q(to.path))\necho \(q("Copied to \(to.path)"))\n"
      }
      let ok = await sh(script, step: i)
      if ok {
        for (src, to) in apps {
          if src == installedApp { installedApp = to } else { installedModManager = to }
        }
        steps[i].note = dest.path
      }
      return ok
    }
  }

  // MARK: Helpers for the steps

  private func populated(_ sub: String) -> Bool {
    FileManager.default.fileExists(atPath: codeDir.appendingPathComponent(sub).appendingPathComponent(".git").path)
  }

  /// Runs a script in the code's folder (or `dir`), its output to the log; `parse` sees each line to show progress.
  private func sh(
    _ script: String, in dir: URL? = nil, step i: Int,
    parse: ((String, inout Step) -> Void)? = nil
  ) async -> Bool {
    let job = Job()
    self.job = job
    let status = await job.run(script: script, in: dir ?? codeDir) { line, progress in
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          self.append(line, progress: progress)
          if let parse, self.steps.indices.contains(i) { parse(line, &self.steps[i]) }
        }
      }
    }
    // let the lines still queued for the main thread land before the step is marked done or failed
    await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
    if status != 0 { append("(exit status \(status))") }
    return status == 0
  }

  /// The last line shown was a progress line: the next line takes its place.
  private var lastWasProgress = false

  /// Adds a line to the log. A progress line ("Receiving objects: 45%") replaces the one before it on screen and
  /// stays out of the log file, which gets the finished line ("...: 100%, done.") instead.
  private func append(_ line: String, progress: Bool = false) {
    if lastWasProgress, !log.isEmpty { log[log.count - 1] = line } else { log.append(line) }
    lastWasProgress = progress
    if log.count > 4000 { log.removeFirst(log.count - 3000) }
    if !progress { logHandle?.write(Data((line + "\n").utf8)) }
  }

  private func openLog() {
    let fm = FileManager.default
    try? fm.createDirectory(at: Self.logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    if !fm.fileExists(atPath: Self.logURL.path) { fm.createFile(atPath: Self.logURL.path, contents: nil) }
    logHandle = try? FileHandle(forWritingTo: Self.logURL)
    _ = try? logHandle?.seekToEnd()
    logHandle?.write(Data("\n---- \(Date()) ----\n".utf8))
  }

  /// A value from the checkout's local.mk ("KEY = value").
  private func localMkValue(_ key: String) -> String? {
    guard let text = try? String(contentsOf: codeDir.appendingPathComponent("local.mk"), encoding: .utf8) else {
      return nil
    }
    for line in text.split(separator: "\n") {
      let parts = line.split(separator: "=", maxSplits: 1)
      if parts.count == 2, parts[0].trimmingCharacters(in: CharacterSet(charactersIn: " \t:?")) == key {
        return parts[1].trimmingCharacters(in: .whitespaces)
      }
    }
    return nil
  }

  /// Sets GAME_DIR and PYTHON (and APP_ICON when lief is missing) in local.mk; other lines in it are kept.
  private func writeLocalMk(withIcon: Bool) throws {
    guard let gameDir else { return }
    let url = codeDir.appendingPathComponent("local.mk")
    var lines = ((try? String(contentsOf: url, encoding: .utf8)) ?? "")
      .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    while lines.last == "" { lines.removeLast() }
    func set(_ key: String, _ value: String) {
      let new = "\(key.padding(toLength: 8, withPad: " ", startingAt: 0)) = \(value)"
      if let n = lines.firstIndex(where: {
        $0.split(separator: "=", maxSplits: 1).first?.trimmingCharacters(in: CharacterSet(charactersIn: " \t:?"))
          == key
      }) {
        lines[n] = new
      } else {
        lines.append(new)
      }
    }
    set("GAME_DIR", gameDir.path)
    set("PYTHON", ".venv/bin/python3")
    let ico = gameDir.appendingPathComponent("FalloutNV.ico")
    if withIcon, FileManager.default.fileExists(atPath: ico.path) { set("APP_ICON", ico.path) }
    try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
  }

  private func mtime(_ path: String) -> Date? {
    (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
  }

  /// Written after `make gen` succeeds, with the game folder it read. (The translator rewrites only the files whose
  /// contents change, so the age of gen/'s files says nothing about when it last ran.)
  private var translatedStamp: URL { codeDir.appendingPathComponent("build/installer-translated.stamp") }

  /// The C in gen/ came from this game folder, by a `make gen` newer than everything the translation reads.
  private func translationIsCurrent() -> Bool {
    guard let gameDir else { return false }
    let root = codeDir.path
    guard FileManager.default.fileExists(atPath: root + "/gen/tables.c"),
      FileManager.default.fileExists(atPath: root + "/modgen/modules.c"),
      let made = mtime(translatedStamp.path),
      let stamp = try? String(contentsOf: translatedStamp, encoding: .utf8),
      stamp.trimmingCharacters(in: .newlines) == gameDir.path
    else { return false }
    var inputs = ["hooks.txt", "patches.txt", "native.txt", "funcs.txt", "extra_funcs.txt",
      "extension/hooks.txt", "extension/cmdtable_patch.txt"].map { root + "/" + $0 }
    let tools = root + "/framework/win32/tools"
    inputs += ((try? FileManager.default.contentsOfDirectory(atPath: tools)) ?? [])
      .filter { $0.hasSuffix(".py") }.map { tools + "/" + $0 }
    // the makefiles choose the translator's options (win32.mk: --discover2 for the DLLs, from Recomp-Framework c1a2e77;
    // a build before it crashed in the intro video, #15). Not local.mk: the installer writes it on every run.
    inputs += ["Makefile", "extension/fme.mk"].map { root + "/" + $0 }
    let mk = root + "/framework/win32"
    inputs += ((try? FileManager.default.contentsOfDirectory(atPath: mk)) ?? [])
      .filter { $0.hasSuffix(".mk") }.map { mk + "/" + $0 }
    inputs.append(gameDir.appendingPathComponent("FalloutNV.exe").path)
    for dll in GameReport.dlls { inputs.append(gameDir.appendingPathComponent(dll).path) }
    return inputs.allSatisfy { p in mtime(p).map { $0 <= made } ?? true }
  }

  /// How many of the translated C files have no object yet, or an older one: what `make boot` will compile.
  private func objectsToBuild() -> Int {
    let fm = FileManager.default
    var n = 0
    func count(_ rel: String) {
      let dir = codeDir.appendingPathComponent(rel)
      for f in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where f.hasSuffix(".c") {
        let src = rel + "/" + f
        let obj = "build/" + src.dropLast(2) + ".o"
        guard let s = mtime(codeDir.path + "/" + src) else { continue }
        if let o = mtime(codeDir.path + "/" + obj), o >= s { continue }
        n += 1
      }
    }
    count("gen")
    count("modgen")
    let mods = (try? fm.contentsOfDirectory(atPath: codeDir.appendingPathComponent("modgen").path)) ?? []
    for m in mods where !m.hasSuffix(".c") { count("modgen/" + m) }
    return n
  }

  static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

  // MARK: Done

  func open(_ url: URL?) {
    guard let url else { return }
    NSWorkspace.shared.open(url)
  }

  func reveal(_ url: URL?) {
    guard let url else { return }
    NSWorkspace.shared.activateFileViewerSelecting([url])
  }
}
