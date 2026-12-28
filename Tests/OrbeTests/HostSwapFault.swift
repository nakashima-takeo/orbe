import Foundation

// 端末ホストの代わりに起動し、試しの途中で不具合を起こす版。
struct HostSwapFault {
  private static let behavior = """
    import json, os, socket, stat, sys, time
    arguments = dict(zip(sys.argv[1::2], sys.argv[2::2]))
    running = os.path.dirname(sys.argv[0])
    lock = os.stat(running + "/terminal-host.lock")
    def record(content):
      with open(sys.argv[0] + ".tried", "a") as tried: print(json.dumps(content), file=tried)
    def is_taken(file):
      try: status = os.fstat(file)
      except OSError: return False
      return os.isatty(file) or stat.S_ISSOCK(status.st_mode) or os.path.samestat(status, lock)
    taken = [file for file in map(int, os.listdir("/dev/fd")) if is_taken(file)]
    if taken: record({"本物のロック・ソケット・PTY": str(taken)})
    if os.path.samefile(arguments["--state-dir"], running): record({"本物の state ディレクトリ": running})
    if "--check" not in arguments:
      if fault == "launch": sys.exit(1)
      executable = sys.argv[0] + ".hash"
      if fault == "replaced":
        os.rename(running + "/later", sys.argv[0])
        executable = running + "/later.hash"
      if fault == "replacedAfterTrial":
        # 試しの後始末が終わる前に置き換わるよう、消すのに 1 秒ほどかかるフォルダーにする。
        filled = time.monotonic() + 1
        while time.monotonic() < filled: os.mkdir(f"{arguments['--state-dir']}/{time.monotonic_ns()}")
        ended, alive = os.pipe()
        if os.fork() == 0:
          os.close(alive)
          os.read(ended, 1)
          os.rename(running + "/later", sys.argv[0])
          os._exit(0)
      listener = socket.socket(socket.AF_UNIX)
      listener.bind(arguments["--state-dir"] + "/host.sock")
      listener.listen()
      peer, _ = listener.accept()
      hash = open(executable).read() if os.path.exists(executable) else None
      greeting = json.dumps({"ghosttyCommit": commit, "executable": hash}).encode()
      peer.sendall(bytes([129]) + len(greeting).to_bytes(4, "little") + greeting)
      if fault == "greeted": time.sleep(0.1)
      else: peer.recv(1)
      sys.exit()
    handover = os.pread(int(arguments["--handover"]), 1 << 26, 0)
    length = int.from_bytes(handover[:8], "little")
    terminals = json.loads(handover[8:8 + length])["terminals"]
    screens = {t["terminal"]: t.get("screen", {}).get("encoding", "none") for t in terminals}
    record(screens)
    report = open(int(arguments["--check"]), "w", buffering=1)
    if fault == "handover": sys.exit(1)
    if fault == "orphan":
      if os.fork() == 0:
        for _ in range(1200):
          if not os.path.exists(os.path.dirname(sys.argv[0]) + "/gate"): time.sleep(0.1)
      os._exit(1)
    if fault == "unknown":
      print("begin 99", file=report)
      sys.exit(1)
    kibibytes = {"verbose": 256, "excessive": 2048}.get(fault, 0)
    print(("-" * 1023 + "\\n") * kibibytes, file=report)
    is_unreadable = kibibytes > 0 or fault == "terminal"
    for terminal in screens:
      print("begin", terminal, file=report)
      if is_unreadable and terminal == 1: continue
      print("end", terminal, file=report)
    sys.exit(is_unreadable)
    """

  let name: String
  let tried: [[String: String]]
  private let commit: String
  private let place: String

  init(_ name: String, _ commit: String, _ place: String, tried: [[String: String]]) {
    self.name = name
    self.tried = tried
    self.commit = commit
    self.place = place
  }

  func write(to file: URL) throws -> URL {
    let script = """
      #!/usr/bin/python3
      commit, fault = "\(commit)", "\(place)"
      \(Self.behavior)
      """
    try script.write(to: file, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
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
