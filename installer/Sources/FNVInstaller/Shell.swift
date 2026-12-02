// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Braden Bowdish
// Running the build's commands: output line by line, and stopping a command with everything it started.
import Foundation

enum Shell {
  /// An app opened from the Finder gets a short PATH; Homebrew's folders are added so its git and Python are found.
  static var environment: [String: String] {
    var env = ProcessInfo.processInfo.environment
    let extra = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
    let have = (env["PATH"] ?? "").split(separator: ":").map(String.init)
    env["PATH"] = (have + extra.filter { !have.contains($0) }).joined(separator: ":")
    env["PIP_DISABLE_PIP_VERSION_CHECK"] = "1"
    env["GIT_TERMINAL_PROMPT"] = "0"
    return env
  }

  /// Runs a command and returns its exit status and output (for quick checks, not the build).
  @discardableResult
  static func capture(_ args: [String], in dir: URL? = nil) -> (status: Int32, output: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    p.arguments = args
    p.environment = environment
    if let dir { p.currentDirectoryURL = dir }
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    do { try p.run() } catch { return (-1, error.localizedDescription) }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(decoding: data, as: UTF8.self))
  }
}

/// One running command of the build. Output comes back a line at a time; `stop()` ends it and what it started.
final class Job: @unchecked Sendable {
  private let process = Process()
  private var buffer = Data()
  private let lock = NSLock()
  private(set) var stopped = false

  /// Runs `script` with bash in `dir`. `onLine` is called on a background queue.
  func run(script: String, in dir: URL, onLine: @escaping @Sendable (String) -> Void) async -> Int32 {
    process.executableURL = URL(fileURLWithPath: "/bin/bash")
    process.arguments = ["-c", script]
    process.currentDirectoryURL = dir
    process.environment = Shell.environment
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    process.standardInput = FileHandle.nullDevice
    pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
      let d = h.availableData
      guard let self else { return }
      if d.isEmpty { h.readabilityHandler = nil; self.flush(onLine, all: true); return }
      self.lock.lock(); self.buffer.append(d); self.lock.unlock()
      self.flush(onLine, all: false)
    }
    return await withCheckedContinuation { cont in
      process.terminationHandler = { p in
        // the rest of the output, if the pipe's handler hasn't had it yet
        let rest = pipe.fileHandleForReading.readDataToEndOfFile()
        pipe.fileHandleForReading.readabilityHandler = nil
        self.lock.lock(); self.buffer.append(rest); self.lock.unlock()
        self.flush(onLine, all: true)
        cont.resume(returning: p.terminationStatus)
      }
      do { try process.run() } catch {
        onLine("could not start bash: \(error.localizedDescription)")
        cont.resume(returning: -1)
      }
    }
  }

  /// Lines end at \n or \r (git and pip redraw their progress with \r).
  private func flush(_ onLine: (String) -> Void, all: Bool) {
    lock.lock()
    var lines: [String] = []
    while let i = buffer.firstIndex(where: { $0 == 10 || $0 == 13 }) {
      lines.append(String(decoding: buffer[buffer.startIndex..<i], as: UTF8.self))
      buffer.removeSubrange(buffer.startIndex...i)
    }
    if all, !buffer.isEmpty {
      lines.append(String(decoding: buffer, as: UTF8.self))
      buffer.removeAll()
    }
    lock.unlock()
    for l in lines where !l.isEmpty { onLine(l) }
  }

  /// Ends the command and every process under it (make's compilers, pip, git).
  func stop() {
    stopped = true
    guard process.isRunning else { return }
    var pids: [Int32] = []
    var queue = [process.processIdentifier]
    while let pid = queue.popLast() {
      pids.append(pid)
      let out = Shell.capture(["pgrep", "-P", String(pid)]).output
      queue += out.split(separator: "\n").compactMap { Int32($0) }
    }
    for pid in pids.reversed() { kill(pid, SIGTERM) }
  }
}
