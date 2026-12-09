import Darwin
import Foundation

struct CommandResult: Sendable {
  let stdout: Data
  let stderr: String
  let exitCode: Int32

  var stdoutString: String {
    String(decoding: stdout, as: UTF8.self)
  }
}

enum CommandRunnerError: LocalizedError, Sendable {
  case launchFailed(tool: String, reason: String)
  case failed(tool: String, exitCode: Int32, message: String)
  case timedOut(tool: String, seconds: TimeInterval)
  case outputTooLarge(tool: String)

  var errorDescription: String? {
    switch self {
    case .launchFailed(let tool, let reason):
      "Could not launch \(tool): \(reason)"
    case .failed(let tool, let exitCode, let message):
      "\(tool) exited with status \(exitCode): \(message)"
    case .timedOut(let tool, let seconds):
      "\(tool) did not finish within \(Int(seconds)) seconds."
    case .outputTooLarge(let tool):
      "\(tool) returned more data than Cluster can safely display."
    }
  }
}

final class ProcessRunner: @unchecked Sendable {
  private let fileManager = FileManager.default
  private let maximumOutputBytes = 32 * 1_024 * 1_024
  private let toolLocator: ToolLocator

  init(toolLocator: ToolLocator = ToolLocator()) {
    self.toolLocator = toolLocator
  }

  func executablePath(for tool: String, refresh: Bool = false) -> String? {
    toolLocator.locate(tool, refresh: refresh)
  }

  func run(
    tool: String,
    arguments: [String],
    timeout: TimeInterval = 30
  ) async throws -> CommandResult {
    try await Task.detached(priority: .userInitiated) { [self] in
      try runSynchronously(tool: tool, arguments: arguments, timeout: timeout)
    }.value
  }

  private func runSynchronously(
    tool: String,
    arguments: [String],
    timeout: TimeInterval
  ) throws -> CommandResult {
    let temporaryDirectory = fileManager.temporaryDirectory
      .appendingPathComponent("cluster-command-\(UUID().uuidString)", isDirectory: true)
    try fileManager.createDirectory(
      at: temporaryDirectory,
      withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700]
    )
    defer { try? fileManager.removeItem(at: temporaryDirectory) }

    let stdoutURL = temporaryDirectory.appendingPathComponent("stdout")
    let stderrURL = temporaryDirectory.appendingPathComponent("stderr")
    fileManager.createFile(
      atPath: stdoutURL.path,
      contents: nil,
      attributes: [.posixPermissions: 0o600]
    )
    fileManager.createFile(
      atPath: stderrURL.path,
      contents: nil,
      attributes: [.posixPermissions: 0o600]
    )

    let stdoutHandle = try FileHandle(forWritingTo: stdoutURL)
    let stderrHandle = try FileHandle(forWritingTo: stderrURL)
    defer {
      try? stdoutHandle.close()
      try? stderrHandle.close()
    }

    guard let executablePath = toolLocator.locate(tool) else {
      throw CommandRunnerError.launchFailed(
        tool: tool,
        reason: "Cluster searched standard macOS, Homebrew, Docker, and app-managed locations."
      )
    }

    let process = Process()
    process.executableURL = URL(fileURLWithPath: executablePath)
    process.arguments = arguments
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = stdoutHandle
    process.standardError = stderrHandle
    var environment = ProcessInfo.processInfo.environment
    environment["PATH"] = toolLocator.executableSearchPath()
    environment["CLICOLOR"] = "0"
    environment["NO_COLOR"] = "1"
    process.environment = environment

    do {
      try process.run()
    } catch {
      throw CommandRunnerError.launchFailed(tool: tool, reason: error.localizedDescription)
    }

    let deadline = Date().addingTimeInterval(timeout)
    while process.isRunning && Date() < deadline {
      Thread.sleep(forTimeInterval: 0.05)
    }

    if process.isRunning {
      process.terminate()
      Thread.sleep(forTimeInterval: 0.2)
      if process.isRunning {
        Darwin.kill(process.processIdentifier, SIGKILL)
      }
      process.waitUntilExit()
      throw CommandRunnerError.timedOut(tool: tool, seconds: timeout)
    }

    process.waitUntilExit()
    try stdoutHandle.synchronize()
    try stderrHandle.synchronize()

    let stdout = try Data(contentsOf: stdoutURL, options: .mappedIfSafe)
    let stderrData = try Data(contentsOf: stderrURL, options: .mappedIfSafe)
    guard stdout.count <= maximumOutputBytes, stderrData.count <= maximumOutputBytes else {
      throw CommandRunnerError.outputTooLarge(tool: tool)
    }

    let stderr = String(decoding: stderrData, as: UTF8.self)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let result = CommandResult(
      stdout: stdout,
      stderr: stderr,
      exitCode: process.terminationStatus
    )
    guard result.exitCode == 0 else {
      let message = stderr.isEmpty ? "No diagnostic output." : String(stderr.prefix(4_096))
      throw CommandRunnerError.failed(
        tool: tool,
        exitCode: result.exitCode,
        message: message
      )
    }
    return result
  }
}
