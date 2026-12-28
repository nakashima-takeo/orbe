import AVFoundation
import OrbeSound
import OrbeTestSupport
import XCTest

@testable import Orbe

final class AudioFileDecoderTests: OrbeTestCase {
  private let storageRate = 48000.0

  private func sine(seconds: Double, sampleRate: Double, amplitude: Float = 0.5) -> [Float] {
    (0..<Int(seconds * sampleRate)).map {
      amplitude * Float(sin(2 * Double.pi * 440 * Double($0) / sampleRate))
    }
  }

  private func writeWAV(
    _ samples: [Float], sampleRate: Double, channels: AVAudioChannelCount = 1, named name: String
  ) throws -> URL {
    let url = TestScratch.caseDir.appendingPathComponent(name)
    let format = try XCTUnwrap(
      AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: channels,
        interleaved: false))
    let file = try AVAudioFile(
      forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32,
      interleaved: false)
    let buffer = try XCTUnwrap(
      AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)))
    buffer.frameLength = AVAudioFrameCount(samples.count)
    let channelData = try XCTUnwrap(buffer.floatChannelData)
    samples.withUnsafeBufferPointer { source in
      guard let base = source.baseAddress else { return }
      for channel in 0..<Int(channels) {
        channelData[channel].update(from: base, count: source.count)
      }
    }
    try file.write(from: buffer)
    return url
  }

  private func read(_ url: URL, at sampleRate: Double) throws -> [Float] {
    try XCTUnwrap(
      AudioFileDecoder.monoSamples(
        of: url, sampleRate: sampleRate, maxSeconds: SoundImport.maxDuration))
  }

  private func tailRatio(_ samples: [Float]) -> Float {
    let peak = samples.map(abs).max() ?? 0
    guard peak > 0 else { return 0 }
    return abs(samples[samples.count - 1]) / peak
  }

  private func assertImportedSoundIsRetained(_ imported: CustomSoundSource) throws {
    XCTAssertEqual(CustomSoundSource(settingValue: imported.settingValue), imported)
    let stored = try XCTUnwrap(CustomSoundStore.url(for: imported.file))
    var layer = SettingsLayer()
    layer[SettingKeys.notificationSoundCustomDone] = imported
    let referenced = Set(SettingKeys.customSoundSources.compactMap { layer[$0]?.file })
    CustomSoundStore.collectGarbage(referenced: referenced)
    XCTAssertTrue(FileManager.default.fileExists(atPath: stored.path))
  }

  func testSameRateReadBackKeepsEveryFrame() throws {
    let written = sine(seconds: 3, sampleRate: storageRate)
    let url = try writeWAV(written, sampleRate: storageRate, named: "same-rate.wav")

    let read = try read(url, at: storageRate)
    XCTAssertEqual(read.count, written.count, "読み戻しでフレームが落ちている")
    XCTAssertEqual(
      zip(read, written).map { abs($0 - $1) }.max() ?? 0, 0, accuracy: 1e-6, "値も変わらない")
  }

  func testStereoSourceIsMixedDownWithoutLosingFrames() throws {
    let written = sine(seconds: 1, sampleRate: storageRate)
    let url = try writeWAV(written, sampleRate: storageRate, channels: 2, named: "stereo.wav")

    XCTAssertEqual(try read(url, at: storageRate).count, written.count)
  }

  func testLongSourceIsReadOnlyUpToTheLimitPlusMargin() throws {
    let url = try writeWAV(
      sine(seconds: SoundImport.maxDuration + 5, sampleRate: storageRate), sampleRate: storageRate,
      named: "long.wav")

    let read = try read(url, at: storageRate)
    XCTAssertGreaterThan(Double(read.count) / storageRate, SoundImport.maxDuration, "打ち切り判定に足りる")
    XCTAssertLessThanOrEqual(
      Double(read.count) / storageRate, SoundImport.maxDuration + 1.1, "全長は展開しない")
  }

  func testImportedFileReadsBackWithItsDeclickFadeIntact() throws {
    let url = try writeWAV(
      sine(seconds: 3, sampleRate: storageRate), sampleRate: storageRate,
      named: "source.wav")
    guard case .success(let imported) = SoundFileImporter.importFile(at: url) else {
      return XCTFail("取り込みに失敗した")
    }
    let stored = try XCTUnwrap(CustomSoundStore.url(for: imported.file))

    for rate in [storageRate, 44100.0] {
      let read = try read(stored, at: rate)
      XCTAssertEqual(
        Double(read.count), imported.duration * rate, accuracy: 64,
        "\(rate) Hz の読み戻しが取り込み時の長さと合わない")
      XCTAssertLessThan(
        tailRatio(read), 0.01, "\(rate) Hz の読み戻しで末尾のフェードが落ちている（クリックが鳴る）")
    }
  }

  func testImportNormalizesControlCharactersInDisplayName() throws {
    let url = try writeWAV(
      sine(seconds: 0.1, sampleRate: storageRate), sampleRate: storageRate,
      named: "bell\t\nclip.wav")

    let imported = try SoundFileImporter.importFile(at: url).get()
    XCTAssertEqual(imported.name, "bell clip.wav")
    try assertImportedSoundIsRetained(imported)
  }

  func testImportUsesStoredFileNameForWhitespaceOnlyName() throws {
    let wav = try writeWAV(
      sine(seconds: 0.1, sampleRate: storageRate), sampleRate: storageRate, named: "source.wav")
    let url = TestScratch.caseDir.appendingPathComponent("   ")
    try FileManager.default.copyItem(at: wav, to: url)

    let imported = try SoundFileImporter.importFile(at: url).get()
    XCTAssertEqual(imported.name, imported.file)
    try assertImportedSoundIsRetained(imported)
  }

  func testTruncatedImportReadsBackWithItsFadeIntact() throws {
    let url = try writeWAV(
      sine(seconds: SoundImport.maxDuration + 3, sampleRate: storageRate), sampleRate: storageRate,
      named: "long-source.wav")
    guard case .success(let imported) = SoundFileImporter.importFile(at: url) else {
      return XCTFail("取り込みに失敗した")
    }
    XCTAssertEqual(imported.duration, SoundImport.maxDuration, accuracy: 1e-9)

    let read = try read(try XCTUnwrap(CustomSoundStore.url(for: imported.file)), at: storageRate)
    XCTAssertEqual(read.count, Int(SoundImport.maxDuration * storageRate))
    XCTAssertLessThan(tailRatio(read), 0.01)
  }

  func testUnreadableFilesYieldNil() throws {
    let dir = TestScratch.caseDir
    let garbage = dir.appendingPathComponent("not-audio.wav")
    try Data("this is not audio".utf8).write(to: garbage)
    XCTAssertNil(
      AudioFileDecoder.monoSamples(
        of: garbage, sampleRate: storageRate, maxSeconds: SoundImport.maxDuration))
    XCTAssertNil(
      AudioFileDecoder.monoSamples(
        of: dir.appendingPathComponent("missing.wav"), sampleRate: storageRate,
        maxSeconds: SoundImport.maxDuration))
  }
}
