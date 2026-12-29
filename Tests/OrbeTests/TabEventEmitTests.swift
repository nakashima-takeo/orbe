import XCTest

@testable import Orbe

final class TabEventEmitTests: OrbeTestCase {
  private var wire: ControlWire?

  override func tearDown() {
    wire?.teardown()
    wire = nil
    super.tearDown()
  }

  func armWait(id: Int, kind: String, tabId: Int) -> ControlWire {
    armWait(id: id, kinds: [kind], tabId: tabId)
  }

  func armWait(id: Int, kinds: [String], tabId: Int?) -> ControlWire {
    let w = wire ?? ControlWire(target: nil)
    wire = w
    var params: [String: Any] = ["kinds": kinds]
    if let tabId { params["tabId"] = tabId }
    w.send(["jsonrpc": "2.0", "id": id, "method": "wait_for_event", "params": params])
    w.barrier()
    return w
  }

  func event(_ response: [String: Any]?) -> [String: Any]? {
    (response?["result"] as? [String: Any])?["event"] as? [String: Any]
  }

  func testTitleChangeEmitsTitleOnlyOnRealChange() throws {
    let wc = try makeBackgroundController()
    let tab = try XCTUnwrap(wc.workspaces[1].tabs.first)
    let w = armWait(id: 1, kind: "title", tabId: tab.id)

    tab.surface!.title = "vim"

    let first = try XCTUnwrap(event(w.nextResponse()))
    XCTAssertEqual(first["kind"] as? String, "title")
    XCTAssertEqual(first["tabId"] as? Int, tab.id)
    XCTAssertEqual(first["value"] as? String, "vim")

    _ = armWait(id: 2, kind: "title", tabId: tab.id)
    tab.surface!.title = "vim"
    w.barrier()

    tab.surface!.title = "zsh"
    XCTAssertEqual(event(w.nextResponse())?["value"] as? String, "zsh", "実変化では張った待機が起きる")
  }

  func testPwdChangeEmitsPwdOnlyOnRealChange() throws {
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    let w = armWait(id: 1, kind: "pwd", tabId: tab.id)

    tab.surface!.currentPwd = "/work"

    let first = try XCTUnwrap(event(w.nextResponse()))
    XCTAssertEqual(first["kind"] as? String, "pwd")
    XCTAssertEqual(first["tabId"] as? Int, tab.id)
    XCTAssertEqual(first["value"] as? String, "/work")

    _ = armWait(id: 2, kind: "pwd", tabId: tab.id)
    tab.surface!.currentPwd = "/work"
    w.barrier()

    tab.surface!.currentPwd = "/work/api"
    XCTAssertEqual(
      event(w.nextResponse())?["value"] as? String, "/work/api", "実変化では張った待機が起きる")
  }

  func testTabDeallocationEmitsTabClosed() throws {
    var tab: WorkspaceTab? = WorkspaceTab.alone(cwd: "/tmp")
    let id = try XCTUnwrap(tab?.id)
    let w = armWait(id: 1, kind: "tab_closed", tabId: id)

    tab = nil

    let closed = try XCTUnwrap(event(w.nextResponse()))
    XCTAssertEqual(closed["kind"] as? String, "tab_closed")
    XCTAssertEqual(closed["tabId"] as? Int, id)
  }
}
