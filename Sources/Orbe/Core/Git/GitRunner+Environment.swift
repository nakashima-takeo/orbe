import Foundation

extension GitRunner {
  private static let refusal = "/usr/bin/false"

  static func environment() -> [String: String] {
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = ShellPATH.shared.value()
    env["GIT_TERMINAL_PROMPT"] = "0"
    env["GIT_EDITOR"] = Self.refusal
    env["GIT_SEQUENCE_EDITOR"] = Self.refusal
    env["GIT_MERGE_AUTOEDIT"] = "no"
    if env["SSH_ASKPASS"]?.isEmpty ?? true { env["SSH_ASKPASS"] = Self.refusal }
    env["SSH_ASKPASS_REQUIRE"] = "force"
    for key in [
      "GIT_LITERAL_PATHSPECS", "GIT_GLOB_PATHSPECS", "GIT_NOGLOB_PATHSPECS", "GIT_ICASE_PATHSPECS",
    ] {
      env.removeValue(forKey: key)
    }
    return env
  }

  static let patchEnvironment = ["GIT_DIFF_OPTS": ""]

  static let unattendedEnvironment = [
    "SSH_ASKPASS": refusal, "GIT_ASKPASS": refusal, "GCM_INTERACTIVE": "never",
  ]
}
