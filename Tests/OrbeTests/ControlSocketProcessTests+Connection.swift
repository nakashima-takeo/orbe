import Darwin
import Foundation
import OrbeControlClient
import OrbePaths
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension ControlSocketProcessTests {
  func withListener(
    at path: String, recordsOwner: Bool = false, expecting methods: [String?],
    _ body: () throws -> Void
  ) throws {
    let ready = TestScratch.caseDir.appendingPathComponent("ready").path
    let script = try HarnessTestSupport.makePythonScript(
      named: "listener.py",
      body: """
        import ctypes, json, os, socket, sys
        path, ready, records_owner, *expected = sys.argv[1:]
        with socket.socket(socket.AF_UNIX) as server:
            server.bind(path)
            if records_owner:
                pid = ctypes.c_int(os.getpid())
                size = ctypes.c_size_t(ctypes.sizeof(pid))
                name = b"dev.orbe.control.pid"
                record = ctypes.CDLL(None).setxattr
                assert record(path.encode(), name, ctypes.byref(pid), size, 0, 1) == 0
            server.listen()
            open(ready, "w").close()
            received = []
            for _ in expected:
                with server.accept()[0] as client:
                    line = client.makefile("rb").readline()
                    received.append(json.loads(line)["method"] if line else "")
                    if line:
                        client.sendall(b'{"result":{}}\\n')
            sys.exit(received != expected)
        """)
    unlink(ready)
    let listener = Process()
    listener.executableURL = URL(fileURLWithPath: script)
    listener.arguments = [path, ready, recordsOwner ? "1" : ""] + methods.map { $0 ?? "" }
    listener.environment = ControlProcess.childEnv()
    try listener.run()
    defer { if listener.isRunning { listener.terminate() } }
    guard
      waitUntil(ControlProcess.processTimeout, { FileManager.default.fileExists(atPath: ready) })
    else { return XCTFail("別プロセスの待受開始を確認できませんでした") }
    try body()
    guard waitUntil(ControlProcess.processTimeout, { !listener.isRunning }) else {
      return XCTFail("別プロセスの受信終了を確認できませんでした")
    }
    XCTAssertEqual(listener.terminationStatus, 0)
  }

  func testFirstConnectionSendsNoBytesToAnotherProcessBoundToTheSameAlias() throws {
    let root = TestScratch.caseDir
    let original = root.appendingPathComponent(String(repeating: "A", count: 104))
    let other = root.appendingPathComponent("B")
    for directory in [original, other] {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    let alias = root.appendingPathComponent("L")
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: original)
    @Sendable func pointAlias(to directory: URL) {
      XCTAssertEqual(unlink(alias.path), 0)
      XCTAssertEqual(symlink(directory.path, alias.path), 0)
    }

    let server = ControlServer(stateDir: alias)
    server.prepareSocket()
    defer { server.stop() }
    let path = server.socketPath
    XCTAssertEqual(path, alias.path + "/control.sock")
    let env = ["ORBE_STATE_DIR": alias.path]
    let socket = try XCTUnwrap(OrbePaths.controlSocket(env: env))
    XCTAssertEqual(socket.observe()?.identity?.owner, .process(getpid()))
    pointAlias(to: other)
    try withListener(at: path, expecting: [nil, "spawn"]) {
      pointAlias(to: original)
      let client = ControlClient(socket: socket) { destination in
        XCTAssertEqual(destination, path)
        pointAlias(to: other)
        defer { pointAlias(to: original) }
        return ControlClient.connect(to: destination)
      }
      let request = Data(#"{"method":"spawn"}"#.utf8)
      XCTAssertThrowsError(try client.exchange(request)) { error in
        XCTAssertEqual(
          (error as? ControlConnectionError)?.message, "control socket destination changed")
      }
      XCTAssertEqual(server.socketPath, path)
      pointAlias(to: other)
      let fresh = ControlClient(socket: OrbePaths.controlSocket(env: env))
      XCTAssertEqual(try fresh.exchange(request), Data(#"{"result":{}}"#.utf8))
    }
  }

  func testFirstConnectionRejectsAnotherBoundPathInTheSameProcess() throws {
    prepareControlSocket()
    let server = ControlServer(stateDir: TestScratch.caseDir)
    server.start(FakeControlTarget())
    defer { server.stop() }
    server.queue.sync {}
    let other = server.socketPath
    XCTAssertFalse(other.isEmpty)
    let socket = OrbePaths.controlSocket(env: ControlProcess.childEnv())
    let client = ControlClient(socket: socket) { _ in ControlClient.connect(to: other) }
    XCTAssertThrowsError(try client.exchange(Data("{}".utf8))) { error in
      XCTAssertEqual(
        (error as? ControlConnectionError)?.message, "control socket destination changed")
    }
  }

  func testDisconnectBeforePeerLookupIsReportedAsAClosedConnection() throws {
    let path = ControlProcess.otherSocketPath
    let listener = try bindTemporaryUnixListener(at: path)
    defer {
      Darwin.close(listener)
      unlink(path)
    }
    let socket = OrbePaths.controlSocket(env: ["ORBE_STATE_DIR": TestScratch.caseDir.path])
    let client = ControlClient(socket: socket) { destination in
      guard let descriptor = ControlClient.connect(to: destination) else { return nil }
      let peer = accept(listener, nil, nil)
      XCTAssertGreaterThanOrEqual(peer, 0)
      XCTAssertEqual(Darwin.close(peer), 0)
      return descriptor
    }
    XCTAssertThrowsError(try client.exchange(Data("{}".utf8))) { error in
      let message = (error as? ControlConnectionError)?.message ?? ""
      XCTAssertTrue(message.hasPrefix("connection closed "), message)
      XCTAssertTrue(message.contains("Orbe may have quit"), message)
      XCTAssertFalse(message.contains("destination changed"), message)
    }
  }

  func testPreparedSocketRefusesConnectionsUntilTheTargetStarts() throws {
    let server = ControlServer.shared
    XCTAssertTrue(server.socketPath.isEmpty)
    XCTAssertNil(OrbeRuntimeEnv.controlSocketPath)
    prepareControlSocket()
    let path = server.socketPath
    let identity = try XCTUnwrap(OrbePaths.SocketIdentity(at: path))
    XCTAssertEqual(OrbeRuntimeEnv.controlSocketPath, path)
    XCTAssertThrowsError(try UnixSocket.connect(to: path)) { error in
      XCTAssertEqual((error as? POSIXError)?.code, .ECONNREFUSED)
    }
    let target = FakeControlTarget()
    server.start(target)
    server.queue.sync {}
    let descriptor = try UnixSocket.connect(to: path)
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    defer { try? handle.close() }
    try handle.write(contentsOf: Data("{\"id\":1,\"method\":\"spawn\"}\n".utf8))
    XCTAssertTrue(waitUntil(ControlProcess.processTimeout) { target.spawns.count == 1 })
    XCTAssertEqual(OrbePaths.SocketIdentity(at: path), identity)
    server.stop()
    XCTAssertTrue(server.socketPath.isEmpty)
    XCTAssertNil(OrbeRuntimeEnv.controlSocketPath)
    XCTAssertFalse(FileManager.default.fileExists(atPath: path))
  }

  func testAConnectionClosesEvenWhileAProgramStartedDuringItIsRunning() throws {
    let server = start(in: TestScratch.caseDir).server
    let descriptor = try UnixSocket.connect(to: server.socketPath)
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    defer { try? handle.close() }
    XCTAssertTrue(waitUntil { server.queue.sync { !server.connections.isEmpty } })
    var program: pid_t = 0
    let arguments: [UnsafeMutablePointer<CChar>?] = [strdup("/bin/sleep"), strdup("60"), nil]
    defer { arguments.forEach { free($0) } }
    XCTAssertEqual(posix_spawn(&program, "/bin/sleep", nil, nil, arguments, environ), 0)
    defer {
      kill(program, SIGKILL)
      waitpid(program, nil, 0)
    }

    server.stop()

    var closing = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
    guard poll(&closing, 1, Int32(ControlProcess.processTimeout * 1000)) == 1 else {
      return XCTFail("起動したプログラムが接続を引き継ぎ、切れたことが相手に伝わらない")
    }
    var byte: UInt8 = 0
    XCTAssertEqual(read(descriptor, &byte, 1), 0)
  }

  func testReplacedSocketIsNeitherInheritedNorRemovedByTheOriginalOwner() throws {
    prepareControlSocket()
    let path = ControlServer.shared.socketPath
    let original = try XCTUnwrap(OrbePaths.FileID(socketAt: path))
    let replacement = ControlServer(stateDir: TestIsolation.stateDir)
    replacement.prepareSocket()
    defer { replacement.stop() }
    XCTAssertEqual(replacement.socketPath, path)
    XCTAssertNotEqual(OrbePaths.FileID(socketAt: path), original)
    XCTAssertNil(OrbeRuntimeEnv.controlSocketPath)
    var env = ["ORBE_SOCK": path, "ORBE_MCP_BIN": "/inherited/orbe-mcp"]
    OrbeRuntimeEnv.inject(into: &env, tabId: 1)
    XCTAssertNil(env["ORBE_SOCK"])
    XCTAssertNil(env["ORBE_MCP_BIN"])
    ControlServer.shared.stop()
    XCTAssertEqual(replacement.socketPath, path)
  }
}
