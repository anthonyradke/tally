import Accelerate
import AVFAudio
import Combine
import Speech
import SwiftUI

@MainActor @Observable final class VoiceInput {
  enum Phase { case idle, requesting, listening, finishing, review }
  private(set) var phase = Phase.idle
  private(set) var transcript = ""
  private(set) var issue: String?
  var active: Bool { phase != .idle }
  var listening: Bool { phase == .listening }
  let meter = VoiceMeter()
  private(set) var frozenTime: TimeInterval?
  private var started: TimeInterval?
  private var duration: TimeInterval = 0
  var elapsed: Int {
    guard let started else { return Int(duration) }
    return Int(max(0, ProcessInfo.processInfo.systemUptime - started))
  }

  private var sessionID = UUID()
  private var engine: AVAudioEngine?
  private var recognizer: SFSpeechRecognizer?
  private var feed: VoiceFeed?
  private var recognition: SFSpeechRecognitionTask?
  private var timeout: Task<Void, Never>?
  private var insert: ((String) -> Void)?

  func start(insert: @escaping (String) -> Void) {
    guard !active else { return }
    self.insert = insert
    frozenTime = nil
    duration = 0
    meter.reset()
    phase = .requesting
    issue = nil
    let id = sessionID
    Task {
      guard id == sessionID else { return }
      let allowed = await withCheckedContinuation { continuation in
        SFSpeechRecognizer.requestAuthorization { @Sendable status in
          continuation.resume(returning: status == .authorized)
        }
      }
      guard id == sessionID else { return }
      guard allowed else { return fail("Allow Speech Recognition in Settings to dictate.") }
      let microphone = await AVAudioApplication.requestRecordPermission()
      guard id == sessionID else { return }
      guard microphone else { return fail("Allow microphone access in Settings to dictate.") }
      guard let recognizer = SFSpeechRecognizer(locale: .current),
        recognizer.isAvailable, recognizer.supportsOnDeviceRecognition
      else { return fail("On-device dictation is unavailable for your language right now.") }
      do {
        try listen(recognizer, id: id)
      } catch {
        fail("Couldn’t start the microphone. Try again or type your question.")
      }
    }
  }

  private func listen(_ recognizer: SFSpeechRecognizer, id: UUID) throws {
    let audio = AVAudioSession.sharedInstance()
    try audio.setCategory(.record, mode: .measurement)
    try audio.setActive(true)
    let engine = AVAudioEngine()
    self.engine = engine
    let input = engine.inputNode
    let format = input.outputFormat(forBus: 0)
    guard format.sampleRate > 0, format.channelCount > 0 else {
      throw Failure("No audio input.")
    }
    let feed = VoiceFeed()
    try feed.install(on: input, format: format) { [weak self] level in
      Task { @MainActor in
        guard let self, self.sessionID == id, self.listening else { return }
        self.meter.push(level)
      }
    }
    self.feed = feed
    self.recognizer = recognizer
    recognition = recognizer.recognitionTask(with: feed.request) { @Sendable [weak self] result, error in
      let words = result?.bestTranscription.formattedString
      let finished = result?.isFinal == true || error != nil
      Task { @MainActor in
        guard let self, self.sessionID == id else { return }
        if let words, !words.isEmpty { self.transcript = words }
        if finished { self.complete() }
      }
    }
    try engine.start()
    started = ProcessInfo.processInfo.systemUptime
    phase = .listening
  }

  func done() {
    if phase == .review { return accept() }
    guard listening else { return }
    phase = .finishing
    stopMicrophone()
    // Give the recognizer a chance to include the last word, even on a quick tap.
    timeout = Task { [weak self] in
      try? await Task.sleep(for: .seconds(2))
      if !Task.isCancelled { self?.complete() }
    }
  }

  private func complete() {
    guard !transcript.isEmpty else { return fail("No speech recognized. Try again or type instead.") }
    if phase == .finishing {
      accept()
    } else {
      // A system interruption or recognition limit must not commit a partial result.
      release()
      phase = .review
    }
  }

  private func accept() {
    insert?(transcript)
    cancel()
  }

  private func stopMicrophone() {
    guard let engine else { return }
    if let started {
      duration = max(0, ProcessInfo.processInfo.systemUptime - started)
      self.started = nil
      frozenTime = Date.timeIntervalSinceReferenceDate
    }
    engine.stop()
    if let feed {
      engine.inputNode.removeTap(onBus: 0)
      feed.request.endAudio()
    }
    feed = nil
    self.engine = nil
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
  }

  private func release() {
    sessionID = UUID()
    timeout?.cancel()
    timeout = nil
    stopMicrophone()
    recognition?.cancel()
    recognition = nil
    recognizer = nil
  }

  func cancel() {
    release()
    transcript = ""
    insert = nil
    phase = .idle
  }

  func configurationChanged(_ notification: Notification) {
    if listening, let engine, notification.object as? AVAudioEngine === engine, !engine.isRunning {
      complete()
    }
  }

  func interrupted() {
    guard listening else { return }
    if transcript.isEmpty { fail("Dictation was interrupted. Try again or type instead.") }
    else { complete() }
  }

  func clearIssue() { issue = nil }

  private func fail(_ message: String) {
    cancel()
    issue = message
  }
}

// The tap only appends audio. Configuration precedes installation and endAudio follows removal.
private final class VoiceFeed: @unchecked Sendable {
  let request = SFSpeechAudioBufferRecognitionRequest()

  func install(
    on input: AVAudioInputNode, format: AVAudioFormat,
    report: @escaping @Sendable (Double) -> Void
  ) throws {
    request.requiresOnDeviceRecognition = true
    request.shouldReportPartialResults = true
    request.taskHint = .dictation
    let consume: @Sendable (AVAudioPCMBuffer) -> Void = { [self] buffer in
      request.append(buffer)
      guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
      var rms: Float = 0
      vDSP_rmsqv(samples, vDSP_Stride(buffer.stride), &rms, vDSP_Length(buffer.frameLength))
      let dB = 20 * log10(max(0.00001, Double(rms)))
      report(min(1, max(0, (dB + 52) / 36)))
    }
    #if compiler(>=6.4)
    if #available(iOS 27, *) {
      try input.installAudioTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
        consume(AVAudioPCMBuffer(copying: buffer))
      }
      return
    }
    #endif
    input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in consume(buffer) }
  }
}

struct VoiceControls: View {
  let voice: VoiceInput
  let recorder: Namespace.ID
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Environment(\.dynamicTypeSize) private var type
  @State private var orb = false
  private var status: String {
    switch voice.phase {
    case .requesting: "Preparing microphone…"
    case .listening: "Listening…"
    case .finishing: "Finishing…"
    case .review: "Dictation stopped"
    case .idle: ""
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 6) {
        Text(status).font(.subheadline.weight(.semibold)).foregroundStyle(Color.muted)
        Spacer(minLength: 0)
        if voice.listening {
          Button {
            withAnimation(reduce ? nil : .spring(duration: 0.42, bounce: 0.18)) { orb.toggle() }
          } label: {
            Label(orb ? "Meter" : "Orb", systemImage: orb ? "waveform" : "circle.inset.filled")
              .font(.subheadline.bold()).padding(.horizontal, 8).frame(minHeight: 44)
          }.accessibilityLabel(orb ? "Use compact meter" : "Show voice orb")
        }
      }
      if orb && voice.listening {
        AskVoiceOrb(voice: voice)
          .frame(maxWidth: .infinity).frame(height: type.isAccessibilitySize ? 90 : 142)
          .transition(reduce ? .identity : .scale(scale: 0.08, anchor: .bottom).combined(with: .opacity))
      }
      if !voice.transcript.isEmpty {
        Text(voice.transcript).lineLimit(4).truncationMode(.head)
          .frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 4)
      }
      HStack(spacing: 6) {
        Button(action: voice.cancel) {
          Image(systemName: "xmark").frame(width: 44, height: 44)
        }.accessibilityLabel("Cancel dictation")
        TimelineView(.periodic(from: .now, by: 1)) { _ in
          let seconds = voice.elapsed
          Text(String(format: "%02d:%02d", seconds / 60, seconds % 60))
            .font(.system(.subheadline, design: .rounded, weight: .semibold))
            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
            .accessibilityLabel("\(seconds) seconds")
        }.layoutPriority(1)
        if voice.phase == .requesting || voice.phase == .finishing {
          AskWaitingWave().frame(maxWidth: .infinity).frame(height: 28).accessibilityHidden(true)
        } else {
          VoiceWaveform(voice: voice).frame(maxWidth: .infinity).frame(height: 35).clipped()
        }
        Button(action: voice.done) {
          ViewThatFits(in: .horizontal) {
            Text("Done").font(.subheadline.bold()).fixedSize().padding(.horizontal, 13)
            Image(systemName: "checkmark")
          }.frame(minWidth: 44, minHeight: 44)
            .background(Color.ocean, in: Capsule()).foregroundStyle(Color.adaptive(0xffffff, 0x061422))
        }
        .accessibilityLabel("Done").accessibilityHint("Add dictation to draft for review")
        .disabled(!voice.listening && voice.phase != .review)
        .opacity(voice.listening || voice.phase == .review ? 1 : 0.4)
      }.buttonStyle(.plain).padding(4)
        .glassEffect(.regular.tint(Color.ocean.opacity(0.07)), in: .capsule)
        .glassEffectID("recorder", in: recorder)
    }
    .animation(reduce ? nil : .snappy, value: voice.listening)
    .onReceive(
      NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
        .receive(on: RunLoop.main)
    ) { _ in voice.interrupted() }
    .onReceive(
      NotificationCenter.default.publisher(for: .AVAudioEngineConfigurationChange)
        .receive(on: RunLoop.main)
    ) { voice.configurationChanged($0) }
  }
}

// Keep audio-rate updates out of the conversation's observation graph.
@MainActor final class VoiceMeter {
  private var samples: [(time: Double, level: Double)] = []

  func reset() { samples.removeAll(keepingCapacity: true) }

  func push(_ level: Double) {
    let now = Date.timeIntervalSinceReferenceDate
    let last = samples.last ?? (time: now - 0.03, level: 0)
    let decay = level > last.level ? 0.024 : 0.135
    let weight = exp(-max(0, now - last.time) / decay)
    samples.append((now, level + (last.level - level) * weight))
    samples.removeAll { $0.time < now - 0.8 }
  }

  func level(at time: Double) -> Double {
    guard let index = samples.lastIndex(where: { $0.time <= time }) else { return 0 }
    let a = samples[index]
    guard index + 1 < samples.count else {
      return a.level * exp(-max(0, time - a.time - 0.12) / 0.15)
    }
    let b = samples[index + 1]
    return a.level + (b.level - a.level) * (time - a.time) / max(0.001, b.time - a.time)
  }
}

struct VoiceWaveform: View {
  let voice: VoiceInput
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let listening = voice.listening
    let frozen = voice.frozenTime
    TimelineView(.animation(minimumInterval: reduce ? 0.2 : 1 / 60, paused: !listening)) { clock in
      let now = frozen ?? clock.date.timeIntervalSinceReferenceDate
      let phase = reduce ? 0 : now.truncatingRemainder(dividingBy: 20 * .pi)
      let levels = (0..<32).map { i in
        voice.meter.level(at: now - 0.035 - Double(i) * 0.014)
      }
      Canvas { context, size in
        let palette: [Color] = [
          .cyan, .blue, .indigo, .purple, .pink, .orange, .yellow, .mint, .cyan,
        ]
        let spectrum = GraphicsContext.Shading.linearGradient(
          Gradient(colors: palette), startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0))
        let pitch = 3.5
        let columns = Int(size.width / pitch)
        let base = size.height - 1.5
        var glow = Path()
        var dots = Path()
        glow.move(to: CGPoint(x: 0, y: size.height))
        for i in 0...columns {
          let u = Double(i) / Double(max(1, columns))
          let x = u * size.width
          // Each syllable travels outward, trailing into smaller, offset crests.
          let delay = abs(2 * u - 1) * 30
          let j = Int(delay)
          let energy = levels[j] + (levels[j + 1] - levels[j]) * (delay - Double(j))
          let ripple = 0.7 + 0.2 * sin(18 * u - 3 * phase) + 0.1 * sin(35 * u + 5 * phase)
          let height = reduce ? 12 : 5 + 28 * energy * ripple
          glow.addLine(to: CGPoint(x: x, y: size.height - height * 0.72))
          for row in 0...Int(height / pitch) {
            let rise = Double(row) * pitch
            let r = 1.22 * sqrt(max(0, 1 - rise / height))
            dots.addEllipse(in: CGRect(x: x - r, y: base - rise - r, width: 2 * r, height: 2 * r))
          }
        }
        glow.addLine(to: CGPoint(x: size.width, y: size.height))
        glow.closeSubpath()
        context.drawLayer { layer in
          layer.addFilter(.blur(radius: 5))
          layer.opacity = scheme == .dark ? 0.76 : 0.4
          layer.fill(glow, with: spectrum)
        }
        if reduce { context.opacity = 0.35 + 0.65 * levels[0] }
        context.fill(dots, with: spectrum)
      }
    }.allowsHitTesting(false).accessibilityHidden(true)
  }
}
