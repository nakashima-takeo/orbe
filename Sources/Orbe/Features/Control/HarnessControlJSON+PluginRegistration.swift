import Foundation
import OrbeSessionLog

extension HarnessControlJSON {
  static func pluginRegistration(_ report: HarnessPluginRegistrationReport) -> [String: Any] {
    [
      "ok": report.failed.isEmpty,
      "registered": report.registered.map {
        ["plugin": $0.id, "registration": registration($0, lastCheck: nil)] as [String: Any]
      },
      "failed": report.failed.map { ["plugin": $0.name, "reason": $0.error.message(.en)] },
    ]
  }

  static func pluginSelection(_ choices: [HarnessMarketplaceChoice]) -> [String: Any] {
    let plugins = choices.map { choice in
      var json: [String: Any] = ["name": choice.name, "selectable": choice.obstacle == nil]
      json["description"] = choice.description
      json["reason"] = choice.obstacle?.message(.en)
      return json
    }
    return ["ok": false, "selectionRequired": ["plugins": plugins]]
  }

  static func registration(
    _ plugin: HarnessRegisteredPlugin, lastCheck: HarnessPluginCoordinator.Check?
  ) -> [String: Any] {
    let registeredAt = SessionEvent.iso8601(plugin.registeredAt)
    switch plugin.source {
    case .local(let path): return ["kind": "local", "path": path, "registeredAt": registeredAt]
    case .gitHub(let gitHub):
      var json: [String: Any] = [
        "kind": "github", "repository": gitHub.remote.displayName, "url": gitHub.remote.url,
        "commit": gitHub.commit, "autoUpdate": gitHub.autoUpdate, "registeredAt": registeredAt,
        "updatedAt": SessionEvent.iso8601(plugin.updatedAt),
      ]
      json["ref"] = gitHub.ref?.text
      json["subpath"] = gitHub.subpath
      json["marketplacePlugin"] = gitHub.marketplacePlugin
      json["lastCheck"] = lastCheck.map { check -> [String: Any] in
        var json: [String: Any] = ["at": SessionEvent.iso8601(check.at)]
        json["error"] = check.error?.message(.en)
        return json
      }
      return json
    }
  }
}
