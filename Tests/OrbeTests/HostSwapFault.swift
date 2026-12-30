import Foundation
import OrbeTerminalWire
import XCTest

// 端末ホストの代わりに起動し、試しの途中で、不具合を起こすか、決めた時点で待つ版。入れ替わると、本物の端末ホストになる。
struct HostSwapFault {
  // 起動の遅い言語で書くと、混んだ Mac では、続けて起動する 3 回の読み取りが、入れ替えの期限に収まりにくい。
  private static let behavior = #"""
    use strict;
    use warnings;
    use utf8;
    use Fcntl ":mode";
    use JSON::PP;
    use POSIX ();
    use Socket;
    use Time::HiRes qw(sleep);
    my %arguments = @ARGV;
    exec {$host} $host, @ARGV if $arguments{"--handover"} && !$arguments{"--check"};
    my $directory = $arguments{"--state-dir"};
    my ($running) = $0 =~ m{(.*)/};
    sub identity { join " ", @_[0, 1] }
    sub record {
      open my $tried, ">>", "$0.tried" or die;
      print $tried encode_json($_[0]), "\n";
    }
    my $lock = identity(stat "$running/terminal-host.lock");
    sub is_taken {
      my @status = POSIX::fstat($_[0]) or return 0;
      return POSIX::isatty($_[0]) || S_ISSOCK($status[2]) || identity(@status) eq $lock;
    }
    sub stay {
      for (1..1200) {
        last if -e "$running/gate" || !-d $running;
        sleep 0.1;
      }
    }
    opendir my $files, "/dev/fd" or die;
    my @taken = grep { is_taken($_) } readdir $files;
    record({"本物のロック・ソケット・PTY" => "@taken"}) if @taken;
    record({"本物の state ディレクトリ" => $running})
      if identity(stat $directory) eq identity(stat $running);
    if (!$arguments{"--check"}) {
      exit 1 if $fault eq "launch";
      my $executable = "$0.hash";
      if ($fault eq "replaced") {
        rename "$running/later", $0 or die;
        $executable = "$running/later.hash";
      }
      socket my $listener, PF_UNIX, SOCK_STREAM, 0 or die;
      bind $listener, pack_sockaddr_un("$directory/host.sock") or die;
      listen $listener, 1 or die;
      accept my $peer, $listener or die;
      if ($fault eq "silent") {
        record({"プロセス番号" => "$$"});
        stay();
      }
      my $hash;
      if ($fault ne "unnamed" && open my $saved, "<", $executable) { $hash = <$saved> }
      if ($fault eq "replacedBeforeGreeting") { rename "$running/later", $0 or die }
      my $greeting = encode_json({ghosttyCommit => $commit, executable => $hash});
      syswrite $peer, pack("CV", 129, length $greeting) . $greeting;
      if ($fault eq "greeted") { sleep 0.1 } else { sysread $peer, my $end, 1 }
      exit;
    }
    open my $handover, "<&=", $arguments{"--handover"} or die;
    seek $handover, 0, 0;
    read $handover, my $length, 8;
    read $handover, my $header, unpack("Q<", $length);
    my %screens = map { $_->{terminal} => $_->{screen}{encoding} // "none" }
      @{decode_json($header)->{terminals}};
    record(\%screens);
    open my $report, ">&=", $arguments{"--check"} or die;
    $report->autoflush;
    exit 1 if $fault eq "handover";
    stay() if $fault eq "waiting";
    if ($fault eq "orphan") {
      if (!fork) { stay() }
      exit 1;
    }
    if ($fault eq "unknown") {
      print $report "begin 99\n";
      exit 1;
    }
    my $kibibytes = {verbose => 256, excessive => 2048}->{$fault} // 0;
    print $report (("-" x 1023 . "\n") x $kibibytes);
    my $is_unreadable = $kibibytes > 0 || $fault eq "terminal"
      || ($fault eq "snapshot" && $screens{1} eq "snapshot");
    for my $terminal (keys %screens) {
      print $report "begin $terminal\n";
      print $report "end $terminal\n" if !$is_unreadable || $terminal != 1;
    }
    if ($fault eq "replacedAfterReading") { rename "$running/later", $0 or die }
    exit($is_unreadable ? 1 : 0);
    """#

  let name: String
  let tried: [[String: String]]
  private let commit: String
  private let place: String
  private let isSigned: Bool

  init(
    _ name: String, _ commit: String, _ place: String, isSigned: Bool = true,
    tried: [[String: String]]
  ) {
    self.name = name
    self.tried = tried
    self.commit = commit
    self.place = place
    self.isSigned = isSigned
  }

  func write(to file: URL) throws -> URL {
    let script = """
      #!/usr/bin/perl
      my ($commit, $fault) = ("\(commit)", "\(place)");
      my $host = "\(ControlProcess.executable("orbe-terminal-host").path)";
      \(Self.behavior)
      """
    try script.write(to: file, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    if isSigned {
      let signing = ControlProcess.run(
        URL(fileURLWithPath: "/usr/bin/codesign"), ["--force", "--sign", "-", file.path],
        env: ControlProcess.childEnv())
      XCTAssertEqual(signing.status, 0, signing.stderr)
      let hash = try XCTUnwrap(ExecutableIdentity.of(file))
      try Data(hash.utf8).write(to: file.appendingPathExtension("hash"))
    }
    return file
  }

  static func tried(by executable: URL) throws -> [[String: String]] {
    let file = executable.appendingPathExtension("tried")
    guard FileManager.default.fileExists(atPath: file.path) else { return [] }
    return try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map {
      try JSONDecoder().decode([String: String].self, from: Data($0.utf8))
    }
  }
}
