import Combine
import Darwin
import Foundation

struct ParsedTerminalCommand: Sendable {
  let arguments: [String]
  let shellCommand: String?
  let requiresConfirmation: Bool

  var displayCommand: String {
    if let shellCommand { return shellCommand }
    return "kubectl \(arguments.joined(separator: " "))"
  }
}

enum TerminalSessionError: LocalizedError, Sendable {
  case invalidCommand(String)
  case kubectlUnavailable
  case alreadyRunning

  var errorDescription: String? {
    switch self {
    case .invalidCommand(let message): message
    case .kubectlUnavailable: "kubectl could not be located automatically."
    case .alreadyRunning: "Stop the running command before starting another one."
    }
  }
}

struct TerminalCommandParser: Sendable {
  func parse(_ input: String) throws -> ParsedTerminalCommand {
    let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      throw TerminalSessionError.invalidCommand("Enter a command to run inside Cluster.")
    }

    let arguments = try tokenize(trimmed)
    let shorthandKubectlVerbs = Set([
      "get", "describe", "logs", "top", "api-resources", "api-versions", "explain", "auth",
      "cluster-info", "version", "apply", "create", "delete", "edit", "label", "annotate",
      "patch", "replace", "scale", "taint", "cordon", "uncordon", "drain", "rollout",
      "autoscale", "expose", "port-forward", "debug", "certificate",
    ])
    let containsShellSyntax =
      trimmed.rangeOfCharacter(
        from: CharacterSet(charactersIn: "|;&<>$`")) != nil
    let isExplicitKubectl = arguments.first == "kubectl"
    let isKubectlShorthand =
      !containsShellSyntax
      && arguments.first.map(shorthandKubectlVerbs.contains) == true
    let isKubectl = (isExplicitKubectl && !containsShellSyntax) || isKubectlShorthand

    if !isKubectl {
      let dangerousShellCommands = Set(["rm", "sudo", "shutdown", "reboot", "kill", "pkill"])
      return ParsedTerminalCommand(
        arguments: [],
        shellCommand: trimmed,
        requiresConfirmation: arguments.first.map { dangerousShellCommands.contains($0) } ?? false
      )
    }

    var kubectlArguments = arguments
    if kubectlArguments.first == "kubectl" { kubectlArguments.removeFirst() }
    let mutating = Set([
      "apply", "create", "delete", "edit", "label", "annotate", "patch", "replace", "scale",
      "set", "taint", "cordon", "uncordon", "drain", "rollout", "autoscale", "expose", "run",
      "exec", "cp", "attach", "port-forward", "debug", "config", "certificate",
    ])
    let verb = primaryVerb(in: kubectlArguments)
    return ParsedTerminalCommand(
      arguments: kubectlArguments,
      shellCommand: nil,
      requiresConfirmation: verb.map { mutating.contains($0) } ?? true
    )
  }

  private func primaryVerb(in arguments: [String]) -> String? {
    let flagsWithSeparateValue = Set([
      "-n", "--namespace", "--context", "--kubeconfig", "--cluster", "--user", "--server",
      "--token", "--request-timeout", "--as", "--as-group", "--cache-dir",
      "--certificate-authority", "--client-certificate", "--client-key", "--tls-server-name",
    ])
    var index = 0
    while index < arguments.count {
      let token = arguments[index]
      if token == "--" {
        return arguments.indices.contains(index + 1) ? arguments[index + 1].lowercased() : nil
      }
      if token.hasPrefix("-") {
        index += flagsWithSeparateValue.contains(token) && !token.contains("=") ? 2 : 1
      } else {
        return token.lowercased()
      }
    }
    return nil
  }

  private func tokenize(_ input: String) throws -> [String] {
    var tokens: [String] = []
    var current = ""
    var quote: Character?
    var escaped = false
    for character in input {
      if escaped {
        current.append(character)
        escaped = false
      } else if character == "\\" {
        escaped = true
      } else if let activeQuote = quote {
        if character == activeQuote { quote = nil } else { current.append(character) }
      } else if character == "\"" || character == "'" {
        quote = character
      } else if character.isWhitespace {
        if !current.isEmpty {
          tokens.append(current)
          current = ""
        }
      } else {
        current.append(character)
      }
    }
    guard quote == nil, !escaped else {
      throw TerminalSessionError.invalidCommand(
        "The command contains an unfinished quote or escape.")
    }
    if !current.isEmpty { tokens.append(current) }
    return tokens
  }
}

@MainActor
final class EmbeddedTerminalSession: ObservableObject {
  @Published private(set) var output = "Cluster terminal ready. Commands run locally on this Mac.\n"
  @Published private(set) var isRunning = false

  private let locator = ToolLocator()
  private var process: Process?
  private var outputPipe: Pipe?
  private var errorPipe: Pipe?

  func run(context: String, command: ParsedTerminalCommand) throws {
    guard !isRunning else { throw TerminalSessionError.alreadyRunning }

    let process = Process()
    if let shellCommand = command.shellCommand {
      let isSudo = shellCommand == "sudo" || shellCommand.hasPrefix("sudo ")
      let commandBody =
        isSudo
        ? String(shellCommand.dropFirst("sudo".count)).trimmingCharacters(in: .whitespaces)
        : shellCommand
      let kubectlFunction: String
      if let kubectl = locator.locate("kubectl", refresh: true) {
        kubectlFunction =
          "function kubectl { command \(shellQuote(kubectl)) --context \(shellQuote(context)) \"$@\"; }; "
      } else {
        kubectlFunction = ""
      }
      let shellScript =
        "export PATH=\(shellQuote(locator.executableSearchPath())); export CLUSTER_CONTEXT=\(shellQuote(context)); \(kubectlFunction)\(commandBody)"
      if isSudo {
        guard !commandBody.isEmpty else {
          throw TerminalSessionError.invalidCommand("Enter a command after sudo.")
        }
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = [
          "-e",
          "do shell script \"\(appleScriptEscape(shellScript))\" with administrator privileges",
        ]
      } else {
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", shellScript]
      }
    } else {
      guard let kubectl = locator.locate("kubectl", refresh: true) else {
        throw TerminalSessionError.kubectlUnavailable
      }
      process.executableURL = URL(fileURLWithPath: kubectl)
      process.arguments = ["--context", context] + command.arguments
    }

    var environment = ProcessInfo.processInfo.environment
    environment["PATH"] = locator.executableSearchPath()
    environment["CLICOLOR"] = "0"
    environment["NO_COLOR"] = "1"
    environment["TERM"] = "dumb"
    process.environment = environment
    process.standardInput = FileHandle.nullDevice

    let outputPipe = Pipe()
    let errorPipe = Pipe()
    process.standardOutput = outputPipe
    process.standardError = errorPipe
    installReader(outputPipe.fileHandleForReading)
    installReader(errorPipe.fileHandleForReading)

    append("\n$ \(command.displayCommand)\n")
    self.process = process
    self.outputPipe = outputPipe
    self.errorPipe = errorPipe
    isRunning = true

    process.terminationHandler = { [weak self] completed in
      let status = completed.terminationStatus
      Task { @MainActor in
        self?.finish(status: status)
      }
    }

    do {
      try process.run()
    } catch {
      finish(status: -1)
      throw error
    }
  }

  func stop() {
    guard let process, process.isRunning else { return }
    append("\n[stopping command]\n")
    process.terminate()
    let pid = process.processIdentifier
    Task {
      try? await Task.sleep(for: .milliseconds(350))
      if process.isRunning { Darwin.kill(pid, SIGKILL) }
    }
  }

  func clear() {
    output = ""
  }

  private func installReader(_ handle: FileHandle) {
    handle.readabilityHandler = { [weak self] readable in
      let data = readable.availableData
      guard !data.isEmpty else { return }
      let text = String(decoding: data, as: UTF8.self)
      Task { @MainActor in self?.append(text) }
    }
  }

  private func append(_ text: String) {
    output.append(text)
    if output.count > 400_000 { output.removeFirst(output.count - 400_000) }
  }

  private func finish(status: Int32) {
    outputPipe?.fileHandleForReading.readabilityHandler = nil
    errorPipe?.fileHandleForReading.readabilityHandler = nil
    append("\n[command exited with status \(status)]\n")
    isRunning = false
    process = nil
    outputPipe = nil
    errorPipe = nil
  }

  private func appleScriptEscape(_ value: String) -> String {
    value
      .replacingOccurrences(of: "\\", with: "\\\\")
      .replacingOccurrences(of: "\"", with: "\\\"")
      .replacingOccurrences(of: "\n", with: "; ")
  }

  private func shellQuote(_ value: String) -> String {
    "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
  }
}
