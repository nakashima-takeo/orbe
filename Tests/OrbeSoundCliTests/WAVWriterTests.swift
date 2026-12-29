import OrbeTestSupport
import XCTest

@testable import orbe_sound

final class WAVWriterTests: XCTestCase {

  private func write(_ samples: [Float], rate: Double) throws -> Data {
    let url = TestScratch.caseDir
      .appendingPathComponent("orbe-sound-wav-test-\(UUID().uuidString).wav")
    try WAVWriter.write(samples: samples, sampleRate: rate, to: url)
    return try Data(contentsOf: url)
  }

  private func uint32(_ data: Data, at offset: Int) -> UInt32 {
    (0..<4).reduce(0) { $0 | UInt32(data[offset + $1]) << (8 * UInt32($1)) }
  }

  private func uint16(_ data: Data, at offset: Int) -> UInt16 {
    UInt16(data[offset]) | UInt16(data[offset + 1]) << 8
  }

  private func tag(_ data: Data, at offset: Int) -> String {
    String(bytes: data[offset..<(offset + 4)], encoding: .utf8) ?? ""
  }

  func testHeaderDeclaresMono16BitPCMWithConsistentSizes() throws {
    let sampleCount = 7
    let data = try write([Float](repeating: 0.25, count: sampleCount), rate: 8000)
    let payloadBytes = UInt32(sampleCount * 2)
    XCTAssertEqual(data.count, 44 + sampleCount * 2)
    XCTAssertEqual(tag(data, at: 0), "RIFF")
    XCTAssertEqual(uint32(data, at: 4), 36 + payloadBytes)
    XCTAssertEqual(tag(data, at: 8), "WAVE")
    XCTAssertEqual(tag(data, at: 12), "fmt ")
    XCTAssertEqual(uint32(data, at: 16), 16, "fmt チャンク長")
    XCTAssertEqual(uint16(data, at: 20), 1, "PCM")
    XCTAssertEqual(uint16(data, at: 22), 1, "モノラル")
    XCTAssertEqual(uint32(data, at: 24), 8000)
    XCTAssertEqual(uint32(data, at: 28), 16000, "byte rate = rate × 2")
    XCTAssertEqual(uint16(data, at: 32), 2, "block align")
    XCTAssertEqual(uint16(data, at: 34), 16, "bits per sample")
    XCTAssertEqual(tag(data, at: 36), "data")
    XCTAssertEqual(uint32(data, at: 40), payloadBytes)
  }

  func testPayloadClampsAndRoundsSamples() throws {
    let data = try write([0, 0.5, -0.5, 1, -1, 1.5, -1.5], rate: 8000)
    let payload = data[44...]
    let values = stride(from: payload.startIndex, to: payload.endIndex, by: 2).map { i in
      Int16(bitPattern: UInt16(payload[i]) | UInt16(payload[i + 1]) << 8)
    }
    XCTAssertEqual(values, [0, 16384, -16384, 32767, -32767, 32767, -32767])
  }
}
