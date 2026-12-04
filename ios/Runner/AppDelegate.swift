import AVFoundation
import Flutter
import Speech
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let audioSessionChannelName = "com.voiceprompter/audio_session"
  private let iosSpeechChannelName = "com.voiceprompter/ios_speech"
  private let iosSpeechEventsChannelName = "com.voiceprompter/ios_speech_events"

  private var speechManager: ContinuousSpeechManager?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    _ = ContinuousSpeechManager.configureSharedAudioSession()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    let messenger = engineBridge.applicationRegistrar.messenger()

    let audioChannel = FlutterMethodChannel(
      name: audioSessionChannelName,
      binaryMessenger: messenger
    )
    audioChannel.setMethodCallHandler { call, result in
      switch call.method {
      case "configureForSimultaneousCapture":
        result(ContinuousSpeechManager.configureSharedAudioSession())
      case "isScreenCaptured":
        result(ContinuousSpeechManager.isScreenCurrentlyCaptured())
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    let manager = ContinuousSpeechManager()
    self.speechManager = manager

    let speechMethodChannel = FlutterMethodChannel(
      name: iosSpeechChannelName,
      binaryMessenger: messenger
    )
    speechMethodChannel.setMethodCallHandler { [weak manager] call, result in
      guard let manager = manager else {
        result(false)
        return
      }
      manager.handleMethodCall(call, result: result)
    }

    let speechEventChannel = FlutterEventChannel(
      name: iosSpeechEventsChannelName,
      binaryMessenger: messenger
    )
    speechEventChannel.setStreamHandler(manager)
  }
}

final class ContinuousSpeechManager: NSObject, FlutterStreamHandler {
  private let requestLock = NSLock()
  private let silenceLock = NSLock()

  private var eventSink: FlutterEventSink?
  private var recognizer: SFSpeechRecognizer?
  private var audioEngine: AVAudioEngine?
  private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
  private var recognitionTask: SFSpeechRecognitionTask?

  private var tapInstalled = false
  private var shouldKeepListening = false
  private var isInterrupted = false
  private var isRestarting = false
  private var isRecordingVideo = false
  private var preferOnDevice = true
  private var receivedWordsInTask = false
  private var taskGeneration: Int = 0
  private var consecutiveFailures: Int = 0

  private var rolloverTimer: Timer?
  private var watchdogTimer: Timer?
  private var pendingRecoveryWorkItem: DispatchWorkItem?

  private var silentSecondsAccumulator: Double = 0.0
  private var silenceWarningEmittedForSession = false
  private var lastAudioCallbackTime: TimeInterval = 0.0

  private let rolloverIntervalSeconds: TimeInterval = 45.0
  private let watchdogIntervalSeconds: TimeInterval = 3.0

  override init() {
    super.init()
    registerObservers()
  }

  deinit {
    NotificationCenter.default.removeObserver(self)
    invalidateTimers()
    tearDownAudioEngine()
  }

  @discardableResult
  static func configureSharedAudioSession() -> Bool {
    let session = AVAudioSession.sharedInstance()
    do {
      try session.setCategory(
        .playAndRecord,
        mode: .default,
        options: [.defaultToSpeaker, .mixWithOthers, .allowBluetoothA2DP]
      )
      try session.setActive(true, options: .notifyOthersOnDeactivation)
      return true
    } catch {
      NSLog("VoicePrompter AVAudioSession configuration failed: \(error.localizedDescription)")
      return false
    }
  }

  static func isScreenCurrentlyCaptured() -> Bool {
    return UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .contains { $0.screen.isCaptured }
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    self.eventSink = events
    emitEvent([
      "type": "screenCaptureChanged",
      "isCaptured": ContinuousSpeechManager.isScreenCurrentlyCaptured(),
    ])
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    self.eventSink = nil
    return nil
  }

  func handleMethodCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "initialize":
      initializeSpeech(result: result)
    case "startListening":
      startListening(result: result)
    case "stopListening":
      stopListening(result: result)
    case "restartSession":
      restartSession(result: result)
    case "ensureRunning":
      ensureRunning(result: result)
    case "setRecordingVideo":
      let args = call.arguments as? [String: Any]
      let recording = args?["recording"] as? Bool ?? false
      isRecordingVideo = recording
      result(true)
    case "isScreenCaptured":
      result(ContinuousSpeechManager.isScreenCurrentlyCaptured())
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func initializeSpeech(result: @escaping FlutterResult) {
    let currentStatus = SFSpeechRecognizer.authorizationStatus()
    if currentStatus == .authorized {
      prepareRecognizerIfNeeded()
      result(recognizer?.isAvailable ?? true)
      return
    }
    if currentStatus == .denied || currentStatus == .restricted {
      result(false)
      return
    }
    SFSpeechRecognizer.requestAuthorization { [weak self] status in
      DispatchQueue.main.async {
        if status == .authorized {
          self?.prepareRecognizerIfNeeded()
          result(true)
        } else {
          result(false)
        }
      }
    }
  }

  private func prepareRecognizerIfNeeded() {
    if recognizer == nil {
      recognizer = SFSpeechRecognizer(locale: Locale.current)
        ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    }
  }

  private func startListening(result: @escaping FlutterResult) {
    DispatchQueue.main.async {
      guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
        self.shouldKeepListening = false
        self.emitListeningChanged(false)
        result(false)
        return
      }
      self.prepareRecognizerIfNeeded()
      self.shouldKeepListening = true
      self.isInterrupted = false
      self.consecutiveFailures = 0
      self.resetSilenceState()

      let ok = self.startEngineAndTask()
      if ok {
        self.startWatchdogTimer()
      }
      result(ok)
    }
  }

  private func stopListening(result: @escaping FlutterResult) {
    DispatchQueue.main.async {
      self.shouldKeepListening = false
      self.isRestarting = false
      self.pendingRecoveryWorkItem?.cancel()
      self.pendingRecoveryWorkItem = nil
      self.invalidateTimers()
      self.taskGeneration += 1
      self.finishActiveRecognitionTask(cancelTask: true)
      self.tearDownAudioEngine()
      self.emitListeningChanged(false)
      result(true)
    }
  }

  private func restartSession(result: @escaping FlutterResult) {
    DispatchQueue.main.async {
      guard self.shouldKeepListening else {
        result(false)
        return
      }
      self.consecutiveFailures = 0
      let ok = self.rolloverRecognitionTask(rebuildEngineIfNeeded: true)
      result(ok)
    }
  }

  private func ensureRunning(result: @escaping FlutterResult) {
    DispatchQueue.main.async {
      _ = ContinuousSpeechManager.configureSharedAudioSession()
      guard self.shouldKeepListening, !self.isInterrupted else {
        result(false)
        return
      }
      let engineAlive = self.audioEngine?.isRunning == true && self.tapInstalled
      let taskAlive = self.recognitionTask != nil
      if engineAlive && taskAlive {
        self.emitListeningChanged(true)
        result(true)
        return
      }
      let ok = self.rolloverRecognitionTask(rebuildEngineIfNeeded: true)
      result(ok)
    }
  }

  private func startEngineAndTask() -> Bool {
    guard ContinuousSpeechManager.configureSharedAudioSession() else {
      emitAudioContention(
        reason: "Unable to activate audio session for live speech tracking.",
        isScreenCaptured: ContinuousSpeechManager.isScreenCurrentlyCaptured()
      )
      return false
    }
    guard ensureAudioEngineRunning() else {
      emitAudioContention(
        reason: ContinuousSpeechManager.isScreenCurrentlyCaptured()
          ? "Screen recording with microphone active may block live voice tracking. Try VoicePrompter's built-in Record button or switch to Manual Speed."
          : "Microphone audio engine could not start while another audio process is active.",
        isScreenCaptured: ContinuousSpeechManager.isScreenCurrentlyCaptured()
      )
      return false
    }
    return rolloverRecognitionTask(rebuildEngineIfNeeded: false)
  }

  private func ensureAudioEngineRunning() -> Bool {
    if let engine = audioEngine, engine.isRunning, tapInstalled {
      return true
    }

    tearDownAudioEngine()
    guard ContinuousSpeechManager.configureSharedAudioSession() else {
      return false
    }

    let engine = AVAudioEngine()
    let inputNode = engine.inputNode
    let format = inputNode.outputFormat(forBus: 0)
    guard format.sampleRate > 0 && format.channelCount > 0 else {
      NSLog("VoicePrompter invalid audio input format: sr=\(format.sampleRate) ch=\(format.channelCount)")
      return false
    }

    inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
      guard let self = self else { return }
      self.requestLock.lock()
      let activeRequest = self.recognitionRequest
      self.requestLock.unlock()
      activeRequest?.append(buffer)
      self.inspectAudioBuffer(buffer: buffer)
    }
    tapInstalled = true

    engine.prepare()
    do {
      try engine.start()
      self.audioEngine = engine
      self.lastAudioCallbackTime = Date().timeIntervalSince1970
      return true
    } catch {
      NSLog("VoicePrompter AVAudioEngine start failed: \(error.localizedDescription)")
      if tapInstalled {
        inputNode.removeTap(onBus: 0)
        tapInstalled = false
      }
      self.audioEngine = nil
      return false
    }
  }

  private func tearDownAudioEngine() {
    guard let engine = audioEngine else {
      tapInstalled = false
      return
    }
    if tapInstalled {
      engine.inputNode.removeTap(onBus: 0)
      tapInstalled = false
    }
    if engine.isRunning {
      engine.stop()
    }
    engine.reset()
    audioEngine = nil
  }

  @discardableResult
  private func rolloverRecognitionTask(rebuildEngineIfNeeded: Bool) -> Bool {
    guard shouldKeepListening, !isInterrupted else {
      return false
    }

    if rebuildEngineIfNeeded || audioEngine?.isRunning != true || !tapInstalled {
      guard ensureAudioEngineRunning() else {
        scheduleRecovery(delay: 0.6)
        return false
      }
    }

    prepareRecognizerIfNeeded()
    guard let localRecognizer = recognizer else {
      return false
    }

    if !localRecognizer.isAvailable {
      emitListeningChanged(false)
      scheduleRecovery(delay: 0.8)
      return false
    }

    taskGeneration += 1
    let currentGen = taskGeneration
    receivedWordsInTask = false

    let newRequest = SFSpeechAudioBufferRecognitionRequest()
    newRequest.shouldReportPartialResults = true
    newRequest.taskHint = .dictation
    if preferOnDevice && localRecognizer.supportsOnDeviceRecognition {
      newRequest.requiresOnDeviceRecognition = true
    }

    let previousTask = recognitionTask
    let previousRequest: SFSpeechAudioBufferRecognitionRequest?

    requestLock.lock()
    previousRequest = recognitionRequest
    recognitionRequest = newRequest
    requestLock.unlock()

    previousRequest?.endAudio()
    previousTask?.finish()

    emitEvent(["type": "sessionRestarted"])

    recognitionTask = localRecognizer.recognitionTask(with: newRequest) { [weak self] result, error in
      DispatchQueue.main.async {
        guard let self = self else { return }
        guard self.taskGeneration == currentGen, self.shouldKeepListening else {
          return
        }

        if let result = result {
          let text = result.bestTranscription.formattedString
          if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            self.receivedWordsInTask = true
            self.consecutiveFailures = 0
          }
          self.emitEvent([
            "type": "result",
            "words": text,
            "isFinal": result.isFinal,
          ])

          if result.isFinal {
            self.rolloverTimer?.invalidate()
            self.rolloverTimer = nil
            self.scheduleRecovery(delay: 0.15)
            return
          }
        }

        if let error = error as NSError? {
          self.handleTaskError(error, generation: currentGen)
        }
      }
    }

    scheduleRolloverTimer(forGeneration: currentGen)
    emitListeningChanged(true)
    return true
  }

  private func finishActiveRecognitionTask(cancelTask: Bool) {
    let oldRequest: SFSpeechAudioBufferRecognitionRequest?
    requestLock.lock()
    oldRequest = recognitionRequest
    recognitionRequest = nil
    requestLock.unlock()

    oldRequest?.endAudio()
    if cancelTask {
      recognitionTask?.cancel()
    } else {
      recognitionTask?.finish()
    }
    recognitionTask = nil
  }

  private func handleTaskError(_ error: NSError, generation: Int) {
    guard taskGeneration == generation, shouldKeepListening else {
      return
    }

    rolloverTimer?.invalidate()
    rolloverTimer = nil

    let desc = error.localizedDescription.lowercased()
    let isOnDeviceMissing = preferOnDevice &&
      !receivedWordsInTask &&
      (error.code == 102 || error.code == 201 || desc.contains("on-device") || desc.contains("offline") || desc.contains("asset"))

    if isOnDeviceMissing {
      preferOnDevice = false
      scheduleRecovery(delay: 0.2)
      return
    }

    if error.code == 1700 {
      shouldKeepListening = false
      emitListeningChanged(false)
      emitAudioContention(
        reason: "Speech recognition permission is not authorized.",
        isScreenCaptured: ContinuousSpeechManager.isScreenCurrentlyCaptured()
      )
      return
    }

    // No-speech timeout (1110) or connection/interruption recovery: seamlessly continue.
    if error.code == 1110 || error.code == 203 || error.code == 301 {
      scheduleRecovery(delay: 0.2)
      return
    }

    consecutiveFailures += 1
    let delay = min(1.2, 0.25 + Double(max(0, consecutiveFailures - 1)) * 0.25)

    if consecutiveFailures >= 3 && !receivedWordsInTask {
      let captured = ContinuousSpeechManager.isScreenCurrentlyCaptured()
      if captured || isRecordingVideo {
        emitAudioContention(
          reason: captured
            ? "Screen recording with microphone active may interfere with speech recognition. Try VoicePrompter's built-in Record button or switch to Manual Speed."
            : "iOS temporarily interrupted speech recognition during recording. Retrying automatically...",
          isScreenCaptured: captured
        )
      }
    }

    scheduleRecovery(delay: delay)
  }

  private func scheduleRolloverTimer(forGeneration generation: Int) {
    rolloverTimer?.invalidate()
    rolloverTimer = Timer.scheduledTimer(withTimeInterval: rolloverIntervalSeconds, repeats: false) { [weak self] _ in
      guard let self = self else { return }
      guard self.shouldKeepListening, !self.isInterrupted, self.taskGeneration == generation else {
        return
      }
      _ = self.rolloverRecognitionTask(rebuildEngineIfNeeded: false)
    }
  }

  private func startWatchdogTimer() {
    watchdogTimer?.invalidate()
    watchdogTimer = Timer.scheduledTimer(withTimeInterval: watchdogIntervalSeconds, repeats: true) { [weak self] _ in
      guard let self = self else { return }
      guard self.shouldKeepListening, !self.isInterrupted, !self.isRestarting else {
        return
      }
      self.silenceLock.lock()
      let lastCallback = self.lastAudioCallbackTime
      self.silenceLock.unlock()
      let now = Date().timeIntervalSince1970
      let audioStalled = lastCallback > 0 && (now - lastCallback) > 4.0
      let needsRecover = self.audioEngine?.isRunning != true || !self.tapInstalled || self.recognitionTask == nil || audioStalled
      if needsRecover {
        _ = ContinuousSpeechManager.configureSharedAudioSession()
        _ = self.rolloverRecognitionTask(rebuildEngineIfNeeded: true)
      }
    }
  }

  private func scheduleRecovery(delay: TimeInterval) {
    guard shouldKeepListening, !isInterrupted, !isRestarting else {
      return
    }
    isRestarting = true
    pendingRecoveryWorkItem?.cancel()

    let workItem = DispatchWorkItem { [weak self] in
      guard let self = self else { return }
      self.isRestarting = false
      guard self.shouldKeepListening, !self.isInterrupted else {
        return
      }
      let rebuildEngine = self.audioEngine?.isRunning != true || !self.tapInstalled
      _ = self.rolloverRecognitionTask(rebuildEngineIfNeeded: rebuildEngine)
    }
    pendingRecoveryWorkItem = workItem
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
  }

  private func invalidateTimers() {
    rolloverTimer?.invalidate()
    rolloverTimer = nil
    watchdogTimer?.invalidate()
    watchdogTimer = nil
  }

  private func registerObservers() {
    let center = NotificationCenter.default
    center.addObserver(
      self,
      selector: #selector(handleAudioInterruption(_:)),
      name: AVAudioSession.interruptionNotification,
      object: AVAudioSession.sharedInstance()
    )
    center.addObserver(
      self,
      selector: #selector(handleRouteChange(_:)),
      name: AVAudioSession.routeChangeNotification,
      object: AVAudioSession.sharedInstance()
    )
    center.addObserver(
      self,
      selector: #selector(handleEngineConfigurationChange(_:)),
      name: .AVAudioEngineConfigurationChange,
      object: nil
    )
    center.addObserver(
      self,
      selector: #selector(handleMediaServicesReset(_:)),
      name: AVAudioSession.mediaServicesWereResetNotification,
      object: nil
    )
    center.addObserver(
      self,
      selector: #selector(handleScreenCapturedDidChange(_:)),
      name: UIScreen.capturedDidChangeNotification,
      object: nil
    )
  }

  @objc private func handleAudioInterruption(_ notification: Notification) {
    guard let userInfo = notification.userInfo,
          let rawType = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
          let type = AVAudioSession.InterruptionType(rawValue: rawType) else {
      return
    }

    DispatchQueue.main.async {
      switch type {
      case .began:
        self.isInterrupted = true
        self.rolloverTimer?.invalidate()
        self.pendingRecoveryWorkItem?.cancel()
        self.emitEvent(["type": "interrupted"])
        self.emitListeningChanged(false)
      case .ended:
        self.isInterrupted = false
        if self.shouldKeepListening {
          self.emitEvent(["type": "recovered"])
          self.scheduleRecovery(delay: 0.35)
        }
      @unknown default:
        break
      }
    }
  }

  @objc private func handleRouteChange(_ notification: Notification) {
    guard let userInfo = notification.userInfo,
          let rawReason = userInfo[AVAudioSessionRouteChangeReasonKey] as? UInt,
          let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason) else {
      return
    }

    switch reason {
    case .newDeviceAvailable, .oldDeviceUnavailable, .categoryChange, .override:
      DispatchQueue.main.async {
        guard self.shouldKeepListening, !self.isInterrupted else { return }
        self.tearDownAudioEngine()
        self.scheduleRecovery(delay: 0.35)
      }
    default:
      break
    }
  }

  @objc private func handleEngineConfigurationChange(_ notification: Notification) {
    DispatchQueue.main.async {
      guard self.shouldKeepListening, !self.isInterrupted else { return }
      self.tearDownAudioEngine()
      self.scheduleRecovery(delay: 0.35)
    }
  }

  @objc private func handleMediaServicesReset(_ notification: Notification) {
    DispatchQueue.main.async {
      self.recognizer = nil
      self.tearDownAudioEngine()
      self.finishActiveRecognitionTask(cancelTask: true)
      if self.shouldKeepListening {
        self.isInterrupted = false
        self.scheduleRecovery(delay: 0.5)
      }
    }
  }

  @objc private func handleScreenCapturedDidChange(_ notification: Notification) {
    DispatchQueue.main.async {
      let captured = ContinuousSpeechManager.isScreenCurrentlyCaptured()
      self.resetSilenceState()
      self.emitEvent([
        "type": "screenCaptureChanged",
        "isCaptured": captured,
      ])
      if self.shouldKeepListening && !self.isInterrupted {
        let workItem = DispatchWorkItem { [weak self] in
          guard let self = self, self.shouldKeepListening, !self.isInterrupted else { return }
          _ = ContinuousSpeechManager.configureSharedAudioSession()
          if self.audioEngine?.isRunning != true || self.recognitionTask == nil {
            _ = self.rolloverRecognitionTask(rebuildEngineIfNeeded: true)
          }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: workItem)
      }
    }
  }

  private func resetSilenceState() {
    silenceLock.lock()
    silentSecondsAccumulator = 0.0
    silenceWarningEmittedForSession = false
    silenceLock.unlock()
  }

  private func inspectAudioBuffer(buffer: AVAudioPCMBuffer) {
    let now = Date().timeIntervalSince1970
    guard let channelData = buffer.floatChannelData else {
      silenceLock.lock()
      lastAudioCallbackTime = now
      silenceLock.unlock()
      return
    }
    let samples = channelData.pointee
    let frameLength = Int(buffer.frameLength)
    guard frameLength > 0 else {
      silenceLock.lock()
      lastAudioCallbackTime = now
      silenceLock.unlock()
      return
    }

    var maxAbs: Float = 0.0
    let step = max(1, buffer.stride)
    var i = 0
    while i < frameLength {
      let v = abs(samples[i])
      if v > maxAbs {
        maxAbs = v
      }
      if maxAbs >= 1e-6 {
        break
      }
      i += step
    }

    let bufferDuration = Double(frameLength) / max(1.0, buffer.format.sampleRate)
    var shouldWarnSilence = false

    silenceLock.lock()
    lastAudioCallbackTime = now
    if maxAbs < 1e-6 {
      silentSecondsAccumulator += bufferDuration
      if silentSecondsAccumulator >= 3.0 && !silenceWarningEmittedForSession {
        silenceWarningEmittedForSession = true
        shouldWarnSilence = true
      }
    } else {
      silentSecondsAccumulator = 0.0
      silenceWarningEmittedForSession = false
    }
    silenceLock.unlock()

    if shouldWarnSilence {
      DispatchQueue.main.async {
        if ContinuousSpeechManager.isScreenCurrentlyCaptured() {
          self.emitAudioContention(
            reason: "System screen recording with microphone turned on may silence speech recognition on iOS. Try VoicePrompter's built-in Record button or switch to Manual Speed.",
            isScreenCaptured: true
          )
        }
      }
    }
  }

  private func emitListeningChanged(_ listening: Bool) {
    emitEvent([
      "type": "listeningChanged",
      "isListening": listening,
    ])
  }

  private func emitAudioContention(reason: String, isScreenCaptured: Bool) {
    emitEvent([
      "type": "audioContention",
      "reason": reason,
      "isScreenCaptured": isScreenCaptured,
    ])
  }

  private func emitEvent(_ payload: [String: Any]) {
    if Thread.isMainThread {
      eventSink?(payload)
    } else {
      DispatchQueue.main.async { [weak self] in
        self?.eventSink?(payload)
      }
    }
  }
}
