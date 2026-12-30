import OrbeEditorCore
import XCTest

@testable import Orbe

extension WorkspacePersistenceTests {
  func testGroupStateWritesTheRootAndTheEditor() throws {
    let enc = JSONEncoder()
    enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    let opened = try enc.encode(
      GroupState(
        root: "/w",
        editor: EditorState(documents: .init(open: ["/w/a.swift", "/w/b.md"], active: "/w/b.md"))))
    XCTAssertEqual(
      String(data: opened, encoding: .utf8),
      #"{"editor":{"active":"/w/b.md","open":["/w/a.swift","/w/b.md"]},"root":"/w"}"#)
  }

  func testUnreadableEditorDropsOnlyThatGroup() throws {
    let json = """
      {"version":\(WorkspacePersistence.version),"activeWorkspace":0,"workspaces":[\
      {"name":"w","rootPath":"/","activeTab":0,"tabs":[{"kind":"terminal","cwd":"/a"}],"groups":[\
      {"root":"/a","editor":"garbage"},\
      {"root":"/b","editor":{"open":["/b/x"]}},\
      {"root":"/c","editor":{"open":[],"active":""}},\
      {"root":"/d","editor":{"open":["/d/x"],"active":"/d/x"}},\
      {"root":"/e","editor":{"open":["/e/x"],"active":"/e/x","preview":7}},\
      {"root":"/f","editor":{"open":["/f/x","/f/y"],"active":"/f/x","preview":"/f/y"}},\
      {"root":"/g","faces":{"editorRatio":0.5,"focus":"editor"}},\
      {"root":"/h","faces":{"editorRatio":1,"focus":"editor"},"editor":{"open":["/h/x"],"active":"/h/x"}}]}]}
      """
    try Data(json.utf8).write(to: workspacesFile())
    let loaded = try XCTUnwrap(WorkspacePersistence.load())
    let groups = loaded.workspaces[0].groups
    XCTAssertEqual(
      groups.map(\.root), ["/d", "/e", "/f", "/h"],
      "型違い・active 欠落・空の列・エディターの状態の無い要素は落ちる")
    XCTAssertEqual(groups[0].editor, EditorState(documents: .init(open: ["/d/x"], active: "/d/x")))
    XCTAssertEqual(
      groups[1].editor, EditorState(documents: .init(open: ["/e/x"], active: "/e/x")),
      "読めない仮の文書は仮無し（列とアクティブは残る）")
    XCTAssertEqual(
      groups[3].editor, EditorState(documents: .init(open: ["/h/x"], active: "/h/x")),
      "知らないキーは読み飛ばす")
    XCTAssertEqual(
      groups[2].editor,
      EditorState(documents: .init(open: ["/f/x", "/f/y"], active: "/f/x", preview: "/f/y")))
  }

  func testEveryCodingKeyRoundTrips() throws {
    let terminalTab = TabState.terminal(
      cwd: "/w", agent: AgentSession(command: "claude", sessionId: "s-1"), openedByJob: true,
      explicitTitle: "t", id: 1)
    let harnessTab = TabState.harness(
      cwd: "/w", conversationId: UUID(), explicitTitle: "h", id: 2)
    let terminalData = try JSONEncoder().encode(terminalTab)
    let harnessData = try JSONEncoder().encode(harnessTab)
    let terminalObject = try XCTUnwrap(
      JSONSerialization.jsonObject(with: terminalData) as? [String: Any])
    let harnessObject = try XCTUnwrap(
      JSONSerialization.jsonObject(with: harnessData) as? [String: Any])
    XCTAssertNil(terminalObject[TabState.CodingKeys.conversationId.rawValue])
    XCTAssertNil(harnessObject[TabState.CodingKeys.agent.rawValue])
    XCTAssertNil(harnessObject[TabState.CodingKeys.openedByJob.rawValue])
    let encodedKeys = Set(terminalObject.keys).union(harnessObject.keys)
    XCTAssertEqual(encodedKeys, Set(TabState.CodingKeys.allCases.map(\.rawValue)))
    XCTAssertEqual(try JSONDecoder().decode(TabState.self, from: terminalData), terminalTab)
    XCTAssertEqual(try JSONDecoder().decode(TabState.self, from: harnessData), harnessTab)

    let group = GroupState(
      root: "/w",
      editor: EditorState(
        documents: .init(open: ["/w/a"], active: "/w/a", preview: "/w/a"), screen: .pullRequest,
        search: SearchQuery(pattern: "p", matchCase: true, wholeWord: true, isRegex: true)))
    let data = try JSONEncoder().encode(group)
    let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    for key in GroupState.CodingKeys.allCases {
      XCTAssertNotNil(object[key.rawValue], "\(key) が encode に現れない")
    }
    let editor = try XCTUnwrap(object["editor"] as? [String: Any])
    for key in EditorState.CodingKeys.allCases {
      XCTAssertNotNil(editor[key.rawValue], "editor.\(key) が encode に現れない")
    }
    XCTAssertEqual(try JSONDecoder().decode(GroupState.self, from: data), group)
  }

  func testTheSearchQueryIsWrittenAndReadIndependentlyOfTheDocuments() throws {
    let query = SearchQuery(pattern: "needle", isRegex: true)
    let enc = JSONEncoder()
    enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    let written = try enc.encode(GroupState(root: "/w", editor: EditorState(search: query)))
    XCTAssertEqual(
      String(data: written, encoding: .utf8),
      #"{"editor":{"search":{"isRegex":true,"matchCase":false,"pattern":"needle","wholeWord":false}},"root":"/w"}"#
    )

    let search = #"{"pattern":"needle","isRegex":true}"#
    let json = """
      {"version":\(WorkspacePersistence.version),"activeWorkspace":0,"workspaces":[\
      {"name":"w","rootPath":"/","activeTab":0,"tabs":[{"kind":"terminal","cwd":"/a"}],"groups":[\
      {"root":"/a","editor":{"search":\(search)}},\
      {"root":"/b","editor":{"open":"garbage","search":\(search)}},\
      {"root":"/c","editor":{"open":["/c/x"],"active":"/c/x","search":"garbage"}}]}]}
      """
    try Data(json.utf8).write(to: workspacesFile())
    let groups = try XCTUnwrap(WorkspacePersistence.load()).workspaces[0].groups
    XCTAssertEqual(groups[0].editor, EditorState(search: query), "問いだけでも戻る")
    XCTAssertEqual(groups[1].editor, EditorState(search: query), "読めない文書は問いを巻き込まない")
    XCTAssertEqual(
      groups[2].editor, EditorState(documents: .init(open: ["/c/x"], active: "/c/x")),
      "読めない問いは既定へ（文書は残る）")
  }
}
