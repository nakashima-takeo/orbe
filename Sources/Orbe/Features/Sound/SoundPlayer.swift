import AVFoundation
import Foundation
import OrbeSound

protocol AgentSoundPlaying: AnyObject {
  func play(_ source: ResolvedSource, event: AgentSoundEvent, volume: Int)
  func stopPreview()
}

enum AgentSoundOutput {
  nonisolated(unsafe) static var makeOverride: (() -> AgentSoundPlaying)?

  static func make() -> AgentSoundPlaying { makeOverride?() ?? SoundPlayer() }
}

final class SilentSoundPlayer: AgentSoundPlaying {
  func play(_ source: ResolvedSource, event: AgentSoundEvent, volume: Int) {}
  func stopPreview() {}
}

final class SoundPlayer: AgentSoundPlaying {
  private struct CacheKey: Hashable {
    let source: ResolvedSource
    let event: AgentSoundEvent
    let volume: Int
  }

  private let idleTimeout: TimeInterval = 5

  private let queue = DispatchQueue(label: "dev.orbe.sound", qos: .userInitiated)
  private var engine: AVAudioEngine?
  private var player: AVAudioPlayerNode?
  private var format: AVAudioFormat?
  private var cache: [CacheKey: AVAudioPCMBuffer] = [:]
  private var idleStop: DispatchWorkItem?
  private var configurationObserver: NSObjectProtocol?

  deinit {
    if let configurationObserver {
      NotificationCenter.default.removeObserver(configurationObserver)
    }
  }

  func play(_ source: ResolvedSource, event: AgentSoundEvent, volume: Int) {
    queue.async { [weak self] in self?.playOnQueue(source, event: event, volume: volume) }
  }

  func stopPreview() {
    queue.async { [weak self] in self?.player?.stop() }
  }

  private func playOnQueue(_ source: ResolvedSource, event: AgentSoundEvent, volume: Int) {
    guard let player = startedPlayer(),
      let buffer = buffer(source: source, event: event, volume: volume)
        ?? buffer(source: .synth(.default), event: event, volume: volume)
    else { return }
    player.stop()
    player.scheduleBuffer(buffer, at: nil, options: [])
    player.play()
    scheduleIdleStop(after: Double(buffer.frameLength) / buffer.format.sampleRate)
  }

  private func startedPlayer() -> AVAudioPlayerNode? {
    if engine == nil { build() }
    guard let engine, let player else { return nil }
    if !engine.isRunning {
      do { try engine.start() } catch { return nil }
    }
    return player
  }

  private func build() {
    let engine = AVAudioEngine()
    let rate = engine.outputNode.outputFormat(forBus: 0).sampleRate
    guard rate > 0, let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)
    else { return }
    let player = AVAudioPlayerNode()
    engine.attach(player)
    engine.connect(player, to: engine.mainMixerNode, format: format)
    configurationObserver = NotificationCenter.default.addObserver(
      forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
    ) { [weak self] _ in
      self?.queue.async { self?.teardown() }
    }
    self.engine = engine
    self.player = player
    self.format = format
  }

  private func buffer(source: ResolvedSource, event: AgentSoundEvent, volume: Int)
    -> AVAudioPCMBuffer?
  {
    let key = CacheKey(source: source, event: event, volume: volume)
    let cacheable = key.source.isSynth
    if cacheable, let cached = cache[key] { return cached }
    guard let format,
      let samples = renderedSamples(source, event: event, volume: volume, format: format),
      !samples.isEmpty,
      let buffer = AVAudioPCMBuffer(
        pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
      let channels = buffer.floatChannelData
    else { return nil }
    buffer.frameLength = AVAudioFrameCount(samples.count)
    samples.withUnsafeBufferPointer { mono in
      guard let base = mono.baseAddress else { return }
      for channel in 0..<Int(format.channelCount) {
        channels[channel].update(from: base, count: mono.count)
      }
    }
    if cacheable { store(buffer, for: key) }
    return buffer
  }

  private func renderedSamples(
    _ source: ResolvedSource, event: AgentSoundEvent, volume: Int, format: AVAudioFormat
  ) -> [Float]? {
    switch source {
    case .synth(let family):
      return SoundRenderer.render(
        family: family, event: event, volume: volume, sampleRate: format.sampleRate)
    case .imported(let file):
      guard let url = CustomSoundStore.url(for: file),
        let mono = AudioFileDecoder.monoSamples(
          of: url, sampleRate: format.sampleRate, maxSeconds: SoundImport.maxDuration)
      else { return nil }
      return SoundRenderer.finalize(mono, volume: volume, sampleRate: format.sampleRate)
    }
  }

  private func store(_ buffer: AVAudioPCMBuffer, for key: CacheKey) {
    cache = cache.filter { $0.key.volume == key.volume }
    cache[key] = buffer
  }

  private func scheduleIdleStop(after playback: TimeInterval) {
    idleStop?.cancel()
    let work = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.player?.stop()
      self.engine?.pause()
    }
    idleStop = work
    queue.asyncAfter(deadline: .now() + playback + idleTimeout, execute: work)
  }

  private func teardown() {
    idleStop?.cancel()
    idleStop = nil
    player?.stop()
    engine?.stop()
    if let configurationObserver {
      NotificationCenter.default.removeObserver(configurationObserver)
      self.configurationObserver = nil
    }
    engine = nil
    player = nil
    format = nil
    cache.removeAll()
  }
}
