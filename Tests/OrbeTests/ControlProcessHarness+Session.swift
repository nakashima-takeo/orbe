import Foundation

@testable import Orbe

extension ControlProcess {
  enum CodexChild {
    case newSession
    case newGroup

    fileprivate var start: String {
      switch self {
      case .newSession: #"POSIX::setsid() or die "setsid: $!";"#
      case .newGroup: #"POSIX::setpgid(0, 0) or die "setpgid: $!";"#
      }
    }
  }

  static func runDetached(
    _ executable: URL, _ args: [String], env: [String: String], stdin: String? = nil,
    cwd: String? = nil, child: CodexChild, file: StaticString = #filePath, line: UInt = #line
  ) -> Outcome {
    run(
      URL(fileURLWithPath: "/usr/bin/perl"),
      ["-MPOSIX", "-e", detach(child.start), executable.path] + args,
      env: env, stdin: stdin, cwd: cwd, file: file, line: line)
  }

  private static func detach(_ start: String) -> String {
    """
    defined(my $pid = fork) or die "fork: $!";
    if ($pid) { waitpid($pid, 0); exit($? >> 8) }
    POSIX::setsid() or die "setsid: $!";
    defined(my $child = fork) or die "fork: $!";
    if (!$child) { \(start) exec @ARGV or die "exec: $!" }
    waitpid($child, 0);
    exit($? >> 8);
    """
  }

  static func shellCommand(_ words: [String], as child: CodexChild) -> String {
    let start = child.start + #" exec @ARGV or die "exec: $!";"#
    return (["/usr/bin/perl", "-MPOSIX", "-e", start] + words).map(ShellWord.quoted)
      .joined(separator: " ")
  }
}
