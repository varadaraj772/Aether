import Foundation

enum BackendLocator {
  struct BackendPaths {
    let python: String
    let bridge: String
  }

  static func locate() -> BackendPaths? {
    let fm = FileManager.default
    let env = ProcessInfo.processInfo.environment

    if let customPython = env["AETHER_PYTHON"], fm.isExecutableFile(atPath: customPython),
       let bridge = findBridge(near: customPython) ?? findBridgePath()
    {
      return BackendPaths(python: customPython, bridge: bridge)
    }

    guard let bridge = findBridgePath() else { return nil }

    if let bundledPython = bundledPythonPath(relativeTo: bridge),
       fm.isExecutableFile(atPath: bundledPython)
    {
      return BackendPaths(python: bundledPython, bridge: bridge)
    }

    let appSupportVenv = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent(".aether/venv/bin/python3").path
    if fm.isExecutableFile(atPath: appSupportVenv) {
      return BackendPaths(python: appSupportVenv, bridge: bridge)
    }

    if let devPython = developmentPythonPath(), fm.isExecutableFile(atPath: devPython) {
      return BackendPaths(python: devPython, bridge: bridge)
    }

    let systemCandidates = [
      "/opt/homebrew/bin/python3",
      "/usr/local/bin/python3",
      "/usr/bin/python3",
    ]
    if let python = systemCandidates.first(where: { fm.isExecutableFile(atPath: $0) }) {
      return BackendPaths(python: python, bridge: bridge)
    }

    return nil
  }

  static var setupInstructions: String {
    """
    Set up the Python backend once:

    cd \(projectRoot.path)
    ./Scripts/setup-backend.sh

    Then run Aether from Xcode or set:
    AETHER_PYTHON=\(projectRoot.path)/Backend/venv/bin/python3
    """
  }

  static var isMultimodalVenvInstalled: Bool {
    let fm = FileManager.default
    if let bridge = findBridgePath(),
       let bundled = bundledPythonPath(relativeTo: bridge),
       fm.isExecutableFile(atPath: bundled)
    {
      return true
    }
    let userVenv = fm.homeDirectoryForCurrentUser.appendingPathComponent(".aether/venv/bin/python3").path
    if fm.isExecutableFile(atPath: userVenv) { return true }
    if let dev = developmentPythonPath(), fm.isExecutableFile(atPath: dev) { return true }
    return false
  }

  static func installMultimodalBackend(progress: @Sendable @escaping (String) -> Void) async throws {
    let fm = FileManager.default
    guard let bridge = findBridgePath() else {
      throw NSError(domain: "Aether", code: 1, userInfo: [NSLocalizedDescriptionKey: "Backend scripts not found in app bundle."])
    }
    let backendDir = (bridge as NSString).deletingLastPathComponent
    let reqPath = (backendDir as NSString).appendingPathComponent("requirements.txt")
    guard fm.fileExists(atPath: reqPath) else {
      throw NSError(domain: "Aether", code: 2, userInfo: [NSLocalizedDescriptionKey: "requirements.txt not found."])
    }

    let pythonCandidates = [
      "/opt/homebrew/bin/python3",
      "/usr/local/bin/python3",
      "/usr/bin/python3",
    ]
    guard let sysPython = pythonCandidates.first(where: { fm.isExecutableFile(atPath: $0) }) else {
      throw NSError(domain: "Aether", code: 3, userInfo: [NSLocalizedDescriptionKey: "Python 3.10+ is required. Install it via Homebrew (brew install python@3.12) and try again."])
    }

    let aetherDir = fm.homeDirectoryForCurrentUser.appendingPathComponent(".aether")
    try fm.createDirectory(at: aetherDir, withIntermediateDirectories: true)
    let venvDir = aetherDir.appendingPathComponent("venv")
    let venvPython = venvDir.appendingPathComponent("bin/python3").path

    if !fm.isExecutableFile(atPath: venvPython) {
      progress("Creating Python environment in ~/.aether/venv…")
      try await runShellCommand(sysPython, args: ["-m", "venv", venvDir.path])
    }

    progress("Installing dependencies (PyTorch, LanceDB, SentenceTransformers)…")
    try await runShellCommand(venvPython, args: ["-m", "pip", "install", "--upgrade", "pip"])
    try await runShellCommand(venvPython, args: ["-m", "pip", "install", "-r", reqPath])

    progress("Downloading google/embeddinggemma-2 model…")
    let preload = "from sentence_transformers import SentenceTransformer; SentenceTransformer('google/embeddinggemma-2')"
    try await runShellCommand(venvPython, args: ["-c", preload])
  }

  private static func runShellCommand(_ executable: String, args: [String]) async throws {
    try await Task.detached(priority: .userInitiated) {
      let proc = Process()
      proc.executableURL = URL(fileURLWithPath: executable)
      proc.arguments = args
      let errPipe = Pipe()
      proc.standardError = errPipe
      proc.standardOutput = FileHandle.nullDevice
      try proc.run()
      let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
      proc.waitUntilExit()
      if proc.terminationStatus != 0 {
        let msg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Command failed"
        throw NSError(domain: "Aether", code: Int(proc.terminationStatus), userInfo: [NSLocalizedDescriptionKey: String(msg.suffix(400))])
      }
    }.value
  }

  private static var projectRoot: URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
  }

  private static func findBridgePath() -> String? {
    let fm = FileManager.default
    let candidates: [String] = [
      Bundle.main.resourceURL?.appendingPathComponent("Backend/bridge.py").path,
      projectRoot.appendingPathComponent("Backend/bridge.py").path,
      Bundle.main.bundleURL
        .deletingLastPathComponent()
        .appendingPathComponent("Backend/bridge.py")
        .path,
    ].compactMap { $0 }

    return candidates.first { fm.fileExists(atPath: $0) }
  }

  private static func developmentPythonPath() -> String? {
    projectRoot.appendingPathComponent("Backend/venv/bin/python3").path
  }

  private static func bundledPythonPath(relativeTo bridge: String) -> String? {
    let backendDir = (bridge as NSString).deletingLastPathComponent
    let siblingVenv = (backendDir as NSString).appendingPathComponent("venv/bin/python3")
    if FileManager.default.isExecutableFile(atPath: siblingVenv) {
      return siblingVenv
    }

    let appDir = Bundle.main.bundleURL.deletingLastPathComponent()
    let devVenv = appDir.appendingPathComponent("Backend/venv/bin/python3").path
    return devVenv
  }

  private static func findBridge(near python: String) -> String? {
    let bin = (python as NSString).deletingLastPathComponent
    let venv = (bin as NSString).deletingLastPathComponent
    let backend = (venv as NSString).deletingLastPathComponent
    let bridge = (backend as NSString).appendingPathComponent("bridge.py")
    return FileManager.default.fileExists(atPath: bridge) ? bridge : nil
  }
}
