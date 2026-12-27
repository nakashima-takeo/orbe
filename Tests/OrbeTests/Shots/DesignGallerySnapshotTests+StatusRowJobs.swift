import AppKit

@testable import Orbe

extension DesignGallerySnapshotTests {
  func renderStatusRowJobSnapshots(dir: URL) throws {
    let jobs = StatusRowModel.jobTabs()
    try writeChromeBandPair(
      jobs, size: NSSize(width: 1120, height: 130), name: "statusrow_jobs", dir: dir)

    let floor = StatusRowModel()
    floor.workspace = "orbe"
    let glyphCycle: [AgentStateIcon.Kind?] = [.working, .waiting, .done, nil]
    floor.strip = TabStrip(
      titles: (0..<14).map { "terraform-apply-session-\($0)" },
      glyphs: (0..<14).map { glyphCycle[$0 % glyphCycle.count] },
      segments: [0..<4, 4..<7, 7..<8, 8..<12, 12..<13, 13..<14],
      colorIndices: [37, 40, 0, 31, 0, 0], jobStart: 3)
    floor.selection = .tab(9)
    floor.location = [.dim("~/github/orbe")]
    floor.rollup = [("working", 4), ("waiting", 4), ("done", 3)]
    try writeChromeBandPair(floor, size: statusRowStageSize, name: "statusrow_jobs_floor", dir: dir)
  }
}
