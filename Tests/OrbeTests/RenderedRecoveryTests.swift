import AppKit
import Network
import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe

/// 整形表示の面が、重い文書の後も使えること——応えない描画の子プロセスとメモリを使い過ぎる描画の子プロセスからの回復と、返された
/// 面に残る読み込みの取り消し。
///
/// 壊れると何が起きるか。重い文書を 1 つ開いた後、Orbe を再起動するまで、どの文書の整形表示も出ない。描画の子プロセスが
/// メモリを使い続け、Mac のほかのアプリまで動かなくなる。
@MainActor
final class RenderedRecoveryTests: OrbeTestCase {
  /// `view` の描画の子プロセスの番号。
  private func rendererID(of view: RenderedView) throws -> pid_t {
    let web = try XCTUnwrap(view.responder as? WKWebView)
    _ = try XCTUnwrap(RenderedProcess(of: web), "前提: 番号が指すのは WebKit の描画の子プロセス")
    return try XCTUnwrap(web.value(forKey: "_webProcessIdentifier") as? pid_t)
  }

  private func waitUntilEnded(
    _ renderer: pid_t, file: StaticString = #filePath, line: UInt = #line
  ) {
    pumpMain(until: { kill(renderer, 0) != 0 }, "描画の子プロセスが終わる", file: file, line: line)
  }

  /// 描き終えない文書はコード表示に替わる。整形表示に戻すと、新しい子プロセスで描き、応えない子プロセスは残さない。
  func testADocumentWhoseRendererStopsRespondingBecomesCodeAndCanBeRenderedAgain() throws {
    // 初めの 1 回を描く時間も、この上限に入る。
    let hosted = try hostRendered { RenderedView(root: $0, drawingLimit: 2) }
    let document = try hosted.show(try caseFile("a.md", "段落\n"))
    let renderer = try rendererID(of: hosted.view)
    // 途中で失敗しても、止めたまま残さない。
    addTeardownBlock { kill(renderer, SIGCONT) }
    XCTAssertEqual(kill(renderer, SIGSTOP), 0)

    document.surface.selectedRange = NSRange(location: 0, length: 0)
    document.surface.placeView.perform(#selector(NSResponder.insertText(_:)), with: "新しい")
    pumpMain(
      until: { hosted.session.form(of: document.url) == .code }, "描き終えない文書がコード表示に替わる")

    hosted.setForm(.rendered)
    XCTAssertTrue(try hosted.view.text().contains("新しい段落"))
    waitUntilEnded(renderer)
  }

  /// 見せ終えた後も、本体が隠れている間も、メモリの上限は効く。隠れている間に描画の子プロセスが終わった文書は、次に見えたときに
  /// 整形表示で出る。
  func testARendererOverTheMemoryLimitIsEndedWhileTheShownDocumentIsHidden() throws {
    // 短い文書を見せるだけでは届かない上限。
    let hosted = try hostRendered { RenderedView(root: $0, memoryLimit: 200 << 20) }
    let document = try hosted.show(try caseFile("a.md", "段落\n"))
    let renderer = try rendererID(of: hosted.view)
    hosted.tab.group.view.show(.tab, animated: false)
    XCTAssertFalse(hosted.view.isVisible, "前提: 本体が隠れている")

    let web = try XCTUnwrap(hosted.view.responder as? WKWebView)
    web.callAsyncJavaScript(
      "globalThis.kept = new Uint8Array(300 << 20).fill(1)", arguments: [:], in: nil,
      in: .defaultClient)
    waitUntilEnded(renderer)
    pumpMain(until: { hosted.pane.rendered?.isShown == false }, "文書が面を返す")

    hosted.tab.group.view.show(.editor, animated: false)
    hosted.waitShown()
    XCTAssertEqual(hosted.session.form(of: document.url), .rendered)
  }

  /// 上限の半分より多くメモリを使っている描画の子プロセスは、文書が面を返すと終わり、次の文書は新しい子プロセスで整形表示のまま出る。
  /// 残すと、次の文書の分と合わせて上限を超え、次の文書がコード表示に替わる。
  func testTheNextDocumentIsRenderedInANewProcessAfterOneUsingOverHalfTheMemoryLimit() throws {
    let hosted = try hostRendered { RenderedView(root: $0, memoryLimit: 400 << 20) }
    try hosted.show(try caseFile("a.md", "段落\n"))
    let renderer = try rendererID(of: hosted.view)
    try hosted.view.run("globalThis.kept = new Uint8Array(210 << 20).fill(1)")
    let web = try XCTUnwrap(hosted.view.responder as? WKWebView)
    let used = try XCTUnwrap(RenderedProcess(of: web)?.footprint)
    XCTAssertTrue(
      (200 << 20..<400 << 20).contains(used), "前提: 上限の半分より多く、上限は超えていない: \(used >> 20)MB")

    let next = try hosted.show(try caseFile("b.md", "次の段落\n"))
    XCTAssertEqual(hosted.session.form(of: next.url), .rendered)
    XCTAssertTrue(try hosted.view.text().contains("次の段落"))
    XCTAssertNotEqual(try rendererID(of: hosted.view), renderer)
    waitUntilEnded(renderer)
  }

  /// 読み込み中の画像は、文書が面を返した時点で取り消される。残すと、メモリの見張りが止まった後に届き、重い SVG なら止めるものが
  /// 無い。次に見せる文書の画像は取り消されない。
  func testImagesStillLoadingAreCancelledWhenTheDocumentReturnsTheView() throws {
    let server = try SilentServer()
    let hosted = try hostRendered()
    try hosted.show(try caseFile("a.md", "![届かない図](https://127.0.0.1:\(server.port)/a.png)\n"))
    pumpMain(until: { server.openConnections > 0 }, "前提: 画像を読み込んでいる")

    hosted.setForm(.code)
    pumpMain(until: { server.openConnections == 0 }, "返した文書の画像の読み込みが取り消される")

    try pngImage(side: 2).write(to: TestScratch.caseDir.appendingPathComponent("b.png"))
    try hosted.show(try caseFile("b.md", "![次の図](b.png)\n"))
    try hosted.view.wait(
      until: "return document.images[0]?.naturalWidth === 2", "次の文書の画像が出る")
  }
}

/// 127.0.0.1 の空いているポートで待ち受け、届いた接続に応えないまま、相手が閉じるまで保持する。
@MainActor
private final class SilentServer {
  private(set) var openConnections = 0
  var port: UInt16 { listener.port?.rawValue ?? 0 }
  private let listener: NWListener

  init() throws {
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    listener = try NWListener(using: parameters)
    listener.newConnectionHandler = { [weak self] connection in
      MainActor.assumeIsolated { self?.hold(connection) }
    }
    listener.start(queue: .main)
    pumpMain(until: { listener.state == .ready }, "待ち受けを始める")
  }

  private func hold(_ connection: NWConnection) {
    openConnections += 1
    connection.start(queue: .main)
    read(connection)
  }

  /// 届いたデータを読み捨て、相手が閉じたら数から外す。
  private func read(_ connection: NWConnection) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { _, _, isEnd, error in
      MainActor.assumeIsolated {
        guard isEnd || error != nil else { return self.read(connection) }
        self.openConnections -= 1
        connection.cancel()
      }
    }
  }

  deinit { listener.cancel() }
}
