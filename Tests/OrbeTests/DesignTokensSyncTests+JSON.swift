import XCTest

extension DesignTokensSyncTests {
  func testDocumentStructure() {
    func data(_ suffix: String) -> Data {
      let source = """
        {
          "$meta": { "name": "Orbe", "version": "1.0.0", "direction": "外観",
            "appearances": ["light", "dark"], "note": "a:b,}" },
          "color": {}, "fill": {}, "opacity": {}, "type": {}, "space": {},
          "layout": {}, "radius": {}, "stroke": {}, "motion": {}\(suffix)
        }
        """
      return Data(source.utf8)
    }
    XCTAssertNoThrow(try TokenJSON.document(data("")))
    XCTAssertThrowsError(try TokenJSON.document(data(",")))
    XCTAssertThrowsError(try TokenJSON.document(data(#", "unknown": {}"#)))
    XCTAssertThrowsError(try TokenJSON.document(data(#", "color": {}"#)))
  }

  func testStrictNumbersAndCurves() throws {
    func token(_ raw: Any) -> TokenJSON { TokenJSON(path: "layout", raw: raw) }
    XCTAssertEqual(try token(6).integer(), 6)
    XCTAssertThrowsError(try token(6.0).integer())
    XCTAssertThrowsError(try token(6.0000001).integer())
    XCTAssertThrowsError(try token(true).number())
    XCTAssertThrowsError(try token("1").number())
    XCTAssertEqual(try token("172/427").ratio(), 172.0 / 427)
    for value in ["0/1", "2/0", "1.0/2", "-1/2", "1/2/3", "1/2pt"] {
      XCTAssertThrowsError(try token(value).ratio(), value)
    }
    for value in ["cubic-bezier(0, 1, 2)", "cubic-bezier(0,,1,2,3)", "cubic-bezier(0,1,nan,3)"] {
      XCTAssertThrowsError(try token(value).bezier(), value)
    }
  }

  func testInvalidFieldsAndAliases() {
    let font: [String: Any] = ["size": 11, "weight": "medium", "family": "monospaced"]
    let extra = font.merging(["unknown": 0]) { $1 }
    let digits = font.merging(["digits": "monospaced"]) { $1 }
    let metric: [String: Any] = ["value": extra, "use": "件数"]
    XCTAssertThrowsError(try TokenJSON(path: "type", raw: ["name": extra]).typography())
    XCTAssertThrowsError(try TokenJSON(path: "type", raw: ["name": metric]).typography())
    XCTAssertThrowsError(try TokenJSON(path: "type.name", raw: digits).font())
  }

  func testColorFormatsAndReferences() throws {
    let color = ["light": "#ffffff", "dark": "#000000"]
    func document(_ names: [String]) -> TokenJSON {
      let colors = Dictionary(uniqueKeysWithValues: names.map { ($0, color) })
      let fill: [String: Any] = ["color": "text.primary", "alpha": ["light": 0.1, "dark": 0.2]]
      let root: [String: Any] = ["color": colors, "fill": ["selection": fill, "hover": fill]]
      return TokenJSON(path: "tokens.json", raw: root)
    }
    let root = document(["text.primary"])
    let selection = try XCTUnwrap(root.colorEntries()["selectionFill"])
    let value = try selection.rgba(mode: "light", colors: root["color"])
    XCTAssertTrue(value.matches(TokenRGBA(rgb: 0xffffff, alpha: 0.1)))
    XCTAssertThrowsError(try document(["text.primary", "textPrimary"]).colorEntries())
    XCTAssertThrowsError(try document(["text.secondary"]).colorEntries())
    for string in ["#abc", "#xyz000", "rgba(256,0,0,0)", "rgba(0,0,0,1.1)"] {
      let token = TokenJSON(path: "color", raw: ["dark": string])
      XCTAssertThrowsError(try token.rgba(mode: "dark", colors: root["color"]), string)
    }
    for string in ["WorktreePalette.light[0…47]", "WorktreePalette.dark[0…46]", "unknown"] {
      let token = TokenJSON(path: "color.worktree.bar", raw: ["dark": string])
      XCTAssertThrowsError(try token.palette(mode: "dark"), string)
    }
  }
}
