import Foundation

@testable import Orbe

extension HarnessAdapterTestSupport {
  static func useShellPath(_ path: String) {
    AppStatePersistence.update { $0.cachedShellPath = path }
    ShellPATH.shared = ShellPATH(probe: { path })
    _ = ShellPATH.shared.value()
  }

  enum RegistryDistribution {
    case binary(script: String)
    case npx(package: String)
  }

  static func makeRegistryTransport(
    _ distributions: [HarnessAgentKind: RegistryDistribution],
    version: String = "1.0.0",
    beforeDownload: @escaping @Sendable () async throws -> Void = {}
  ) throws -> StubHarnessAdapterHTTPTransport {
    var archives: [String: Data] = [:]
    var agents: [[String: Any]] = []
    for (kind, distribution) in distributions {
      let id = kind.registryId
      let json: [String: Any]
      switch distribution {
      case .binary(let script):
        let archive = HarnessAdapterTarGzBuilder.buildTarGz([
          HarnessAdapterTarGzBuilder.file("bin/\(id)", content: Data(script.utf8), mode: 0o755)
        ])
        let url = "https://cdn.example.com/\(id).tar.gz"
        archives[url] = archive
        json = [
          "binary": [
            HarnessAdapterPersistence.supportedPlatform: [
              "archive": url, "sha256": sha256Hex(archive), "cmd": "bin/\(id)",
            ]
          ]
        ]
      case .npx(let package):
        json = ["npx": ["package": package]]
      }
      agents.append(["id": id, "name": id, "version": version, "distribution": json])
    }
    let registry = try JSONSerialization.data(withJSONObject: ["version": "1", "agents": agents])
    return StubHarnessAdapterHTTPTransport(
      fetch: { _, _ in registry },
      download: { [archives] url, destination, _, _ in
        try await beforeDownload()
        guard let archive = archives[url.absoluteString] else {
          throw HarnessAdapterError.httpError(statusCode: 404)
        }
        try archive.write(to: destination)
        return Int64(archive.count)
      })
  }
}
