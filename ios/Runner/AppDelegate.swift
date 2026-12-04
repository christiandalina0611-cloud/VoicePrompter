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
        ContinuousSpeechManager.fetchScreenCapturedOnMain { captured in
          result(captured)
        }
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
  private let audioQueue = DispatchQueue(
    label: "com.voiceprompter.speech.audio",
    qos: .userInitiated
  )
  private let requestLock = NSLock()
  private let silenceLock = NSLock()

  private var eventSink: FlutterEventSink?
  private var recognizer: SFSpeechRecognizer?
  private var audioEngine: AVAudioEngine?
  private var engineConfigObserver: NSObjectProtocol?
  private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
  private var recognitionTask: SFSpeechRecognitionTask?

  private var tapInstalled = false
  private var shouldKeepListening = false
  private var isInterrupted = false
  private var isRestarting = false
  private var isConfiguringEngine = false
  private var isRecordingVideo = false
  private var preferOnDevice = true
  private var receivedWordsInTask = false
  private var taskGeneration: Int = 0
  private var consecutiveFailures: Int = 0
  private var lastEngineRebuildTime: TimeInterval = 0.0
  private var cachedScreenCaptured = false

  private var rolloverWorkItem: DispatchWorkItem?
  private var pendingRecoveryWorkItem: DispatchWorkItem?
  private var pendingTaskStartWorkItem: DispatchWorkItem?
  private var watchdogTimer: DispatchSourceTimer?

  private var silentSecondsAccumulator: Double = 0.0
  private var silenceWarningEmittedForSession = false
  private var lastAudioCallbackTime: TimeInterval = 0.0

  private let rolloverIntervalSeconds: TimeInterval = 45.0
  private let watchdogIntervalSeconds: TimeInterval = 5.0
  private let minRebuildCooldownSeconds: TimeInterval = 5.0

  override init() {
    super.init()
    ContinuousSpeechManager.fetchScreenCapturedOnMain { [weak self] captured in
      self?.audioQueue.async {
        self?.cachedScreenCaptured = captured
      }
    }
    registerObservers()
  }

  deinit {
    NotificationCenter.default.removeObserver(self)
    if let observer = engineConfigObserver {
      NotificationCenter.default.removeObserver(observer)
      engineConfigObserver = nil
    }
    invalidateTimersAndWorkItems()
    tearDownAudioEngine()
  }

  @discardableResult
  static func configureSharedAudioSession(force: Bool = false) -> Bool {
    let session = AVAudioSession.sharedInstance()
    let currentCategory = session.category
    let currentOptions = session.categoryOptions
    let hasDesiredOptions =
      currentOptions.contains(.mixWithOthers) &&
      currentOptions.contains(.defaultToSpeaker) &&
      currentOptions.contains(.allowBluetoothA2DP)

    if !force && currentCategory == .playAndRecord && hasDesiredOptions {
      return true
    }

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

  static func fetchScreenCapturedOnMain(_ completion: @escaping (Bool) -> Void) {
    let read = {
      let captured = UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .contains { $0.screen.isCaptured }
      completion(captured)
    }
    if Thread.isMainThread {
      read()
    } else {
      DispatchQueue.main.async(execute: read)
    }
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    self.eventSink = events
    ContinuousSpeechManager.fetchScreenCapturedOnMain { [weak self] captured in
      self?.audioQueue.async {
        self?.cachedScreenCaptured = captured
      }
      self?.emitEvent([
        "type": "screenCaptureChanged",
        "isCaptured": captured,
      ])
    }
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
      audioQueue.async {
        self.isRecordingVideo = recording
        DispatchQueue.main.async {
          result(true)
        }
      }
    case "isScreenCaptured":
      ContinuousSpeechManager.fetchScreenCapturedOnMain { [weak self] captured in
        self?.audioQueue.async {
          self?.cachedScreenCaptured = captured
        }
        result(captured)
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func initializeSpeech(result: @escaping FlutterResult) {
    let currentStatus = SFSpeechRecognizer.authorizationStatus()
    if currentStatus == .authorized {
      audioQueue.async {
        let available = self.resolveAvailableRecognizer() != nil
        DispatchQueue.main.async {
          result(available)
        }
      }
      return
    }
    if currentStatus == .denied || currentStatus == .restricted {
      result(false)
      return
    }
    SFSpeechRecognizer.requestAuthorization { [weak self] status in
      if status == .authorized {
        self?.audioQueue.async {
          let available = self?.resolveAvailableRecognizer() != nil
          DispatchQueue.main.async {
            result(available)
          }
        }
      } else {
        DispatchQueue.main.async {
          result(false)
        }
      }
    }
  }

  private func resolveAvailableRecognizer() -> SFSpeechRecognizer? {
    if let existing = recognizer, existing.isAvailable {
      return existing
    }

    var candidates: [Locale] = []
    if let preferred = Locale.preferredLanguages.first {
      candidates.append(Locale(identifier: preferred))
    }
    candidates.append(Locale.current)
    candidates.append(Locale(identifier: "en-US"))

    var fallback: SFSpeechRecognizer?
    for locale in candidates {
      if let candidate = SFSpeechRecognizer(locale: locale) {
        if fallback == nil {
          fallback = candidate
        }
        if candidate.isAvailable {
          recognizer = candidate
          return candidate
        }
      }
    }

    recognizer = fallback
    return recognizer
  }

  private func startListening(result: @escaping FlutterResult) {
    guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
      audioQueue.async {
        self.shouldKeepListening = false
        self.emitListeningChanged(false)
        DispatchQueue.main.async {
          result(false)
        }
      }
      return
    }

    audioQueue.async {
      self.shouldKeepListening = true
      self.isInterrupted = false
      self.isRestarting = false
      self.consecutiveFailures = 0
      self.resetSilenceState()

      let ok = self.startEngineAndTask(allowImmediateRebuild: true)
      if ok {
        self.startWatchdogTimer()
      }
      DispatchQueue.main.async {
        result(ok)
      }
    }
  }

  private func stopListening(result: @escaping FlutterResult) {
    audioQueue.async {
      self.shouldKeepListening = false
      self.isRestarting = false
      self.invalidateTimersAndWorkItems()
      self.taskGeneration += 1
      self.finishActiveRecognitionTask(cancelTask: true)
      self.tearDownAudioEngine()
      self.emitListeningChanged(false)
      DispatchQueue.main.async {
        result(true)
      }
    }
  }

  private func restartSession(result: @escaping FlutterResult) {
    audioQueue.async {
      guard self.shouldKeepListening else {
        DispatchQueue.main.async {
          result(false)
        }
        return
      }
      self.consecutiveFailures = 0
      let ok = self.rolloverRecognitionTask(rebuildEngineIfNeeded: true, allowImmediateRebuild: true)
      DispatchQueue.main.async {
        result(ok)
      }
    }
  }

  private func ensureRunning(result: @escaping FlutterResult) {
    audioQueue.async {
      _ = ContinuousSpeechManager.configureSharedAudioSession()
      guard self.shouldKeepListening, !self.isInterrupted else {
        DispatchQueue.main.async {
          result(false)
        }
        return
      }

      let engineAlive = self.audioEngine?.isRunning == true && self.tapInstalled
      let taskAlive = self.recognitionTask != nil
      if engineAlive && taskAlive {
        self.emitListeningChanged(true)
        DispatchQueue.main.async {
          result(true)
        }
        return
      }

      let ok = self.rolloverRecognitionTask(rebuildEngineIfNeeded: true, allowImmediateRebuild: false)
      DispatchQueue.main.async {
        result(ok)
      }
    }
  }

  private func startEngineAndTask(allowImmediateRebuild: Bool) -> Bool {
    guard ContinuousSpeechManager.configureSharedAudioSession() else {
      emitAudioContention(
        reason: "Unable to activate audio session for live speech tracking.",
        isScreenCaptured: cachedScreenCaptured
      )
      return false
    }

    guard ensureAudioEngineRunning(allowImmediateRebuild: allowImmediateRebuild) else {
      emitAudioContention(
        reason: cachedScreenCaptured
          ? "Screen recording with microphone active may block live voice tracking. Try VoicePrompter's built-in Record button or switch to Manual Speed."
          : "Microphone audio engine could not start while another audio process is active.",
        isScreenCaptured: cachedScreenCaptured
      )
      return false
    }

    return rolloverRecognitionTask(rebuildEngineIfNeeded: false, allowImmediateRebuild: false)
  }

  private func ensureAudioEngineRunning(allowImmediateRebuild: Bool) -> Bool {
    if let engine = audioEngine, engine.isRunning, tapInstalled {
      return true
    }

    if isConfiguringEngine {
      return false
    }

    let now = Date().timeIntervalSince1970
    if !allowImmediateRebuild && lastEngineRebuildTime > 0 && (now - lastEngineRebuildTime) < minRebuildCooldownSeconds {
      return false
    }

    isConfiguringEngine = true
    defer { isConfiguringEngine = false }
    lastEngineRebuildTime = now

    tearDownAudioEngine()
    guard ContinuousSpeechManager.configureSharedAudioSession() else {
      return false
    }

    let engine = AVAudioEngine()
    let inputNode = engine.inputNode
    let hardwareFormat = inputNode.outputFormat(forBus: 0)
    guard hardwareFormat.channelCount > 0 else {
      NSLog("VoicePrompter invalid audio input channel count: \(hardwareFormat.channelCount)")
      return false
    }

    inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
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
      self.silenceLock.lock()
      self.lastAudioCallbackTime = Date().timeIntervalSince1970
      self.silenceLock.unlock()

      self.engineConfigObserver = NotificationCenter.default.addObserver(
        forName: .AVAudioEngineConfigurationChange,
        object: engine,
        queue: nil
      ) { [weak self] _ in
        self?.handleEngineConfigurationChange()
      }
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
    if let observer = engineConfigObserver {
      NotificationCenter.default.removeObserver(observer)
      engineConfigObserver = nil
    }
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
  private func rolloverRecognitionTask(
    rebuildEngineIfNeeded: Bool,
    allowImmediateRebuild: Bool
  ) -> Bool {
    guard shouldKeepListening, !isInterrupted else {
      return false
    }

    if rebuildEngineIfNeeded || audioEngine?.isRunning != true || !tapInstalled {
      guard ensureAudioEngineRunning(allowImmediateRebuild: allowImmediateRebuild) else {
        scheduleRecovery(delay: 0.8)
        return false
      }
    }

    guard let localRecognizer = resolveAvailableRecognizer() else {
      emitListeningChanged(false)
      scheduleRecovery(delay: 1.0)
      return false
    }

    if !localRecognizer.isAvailable {
      emitListeningChanged(false)
      scheduleRecovery(delay: 1.0)
      return false
    }

    taskGeneration += 1
    let currentGen = taskGeneration
    receivedWordsInTask = false

    pendingTaskStartWorkItem?.cancel()
    rolloverWorkItem?.cancel()

    finishActiveRecognitionTask(cancelTask: false)
    emitEvent(["type": "sessionRestarted"])

    let startWorkItem = DispatchWorkItem { [weak self] in
      guard let self = self else { return }
      self.pendingTaskStartWorkItem = nil
      guard self.taskGeneration == currentGen,
            self.shouldKeepListening,
            !self.isInterrupted else {
        return
      }
      guard self.audioEngine?.isRunning == true, self.tapInstalled else {
        self.scheduleRecovery(delay: 0.6)
        return
      }

      let newRequest = SFSpeechAudioBufferRecognitionRequest()
      newRequest.shouldReportPartialResults = true
      newRequest.taskHint = .dictation
      if self.preferOnDevice && localRecognizer.supportsOnDeviceRecognition {
        newRequest.requiresOnDeviceRecognition = true
      }

      self.requestLock.lock()
      self.recognitionRequest = newRequest
      self.requestLock.unlock()

      self.recognitionTask = localRecognizer.recognitionTask(with: newRequest) { [weak self] result, error in
        guard let self = self else { return }
        self.audioQueue.async {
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
              self.rolloverWorkItem?.cancel()
              self.rolloverWorkItem = nil
              self.scheduleRecovery(delay: 0.2)
              return
            }
          }

          if let error = error as NSError? {
            self.handleTaskError(error, generation: currentGen)
          }
        }
      }

      self.scheduleRolloverWorkItem(forGeneration: currentGen)
      self.emitListeningChanged(true)
    }

    pendingTaskStartWorkItem = startWorkItem
    audioQueue.asyncAfter(deadline: .now() + 0.15, execute: startWorkItem)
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

    rolloverWorkItem?.cancel()
    rolloverWorkItem = nil

    let desc = error.localizedDescription.lowercased()
    let isOnDeviceMissing = preferOnDevice &&
      !receivedWordsInTask &&
      (error.code == 102 || error.code == 201 || desc.contains("on-device") || desc.contains("offline") || desc.contains("asset"))

    if isOnDeviceMissing {
      preferOnDevice = false
      scheduleRecovery(delay: 0.25)
      return
    }

    if error.code == 1700 {
      shouldKeepListening = false
      emitListeningChanged(false)
      emitAudioContention(
        reason: "Speech recognition permission is not authorized.",
        isScreenCaptured: cachedScreenCaptured
      )
      return
    }

    if error.code == 1110 || error.code == 203 || error.code == 301 {
      scheduleRecovery(delay: 0.25)
      return
    }

    consecutiveFailures += 1
    let delay = min(1.5, 0.3 + Double(max(0, consecutiveFailures - 1)) * 0.3)

    if consecutiveFailures >= 3 && !receivedWordsInTask {
      if cachedScreenCaptured || isRecordingVideo {
        emitAudioContention(
          reason: cachedScreenCaptured
            ? "Screen recording with microphone active may interfere with speech recognition. Try VoicePrompter's built-in Record button or switch to Manual Speed."
            : "iOS temporarily interrupted speech recognition during recording. Retrying automatically...",
          isScreenCaptured: cachedScreenCaptured
        )
      }
    }

    scheduleRecovery(delay: delay)
  }

  private func scheduleRolloverWorkItem(forGeneration generation: Int) {
    rolloverWorkItem?.cancel()
    let item = DispatchWorkItem { [weak self] in
      guard let self = self else { return }
      guard self.shouldKeepListening, !self.isInterrupted, self.taskGeneration == generation else {
        return
      }
      _ = self.rolloverRecognitionTask(rebuildEngineIfNeeded: false, allowImmediateRebuild: false)
    }
    rolloverWorkItem = item
    audioQueue.asyncAfter(deadline: .now() + rolloverIntervalSeconds, execute: item)
  }

  private func startWatchdogTimer() {
    watchdogTimer?.cancel()
    let timer = DispatchSource.makeTimerSource(queue: audioQueue)
    timer.schedule(
      deadline: .now() + watchdogIntervalSeconds,
      repeating: watchdogIntervalSeconds
    )
    timer.setEventHandler { [weak self] in
      guard let self = self else { return }
      guard self.shouldKeepListening,
            !self.isInterrupted,
            !self.isRestarting,
            !self.isConfiguringEngine,
            self.pendingTaskStartWorkItem == nil else {
        return
      }

      let now = Date().timeIntervalSince1970
      if self.lastEngineRebuildTime > 0 && (now - self.lastEngineRebuildTime) < self.minRebuildCooldownSeconds {
        return
      }

      let needsRecover = self.audioEngine?.isRunning != true || !self.tapInstalled || self.recognitionTask == nil
      if needsRecover {
        _ = ContinuousSpeechManager.configureSharedAudioSession()
        _ = self.rolloverRecognitionTask(rebuildEngineIfNeeded: true, allowImmediateRebuild: false)
      }
    }
    watchdogTimer = timer
    timer.resume()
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
      _ = self.rolloverRecognitionTask(
        rebuildEngineIfNeeded: rebuildEngine,
        allowImmediateRebuild: false
      )
    }
    pendingRecoveryWorkItem = workItem
    audioQueue.asyncAfter(deadline: .now() + delay, execute: workItem)
  }

  private func invalidateTimersAndWorkItems() {
    rolloverWorkItem?.cancel()
    rolloverWorkItem = nil
    pendingRecoveryWorkItem?.cancel()
    pendingRecoveryWorkItem = nil
    pendingTaskStartWorkItem?.cancel()
    pendingTaskStartWorkItem = nil
    watchdogTimer?.cancel()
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

    audioQueue.async {
      switch type {
      case .began:
        self.isInterrupted = true
        self.isRestarting = false
        self.rolloverWorkItem?.cancel()
        self.pendingRecoveryWorkItem?.cancel()
        self.pendingTaskStartWorkItem?.cancel()
        self.pendingTaskStartWorkItem = nil
        self.emitEvent(["type": "interrupted"])
        self.emitListeningChanged(false)
      case .ended:
        self.isInterrupted = false
        if self.shouldKeepListening {
          self.emitEvent(["type": "recovered"])
          self.scheduleRecovery(delay: 0.45)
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

    // Only rebuild for physical audio device changes; ignore .categoryChange / .override
    // so AVAudioSession configuration never triggers a rebuild loop.
    switch reason {
    case .newDeviceAvailable, .oldDeviceUnavailable:
      audioQueue.async {
        guard self.shouldKeepListening, !self.isInterrupted, !self.isConfiguringEngine else {
          return
        }
        let now = Date().timeIntervalSince1970
        if self.lastEngineRebuildTime > 0 && (now - self.lastEngineRebuildTime) < self.minRebuildCooldownSeconds {
          return
        }
        self.tearDownAudioEngine()
        self.scheduleRecovery(delay: 0.45)
      }
    default:
      break
    }
  }

  private func handleEngineConfigurationChange() {
    audioQueue.async {
      guard self.shouldKeepListening, !self.isInterrupted, !self.isConfiguringEngine else {
        return
      }
      if self.audioEngine?.isRunning == true {
        return
      }
      let now = Date().timeIntervalSince1970
      if self.lastEngineRebuildTime > 0 && (now - self.lastEngineRebuildTime) < self.minRebuildCooldownSeconds {
        return
      }
      self.tearDownAudioEngine()
      self.scheduleRecovery(delay: 0.45)
    }
  }

  @objc private func handleMediaServicesReset(_ notification: Notification) {
    audioQueue.async {
      self.recognizer = nil
      self.lastEngineRebuildTime = 0.0
      self.tearDownAudioEngine()
      self.finishActiveRecognitionTask(cancelTask: true)
      if self.shouldKeepListening {
        self.isInterrupted = false
        self.scheduleRecovery(delay: 0.6)
      }
    }
  }

  @objc private func handleScreenCapturedDidChange(_ notification: Notification) {
    ContinuousSpeechManager.fetchScreenCapturedOnMain { [weak self] captured in
      guard let self = self else { return }
      self.audioQueue.async {
        self.cachedScreenCaptured = captured
        self.resetSilenceState()
        self.emitEvent([
          "type": "screenCaptureChanged",
          "isCaptured": captured,
        ])
        if self.shouldKeepListening && !self.isInterrupted {
          self.audioQueue.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self = self, self.shouldKeepListening, !self.isInterrupted else { return }
            _ = ContinuousSpeechManager.configureSharedAudioSession()
            if self.audioEngine?.isRunning != true || self.recognitionTask == nil {
              _ = self.rolloverRecognitionTask(rebuildEngineIfNeeded: true, allowImmediateRebuild: false)
            }
          }
        }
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
      audioQueue.async {
        if self.cachedScreenCaptured {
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
