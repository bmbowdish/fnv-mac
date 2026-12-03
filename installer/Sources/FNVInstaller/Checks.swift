// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Braden Bowdish
// What the build needs from the Mac, and what it needs from the game's folder.
import Foundation

struct Requirement: Identifiable {
  enum State { case ok, warning, missing }
  let id: String
  let title: String
  let detail: String
  let state: State
}

enum Requirements {
  /// The Xcode command line tools (clang, make, git, swift): xcode-select points at them and clang runs.
  static var hasCommandLineTools: Bool {
    Shell.capture(["xcode-select", "-p"]).status == 0
      && Shell.capture(["xcrun", "--find", "clang"]).status == 0
  }

  /// The Python the build's environment is made from: Homebrew's when there is one, else the command line tools'.
  static var python: (path: String, version: String)? {
    for path in ["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"]
    where FileManager.default.isExecutableFile(atPath: path) {
      let r = Shell.capture([path, "-c", "import sys; print('%d.%d' % sys.version_info[:2])"])
      if r.status == 0 { return (path, r.output.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }
    return nil
  }

  static func freeSpace(at url: URL) -> Int64? {
    var dir = url
    while !FileManager.default.fileExists(atPath: dir.path), dir.path != "/" { dir.deleteLastPathComponent() }
    let v = try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
    return v?.volumeAvailableCapacityForImportantUsage
  }

  /// The build needs about 2.5 GB (the translated C, its objects, the app) and the download about 1 GB more.
  static let neededBytes: Int64 = 4_000_000_000

  static func check(codeDir: URL) -> [Requirement] {
    var out: [Requirement] = []
    var sys = utsname()
    uname(&sys)
    let machine = withUnsafeBytes(of: &sys.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    out.append(
      machine == "arm64"
        ? Requirement(id: "mac", title: "A Mac with an Apple chip", detail: "Yours has one.", state: .ok)
        : Requirement(
          id: "mac", title: "A Mac with an Apple chip", detail: "Sorry: this only works on Macs with an Apple chip (M1 or newer).",
          state: .missing))

    let v = ProcessInfo.processInfo.operatingSystemVersion
    out.append(
      Requirement(
        id: "os", title: "macOS 14 Sonoma or newer",
        detail: v.majorVersion >= 14
          ? "You have macOS \(v.majorVersion)." : "You have macOS \(v.majorVersion). Update it in System Settings, General, Software Update.",
        state: v.majorVersion >= 14 ? .ok : .missing))

    out.append(
      hasCommandLineTools
        ? Requirement(
          id: "clt", title: "Apple's developer tools", detail: "Installed. Your Mac uses these to build the game.", state: .ok)
        : Requirement(
          id: "clt", title: "Apple's developer tools",
          detail: "Free from Apple. Your Mac uses them to build the game.", state: .missing))

    if let free = freeSpace(at: codeDir) {
      let gb = Double(free) / 1e9
      out.append(
        Requirement(
          id: "disk", title: "Storage space",
          detail: free >= neededBytes
            ? String(format: "%.0f GB free. Enough.", gb)
            : String(format: "Only %.1f GB free. It needs about 4 GB: delete some things first.", gb),
          state: free >= neededBytes ? .ok : .warning))
    }
    return out
  }
}

/// What a game folder holds, and whether the build can use it.
struct GameReport {
  var exeVersion: String?
  var missing: [String] = []
  /// The executable is wrapped by Steam's DRM (SteamStub): its code is encrypted, and the translator can't use it.
  var steam = false

  static let wantedVersion = "1.4.0.525"
  /// The DLLs the build translates along with the game (the Makefile's MODULES).
  static let dlls = ["libvorbis.dll", "libvorbisfile.dll", "binkw32.dll"]

  var usable: Bool { missing.isEmpty && exeVersion == Self.wantedVersion && !steam }

  static func inspect(_ dir: URL) -> GameReport {
    var r = GameReport()
    let fm = FileManager.default
    let exe = dir.appendingPathComponent("FalloutNV.exe")
    if fm.fileExists(atPath: exe.path) {
      r.exeVersion = peFileVersion(exe) ?? "unknown"
      r.steam = peSectionNames(exe).contains(".bind")
    } else {
      r.missing.append("FalloutNV.exe")
    }
    var isDir: ObjCBool = false
    if !(fm.fileExists(atPath: dir.appendingPathComponent("Data").path, isDirectory: &isDir) && isDir.boolValue) {
      r.missing.append("Data")
    }
    for dll in dlls where !fm.fileExists(atPath: dir.appendingPathComponent(dll).path) { r.missing.append(dll) }
    return r
  }

  /// The names of a Windows executable's sections, from its section table. SteamStub adds one called .bind.
  static func peSectionNames(_ url: URL) -> [String] {
    guard let data = try? Data(contentsOf: url, options: .alwaysMapped), data.count >= 0x40 else { return [] }
    func u16(_ at: Int) -> Int { Int(data[data.startIndex + at]) | Int(data[data.startIndex + at + 1]) << 8 }
    let pe = u16(0x3C) | u16(0x3E) << 16
    guard pe + 24 <= data.count, data[(data.startIndex + pe)..<(data.startIndex + pe + 4)] == Data("PE\0\0".utf8)
    else { return [] }
    let count = u16(pe + 6), table = pe + 24 + u16(pe + 20)
    guard table + count * 40 <= data.count else { return [] }
    return (0..<count).map { n in
      let name = data[(data.startIndex + table + n * 40)..<(data.startIndex + table + n * 40 + 8)]
      return String(decoding: name.prefix { $0 != 0 }, as: UTF8.self)
    }
  }

  /// The file version in a Windows executable's version resource: the VS_FIXEDFILEINFO block, found by its signature.
  static func peFileVersion(_ url: URL) -> String? {
    guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
    let sig: [UInt8] = [0xBD, 0x04, 0xEF, 0xFE]
    guard let r = data.firstRange(of: Data(sig)), r.lowerBound + 16 <= data.count else { return nil }
    func u32(_ at: Int) -> UInt32 {
      data[at..<at + 4].enumerated().reduce(0) { $0 | UInt32($1.element) << (8 * UInt32($1.offset)) }
    }
    let ms = u32(r.lowerBound + 8), ls = u32(r.lowerBound + 12)
    return "\(ms >> 16).\(ms & 0xFFFF).\(ls >> 16).\(ls & 0xFFFF)"
  }
}

/// A folder holding the port's code: its Makefile beside game.c and launcher.m.
func isCheckout(_ dir: URL) -> Bool {
  ["Makefile", "game.c", "launcher.m"].allSatisfy {
    FileManager.default.fileExists(atPath: dir.appendingPathComponent($0).path)
  }
}

/// The checkout this app sits in (built with installer/build.sh, the app is in installer/build/), if it is in one.
func enclosingCheckout() -> URL? {
  var dir = Bundle.main.bundleURL.deletingLastPathComponent()
  while dir.path != "/" {
    if isCheckout(dir) { return dir }
    dir.deleteLastPathComponent()
  }
  return nil
}
