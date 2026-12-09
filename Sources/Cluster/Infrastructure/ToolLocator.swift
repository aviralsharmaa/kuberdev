import Foundation

/// Resolves command-line tools for a sandbox-free macOS desktop app.
/// Finder-launched applications do not inherit the login shell's PATH, so
/// Cluster searches trusted install locations as well as its process PATH.
final class ToolLocator: @unchecked Sendable {
  private let fileManager: FileManager
  private let environment: [String: String]
  private let bundleResourcesURL: URL?
  private let homeDirectory: URL
  private let additionalSearchDirectories: [URL]
  private let lock = NSLock()
  private var cache: [String: String] = [:]

  init(
    fileManager: FileManager = .default,
    environment: [String: String] = ProcessInfo.processInfo.environment,
    bundleResourcesURL: URL? = Bundle.main.resourceURL,
    homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
    additionalSearchDirectories: [URL] = []
  ) {
    self.fileManager = fileManager
    self.environment = environment
    self.bundleResourcesURL = bundleResourcesURL
    self.homeDirectory = homeDirectory
    self.additionalSearchDirectories = additionalSearchDirectories
  }

  func locate(_ tool: String, refresh: Bool = false) -> String? {
    guard isSafeToolName(tool) else { return nil }

    lock.lock()
    if !refresh, let cached = cache[tool] {
      lock.unlock()
      return cached
    }
    lock.unlock()

    let resolved = candidates(for: tool).first { candidate in
      fileManager.isExecutableFile(atPath: candidate)
    }

    lock.lock()
    if let resolved {
      cache[tool] = resolved
    } else {
      cache.removeValue(forKey: tool)
    }
    lock.unlock()
    return resolved
  }

  func invalidate() {
    lock.lock()
    cache.removeAll()
    lock.unlock()
  }

  func executableSearchPath() -> String {
    var seen = Set<String>()
    return searchDirectories()
      .map { $0.standardized.path }
      .filter { seen.insert($0).inserted }
      .joined(separator: ":")
  }

  private func candidates(for tool: String) -> [String] {
    var paths = searchDirectories().map { $0.appendingPathComponent(tool).path }
    paths.append(contentsOf: specialCandidates(for: tool))

    var seen = Set<String>()
    return paths.filter { seen.insert(URL(fileURLWithPath: $0).standardized.path).inserted }
  }

  private func searchDirectories() -> [URL] {
    var directories: [URL] = additionalSearchDirectories

    if let bundleResourcesURL {
      directories.append(bundleResourcesURL.appendingPathComponent("bin", isDirectory: true))
    }

    directories.append(
      homeDirectory
        .appendingPathComponent("Library/Application Support/com.aviral.cluster", isDirectory: true)
        .appendingPathComponent("bin", isDirectory: true)
    )
    directories.append(homeDirectory.appendingPathComponent(".local/bin", isDirectory: true))
    directories.append(homeDirectory.appendingPathComponent("bin", isDirectory: true))

    if let path = environment["PATH"] {
      directories.append(
        contentsOf: path.split(separator: ":").map {
          URL(fileURLWithPath: String($0), isDirectory: true)
        }
      )
    }

    directories.append(
      contentsOf: [
        "/opt/homebrew/bin",
        "/usr/local/bin",
        "/opt/local/bin",
        "/usr/bin",
        "/bin",
        "/usr/sbin",
        "/sbin",
      ].map { URL(fileURLWithPath: $0, isDirectory: true) }
    )

    var seen = Set<String>()
    return directories.filter { seen.insert($0.standardized.path).inserted }
  }

  private func specialCandidates(for tool: String) -> [String] {
    switch tool {
    case "kubectl":
      return [
        "/Applications/Docker.app/Contents/Resources/bin/kubectl",
        "/Applications/OrbStack.app/Contents/Resources/bin/kubectl",
        "/Applications/Rancher Desktop.app/Contents/Resources/resources/darwin/bin/kubectl",
        homeDirectory.appendingPathComponent(".rd/bin/kubectl").path,
      ]
    case "aws":
      return [
        "/usr/local/aws-cli/aws",
        "/opt/homebrew/bin/aws",
        "/usr/local/bin/aws",
      ]
    default:
      return []
    }
  }

  private func isSafeToolName(_ tool: String) -> Bool {
    !tool.isEmpty
      && tool == URL(fileURLWithPath: tool).lastPathComponent
      && tool.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
  }
}
