//
//  SmartTypingService.swift
//  Caffee
//

import Carbon
import Defaults
import Foundation
import Observation

/// Nonisolated hook invoked from `InputProcessor` during typing.
protocol SmartTypingHook: AnyObject {
  var isSmartGlideEnabled: Bool { get }
  var isEnglishTelexAutoFixEnabled: Bool { get }

  func contextPreviousWord(for appBundleId: String) -> String?
  func contextForGraph(for appBundleId: String) -> GraphContext
  func matchRule(
    wordOutput: String,
    rawKeys: String,
    appBundleId: String,
    previousWord: String?
  ) -> SmartRuleMatch?
  func matchAutoFix(
    wordOutput: String,
    rawKeys: String,
    interKeyDeltasMs: [UInt16],
    appBundleId: String,
    previousWord: String?,
    graphContext: GraphContext
  ) -> SmartRuleMatch?
  func matchEnglishTelexAutoFix(
    wordOutput: String,
    rawKeys: String,
    appBundleId: String
  ) -> SmartRuleMatch?

  func noteToggleToRaw(beforeRaw: String, beforeOutput: String, afterOutput: String)
  func noteBackspace(
    currentRaw: String,
    currentOutput: String,
    isRestoringPreviousWord: Bool,
    appBundleId: String
  )
  func noteWordDeletedToEmpty(appBundleId: String)
  func noteOptionBackspace(raw: String, output: String, appBundleId: String)
  func noteWordCommitted(raw: String, output: String, boundary: Character, appBundleId: String)
  func noteHardReset()
  func noteAppChanged()
  func noteAutoApplied(ruleId: UUID)
  func noteAutoApplied(source: SmartAutoFixSource)
  func noteAutoUndone(ruleId: UUID)
  func noteAutoUndone(source: SmartAutoFixSource, originalWord: String, appBundleId: String)
}

/// Nonisolated runtime bridge connecting `InputProcessor` (RAM hot path) to `SmartLearningStore`.
final class SmartTypingController: SmartTypingHook, @unchecked Sendable {
  private let lock = NSLock()
  private let detector: CorrectionDetector
  private let ruleEngine = SmartRuleEngine()
  private let store: SmartLearningStore
  private var graphDecoder: ContextGraphDecoder?
  private var englishTelexEngine: EnglishTelexAutoFixEngine?

  private var mode: SmartLearningMode = .off
  private var contextGraphMode: ContextGraphMode = .balanced
  private var excludedApps: Set<String> = []
  private var engineConfig = EngineConfig()
  private var autoFixTelexToneOrder = true
  private var autoFixEnglishTelex = false
  private var typingMethod: TypingMethods = .telex
  private var isQwertyLayout = true
  private var personalFeedback = PersonalGraphFeedback.empty
  private var sessionUndoCountsByPair: [String: Int] = [:]
  private var sessionUndoCountsByTrigger: [String: Int] = [:]
  private var recentGraphTraces: [String] = []
  private static let maxTraceEntries = 20

  var onStoreMutated: (@Sendable () -> Void)?

  init(
    store: SmartLearningStore,
    clock: @escaping () -> Date = Date.init,
    languageModel: CompactTrigramLM? = CompactTrigramLM.loadBundled(),
    graphParameters: ContextGraphParameters = .default,
    englishTelexEngine: EnglishTelexAutoFixEngine? = nil
  ) {
    self.store = store
    self.detector = CorrectionDetector(clock: clock)
    if let lm = languageModel {
      self.graphDecoder = ContextGraphDecoder(lm: lm, parameters: graphParameters)
    }
    self.englishTelexEngine =
      englishTelexEngine ?? EnglishTelexAutoFixEngine.loadBundled(languageModel: languageModel)
  }

  var isSmartGlideEnabled: Bool {
    lock.withLock { mode == .smartGlide }
  }

  var isEnglishTelexAutoFixEnabled: Bool {
    lock.withLock {
      autoFixEnglishTelex && typingMethod == .telex && englishTelexEngine != nil
    }
  }

  var isEnglishTelexLoaded: Bool {
    lock.withLock { englishTelexEngine != nil }
  }

  var englishTelexWordCount: Int {
    lock.withLock { englishTelexEngine?.wordCount ?? 0 }
  }

  var isContextGraphLoaded: Bool {
    lock.withLock { graphDecoder != nil }
  }

  var graphModelSummary: String {
    lock.withLock {
      guard let lm = graphDecoder?.lm else { return "chưa nạp" }
      return "\(lm.vocabCount) từ · \(lm.bigramCount) 2-gram · \(lm.trigramCount) 3-gram"
    }
  }

  func snapshotRecentGraphTraces() -> [String] {
    lock.withLock { recentGraphTraces }
  }

  func updateSettings(
    mode: SmartLearningMode,
    excludedApps: Set<String>,
    engineConfig: EngineConfig,
    autoFixTelexToneOrder: Bool = true,
    typingMethod: TypingMethods = .telex,
    contextGraphMode: ContextGraphMode? = nil,
    isQwertyLayout: Bool? = nil,
    autoFixEnglishTelex: Bool? = nil
  ) {
    lock.withLock {
      self.mode = mode
      self.excludedApps = excludedApps
      self.engineConfig = engineConfig
      self.autoFixTelexToneOrder = autoFixTelexToneOrder
      self.typingMethod = typingMethod
      if let contextGraphMode {
        self.contextGraphMode = contextGraphMode
      }
      if let isQwertyLayout {
        self.isQwertyLayout = isQwertyLayout
      }
      if let autoFixEnglishTelex {
        self.autoFixEnglishTelex = autoFixEnglishTelex
      }
      if mode == .off {
        detector.noteHardReset()
      }
    }
  }

  func replaceRules(_ rules: [SmartRule]) {
    lock.withLock {
      ruleEngine.replaceRules(rules)
    }
  }

  func replacePersonalFeedback(_ feedback: PersonalGraphFeedback) {
    lock.withLock {
      self.personalFeedback = feedback
    }
  }

  func contextPreviousWord(for appBundleId: String) -> String? {
    lock.withLock {
      guard mode != .off else { return nil }
      return detector.currentContextPreviousWord(for: appBundleId)
    }
  }

  func contextForGraph(for appBundleId: String) -> GraphContext {
    lock.withLock {
      guard mode != .off else {
        return GraphContext(
          prev2: nil, prev1: nil, atSentenceStart: false, appBundleId: appBundleId)
      }
      return detector.currentGraphContext(for: appBundleId)
    }
  }

  func matchRule(
    wordOutput: String,
    rawKeys: String,
    appBundleId: String,
    previousWord: String?
  ) -> SmartRuleMatch? {
    let ctx = contextForGraph(for: appBundleId)
    return matchAutoFix(
      wordOutput: wordOutput,
      rawKeys: rawKeys,
      interKeyDeltasMs: [],
      appBundleId: appBundleId,
      previousWord: previousWord,
      graphContext: ctx
    )
  }

  func matchEnglishTelexAutoFix(
    wordOutput: String,
    rawKeys: String,
    appBundleId: String
  ) -> SmartRuleMatch? {
    lock.withLock {
      matchEnglishTelexLocked(
        wordOutput: wordOutput,
        rawKeys: rawKeys,
        appBundleId: appBundleId
      )
    }
  }

  private func matchEnglishTelexLocked(
    wordOutput: String,
    rawKeys: String,
    appBundleId: String
  ) -> SmartRuleMatch? {
    guard autoFixEnglishTelex, typingMethod == .telex, let engine = englishTelexEngine else {
      return nil
    }
    guard !PrivacyGate.isExcludedApp(appBundleId, userExcluded: excludedApps) else { return nil }
    guard
      let restored = engine.match(
        wordOutput: wordOutput,
        rawKeys: rawKeys,
        typingMethod: typingMethod,
        engineConfig: engineConfig
      )
    else { return nil }

    let pairKey = PersonalGraphFeedback.pairKey(trigger: wordOutput, replacement: restored)
    if personalFeedback.suppressedPairs.contains(pairKey) {
      return nil
    }
    appendTraceLocked("EN3K \(wordOutput) -> \(restored)")
    return SmartRuleMatch(
      ruleId: nil,
      replacementText: restored,
      source: .englishTelexDict(trigger: wordOutput, replacement: restored)
    )
  }

  func matchAutoFix(
    wordOutput: String,
    rawKeys: String,
    interKeyDeltasMs: [UInt16],
    appBundleId: String,
    previousWord: String?,
    graphContext: GraphContext
  ) -> SmartRuleMatch? {
    lock.withLock {
      guard !PrivacyGate.isExcludedApp(appBundleId, userExcluded: excludedApps) else { return nil }

      // Priority 1: Explicit user-approved / manual Smart Rules ALWAYS win (when Smart Glide is on)
      if mode == .smartGlide,
        let ruleMatch = ruleEngine.match(
          wordOutput: wordOutput,
          rawKeys: rawKeys,
          appBundleId: appBundleId,
          previousWord: previousWord
        )
      {
        return ruleMatch
      }

      // Priority 2: Deterministic 3,000 common English words in Telex (works standalone when enabled)
      if let englishMatch = matchEnglishTelexLocked(
        wordOutput: wordOutput,
        rawKeys: rawKeys,
        appBundleId: appBundleId
      ) {
        return englishMatch
      }

      guard mode == .smartGlide else { return nil }

      // Priority 2 & 3: 2-word Probabilistic Context Graph (includes Personal Undo Suppression)
      if contextGraphMode != .off, let decoder = graphDecoder {
        let obs = WordObservation(
          wordOutput: wordOutput,
          rawKeys: rawKeys,
          interKeyDeltasMs: interKeyDeltasMs,
          typingMethod: typingMethod,
          engineConfig: engineConfig,
          isQwertyLayout: isQwertyLayout
        )
        let decision = decoder.decode(
          observation: obs,
          context: graphContext,
          mode: contextGraphMode,
          feedback: personalFeedback
        )
        if let replacement = decision.replacementText, let channel = decision.channel {
          let pct = Int((decision.confidence * 100).rounded())
          appendTraceLocked(
            "FIX \(wordOutput) -> \(replacement) (\(pct)%, \(channel.rawValue), real=\(decision.isRealWordFix))"
          )
          return SmartRuleMatch(
            ruleId: nil,
            replacementText: replacement,
            source: .contextGraph(
              trigger: wordOutput,
              replacement: replacement,
              confidence: decision.confidence,
              channel: channel,
              isRealWordFix: decision.isRealWordFix
            )
          )
        }
        // Fallback rescue for explicit Telex early-tone rollover (`lfa`, `thfi`, `ngfay`) if user enabled toggle
        if autoFixTelexToneOrder, typingMethod == .telex,
          let rescued = TypoClassifier.resolveTelexEarlyTone(wordOutput, config: engineConfig)
        {
          let pairKey = PersonalGraphFeedback.pairKey(trigger: wordOutput, replacement: rescued)
          if !personalFeedback.suppressedPairs.contains(pairKey)
            && !personalFeedback.suppressedTriggers.contains(
              CompactTrigramLM.canonicalize(wordOutput))
          {
            return SmartRuleMatch(ruleId: nil, replacementText: rescued, source: .telexHeuristic)
          }
        }
        return nil
      }

      // Legacy fallback when Context Graph is off or model unavailable
      if autoFixTelexToneOrder, typingMethod == .telex,
        let rescued = TypoClassifier.resolveTelexEarlyTone(wordOutput, config: engineConfig)
      {
        return SmartRuleMatch(ruleId: nil, replacementText: rescued, source: .telexHeuristic)
      }
      return nil
    }
  }

  func noteToggleToRaw(beforeRaw: String, beforeOutput: String, afterOutput: String) {
    lock.withLock {
      guard mode != .off else { return }
      detector.noteToggleToRaw(
        beforeRaw: beforeRaw, beforeOutput: beforeOutput, afterOutput: afterOutput)
    }
  }

  func noteBackspace(
    currentRaw: String,
    currentOutput: String,
    isRestoringPreviousWord: Bool,
    appBundleId: String
  ) {
    lock.withLock {
      guard mode != .off else { return }
      detector.noteBackspace(
        currentRaw: currentRaw,
        currentOutput: currentOutput,
        isRestoringPreviousWord: isRestoringPreviousWord,
        appBundleId: appBundleId
      )
    }
  }

  func noteWordDeletedToEmpty(appBundleId: String) {
    lock.withLock {
      guard mode != .off else { return }
      detector.noteWordDeletedToEmpty(appBundleId: appBundleId)
    }
  }

  func noteOptionBackspace(raw: String, output: String, appBundleId: String) {
    lock.withLock {
      guard mode != .off else { return }
      detector.noteOptionBackspace(raw: raw, output: output, appBundleId: appBundleId)
    }
  }

  func noteWordCommitted(raw: String, output: String, boundary: Character, appBundleId: String) {
    let (classified, cleanOovToken): (ClassifiedCorrection?, String?) = lock.withLock {
      guard mode != .off else { return (nil, nil) }
      let event = detector.noteWordCommitted(
        raw: raw,
        output: output,
        boundary: boundary,
        appBundleId: appBundleId
      )
      if let event {
        let cls = TypoClassifier.classify(
          event,
          excludedApps: excludedApps,
          engineConfig: engineConfig,
          typingMethod: typingMethod
        )
        return (cls, nil)
      }

      // Personal vocabulary delta (Zero-Diary: single OOV token only, never sentences)
      var oovCandidate: String?
      if let decoder = graphDecoder,
        !PrivacyGate.isExcludedApp(appBundleId, userExcluded: excludedApps),
        output.count >= 3,
        output == output.lowercased(),
        PrivacyGate.isSafeWordToken(output),
        decoder.lm.tokenId(for: output) == nil
      {
        oovCandidate = CompactTrigramLM.canonicalize(output)
      }
      return (nil, oovCandidate)
    }

    if let classified {
      let store = self.store
      let notify = lock.withLock { onStoreMutated }
      Task.detached(priority: .utility) {
        await store.record(classified)
        notify?()
      }
    } else if let cleanOovToken {
      let store = self.store
      Task.detached(priority: .background) {
        await store.recordCleanPersonalToken(cleanOovToken)
      }
    }
  }

  func noteHardReset() {
    lock.withLock {
      detector.noteHardReset()
    }
  }

  func noteAppChanged() {
    lock.withLock {
      detector.noteAppChanged()
    }
  }

  func noteAutoApplied(ruleId: UUID) {
    noteAutoApplied(source: .rule(ruleId))
  }

  func noteAutoApplied(source: SmartAutoFixSource) {
    let store = self.store
    let notify = lock.withLock { onStoreMutated }
    switch source {
    case .rule(let ruleId):
      Task.detached(priority: .utility) {
        await store.incrementApplied(ruleId: ruleId)
        notify?()
      }
    case .contextGraph, .englishTelexDict:
      Task.detached(priority: .utility) {
        await store.recordGraphAutoApplied()
        notify?()
      }
    case .telexHeuristic:
      break
    }
  }

  func noteAutoUndone(ruleId: UUID) {
    let store = self.store
    let notify = lock.withLock { onStoreMutated }
    Task.detached(priority: .utility) {
      await store.incrementUndo(ruleId: ruleId)
      notify?()
    }
  }

  func noteAutoUndone(source: SmartAutoFixSource, originalWord: String, appBundleId: String) {
    lock.withLock {
      detector.noteAutoFixUndone(restoredOriginalWord: originalWord, appBundleId: appBundleId)
    }
    switch source {
    case .rule(let ruleId):
      noteAutoUndone(ruleId: ruleId)
    case .contextGraph(let trigger, let replacement, _, let channel, let isRealWordFix):
      let minUndos = isRealWordFix ? 1 : Self.minUndosToSuppress(for: channel)
      let pairKey = PersonalGraphFeedback.pairKey(trigger: trigger, replacement: replacement)
      let trigCanon = CompactTrigramLM.canonicalize(trigger)

      // Update in-memory feedback immediately so the very next word respects the undo
      lock.withLock {
        let pairCount = (sessionUndoCountsByPair[pairKey] ?? 0) + 1
        sessionUndoCountsByPair[pairKey] = pairCount
        if pairCount >= minUndos {
          personalFeedback.suppressedPairs.insert(pairKey)
        }
        let trigCount = (sessionUndoCountsByTrigger[trigCanon] ?? 0) + 1
        sessionUndoCountsByTrigger[trigCanon] = trigCount
        if trigCount >= 2 {
          personalFeedback.suppressedTriggers.insert(trigCanon)
        }
        appendTraceLocked(
          "UNDO \(trigger) -> \(replacement) (\(channel.rawValue), count=\(pairCount)/\(minUndos))")
      }

      let store = self.store
      let notify = lock.withLock { onStoreMutated }
      Task.detached(priority: .utility) {
        await store.recordGraphUndo(
          trigger: trigger,
          replacement: replacement,
          minUndosToSuppress: minUndos
        )
        notify?()
      }
    case .englishTelexDict(let trigger, let replacement):
      let pairKey = PersonalGraphFeedback.pairKey(trigger: trigger, replacement: replacement)
      lock.withLock {
        let pairCount = (sessionUndoCountsByPair[pairKey] ?? 0) + 1
        sessionUndoCountsByPair[pairKey] = pairCount
        personalFeedback.suppressedPairs.insert(pairKey)
        appendTraceLocked("UNDO EN3K \(trigger) -> \(replacement)")
      }
      let store = self.store
      let notify = lock.withLock { onStoreMutated }
      Task.detached(priority: .utility) {
        await store.recordGraphUndo(
          trigger: trigger,
          replacement: replacement,
          minUndosToSuppress: 1
        )
        notify?()
      }
    case .telexHeuristic:
      break
    }
  }

  private static func minUndosToSuppress(for channel: LatticeChannel) -> Int {
    switch channel {
    case .repeatCollapse, .markReorder, .transposition:
      return 2
    default:
      return 1
    }
  }

  private func appendTraceLocked(_ entry: String) {
    recentGraphTraces.append(entry)
    if recentGraphTraces.count > Self.maxTraceEntries {
      recentGraphTraces.removeFirst(recentGraphTraces.count - Self.maxTraceEntries)
    }
  }
}

/// UI-facing service managing Smart Learning preferences, rules, and review panel state.
@MainActor
@Observable
final class SmartTypingService {
  let store: SmartLearningStore
  let controller: SmartTypingController

  var mode: SmartLearningMode {
    didSet {
      guard mode != oldValue else { return }
      Defaults[.smartLearningMode] = mode
      syncControllerSettings()
    }
  }

  var retentionDays: Int {
    didSet {
      guard retentionDays != oldValue else { return }
      Defaults[.smartRetentionDays] = retentionDays
      if mode != .off {
        Task {
          await store.pruneExpired(retentionDays: retentionDays)
          await refresh()
        }
      }
    }
  }

  var excludedApps: Set<String> {
    didSet {
      guard excludedApps != oldValue else { return }
      Defaults[.smartExcludedApps] = Array(excludedApps).sorted()
      syncControllerSettings()
    }
  }

  var autoFixTelexToneOrder: Bool {
    didSet {
      guard autoFixTelexToneOrder != oldValue else { return }
      Defaults[.smartFixTelexToneOrder] = autoFixTelexToneOrder
      syncControllerSettings()
    }
  }

  var autoFixEnglishTelex: Bool {
    didSet {
      guard autoFixEnglishTelex != oldValue else { return }
      Defaults[.smartAutoFixEnglishTelex] = autoFixEnglishTelex
      syncControllerSettings()
    }
  }

  var isEnglishTelexLoaded: Bool {
    controller.isEnglishTelexLoaded
  }

  var englishTelexWordCount: Int {
    controller.englishTelexWordCount
  }

  var contextGraphMode: ContextGraphMode {
    didSet {
      guard contextGraphMode != oldValue else { return }
      Defaults[.smartContextGraphMode] = contextGraphMode
      syncControllerSettings()
    }
  }

  var isContextGraphLoaded: Bool {
    controller.isContextGraphLoaded
  }

  var graphModelSummary: String {
    controller.graphModelSummary
  }

  var selectedWindow: SmartTimeWindow = .month {
    didSet {
      guard selectedWindow != oldValue else { return }
      Task { await refresh() }
    }
  }

  var suggestions: [CorrectionSuggestion] = []
  var rules: [SmartRule] = []
  var stats: SmartSummaryStats = .empty
  var rawBuckets: [DailyBucketRow] = []

  @ObservationIgnored private var engineConfig = EngineConfig()
  @ObservationIgnored private var typingMethod: TypingMethods = .telex
  @ObservationIgnored private var isQwertyLayout = true
  @ObservationIgnored private var started = false
  @ObservationIgnored private var pendingRefreshTask: Task<Void, Never>?
  @ObservationIgnored private var inputSourceObserver: NSObjectProtocol?

  init(store: SmartLearningStore = SmartLearningStore()) {
    self.store = store
    self.controller = SmartTypingController(store: store)
    self.mode = Defaults[.smartLearningMode]
    self.retentionDays = Defaults[.smartRetentionDays]
    self.excludedApps = Set(Defaults[.smartExcludedApps])
    self.autoFixTelexToneOrder = Defaults[.smartFixTelexToneOrder]
    self.autoFixEnglishTelex = Defaults[.smartAutoFixEnglishTelex]
    self.contextGraphMode = Defaults[.smartContextGraphMode]
    syncControllerSettings()

    self.controller.onStoreMutated = { [weak self] in
      Task { @MainActor [weak self] in
        self?.scheduleDebouncedRefresh()
      }
    }
  }

  func start() {
    guard !started else { return }
    started = true
    refreshKeyboardLayoutType()
    inputSourceObserver = DistributedNotificationCenter.default().addObserver(
      forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.refreshKeyboardLayoutType()
      }
    }
    Task {
      if mode != .off {
        await store.pruneExpired(retentionDays: retentionDays)
      }
      await refresh()
    }
  }

  private func refreshKeyboardLayoutType() {
    var qwerty = true
    if let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
      let ptr = TISGetInputSourceProperty(source, kTISPropertyInputSourceID)
    {
      let id = (Unmanaged<CFString>.fromOpaque(ptr).takeUnretainedValue() as String).lowercased()
      let nonQwertyMarkers = [
        "dvorak", "colemak", "azerty", "french", "german", "qwertz", "bepo", "workman",
      ]
      if nonQwertyMarkers.contains(where: { id.contains($0) }) {
        qwerty = false
      }
    }
    if isQwertyLayout != qwerty {
      isQwertyLayout = qwerty
      syncControllerSettings()
    }
  }

  func syncEngineConfig(_ config: EngineConfig) {
    engineConfig = config
    syncControllerSettings()
  }

  func syncTypingMethod(_ method: TypingMethods) {
    typingMethod = method
    syncControllerSettings()
  }

  func refresh() async {
    let windowDays = selectedWindow.rawValue
    let loadedRules = await store.fetchRules()
    let loadedSuggestions = await store.suggestions(windowDays: windowDays, minCount: 2)
    let loadedStats = await store.summaryStats(windowDays: windowDays, minCount: 2)
    let loadedFeedback = await store.fetchPersonalGraphFeedback()

    rules = loadedRules
    suggestions = loadedSuggestions
    stats = loadedStats
    controller.replaceRules(loadedRules)
    controller.replacePersonalFeedback(loadedFeedback)
  }

  func approveSuggestion(
    _ suggestion: CorrectionSuggestion,
    scope: RuleScope = .allApps,
    requiredPreviousWords: Set<String> = []
  ) async {
    let rule = SmartRule(
      id: UUID(),
      triggerOutput: suggestion.triggerOutput,
      triggerRaw: suggestion.triggerRaw,
      replacement: suggestion.replacement,
      category: suggestion.category,
      scope: scope,
      requiredPreviousWords: Set(requiredPreviousWords.map { $0.lowercased() }),
      isEnabled: true,
      createdAt: Date(),
      appliedCount: 0,
      undoCount: 0
    )
    await store.saveRule(rule)
    await refresh()
  }

  func dismissSuggestion(_ suggestion: CorrectionSuggestion) async {
    await store.dismissSuggestion(key: suggestion.id)
    await refresh()
  }

  func addManualRule(
    triggerOutput: String,
    triggerRaw: String?,
    replacement: String,
    category: CorrectionCategory = .manual,
    scope: RuleScope = .allApps,
    requiredPreviousWords: Set<String> = []
  ) async {
    let trimmedTrigger = triggerOutput.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let trimmedReplacement = replacement.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedTrigger.isEmpty, !trimmedReplacement.isEmpty else { return }

    let cleanedRaw = triggerRaw?
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
    let rule = SmartRule(
      id: UUID(),
      triggerOutput: trimmedTrigger,
      triggerRaw: (cleanedRaw?.isEmpty == false) ? cleanedRaw : nil,
      replacement: trimmedReplacement,
      category: category,
      scope: scope,
      requiredPreviousWords: Set(
        requiredPreviousWords
          .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
          .filter { !$0.isEmpty }
      ),
      isEnabled: true,
      createdAt: Date(),
      appliedCount: 0,
      undoCount: 0
    )
    await store.saveRule(rule)
    await refresh()
  }

  func toggleRule(id: UUID) async {
    guard var rule = rules.first(where: { $0.id == id }) else { return }
    rule.isEnabled.toggle()
    await store.saveRule(rule)
    await refresh()
  }

  func updateRule(_ rule: SmartRule) async {
    let trimmedTrigger = rule.triggerOutput.trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
    let trimmedReplacement = rule.replacement.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedTrigger.isEmpty, !trimmedReplacement.isEmpty else { return }

    let cleanedRaw = rule.triggerRaw?
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
    let cleanedPrev = Set(
      rule.requiredPreviousWords
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        .filter { !$0.isEmpty }
    )
    let sanitized = SmartRule(
      id: rule.id,
      triggerOutput: trimmedTrigger,
      triggerRaw: (cleanedRaw?.isEmpty == false) ? cleanedRaw : nil,
      replacement: trimmedReplacement,
      category: rule.category,
      scope: rule.scope,
      requiredPreviousWords: cleanedPrev,
      isEnabled: rule.isEnabled,
      createdAt: rule.createdAt,
      appliedCount: rule.appliedCount,
      undoCount: rule.undoCount
    )
    await store.saveRule(sanitized)
    await refresh()
  }

  func deleteRule(id: UUID) async {
    await store.deleteRule(id: id)
    await refresh()
  }

  func exportRulesData(format: SmartRulesExportFormat) throws -> Data {
    try SmartRulesCodec.encode(rules, format: format)
  }

  @discardableResult
  func importRules(
    _ items: [ExportedSmartRule],
    strategy: SmartRulesImportStrategy
  ) async -> SmartRulesImportResult {
    let merged = SmartRulesCodec.merge(imported: items, into: rules, strategy: strategy)
    if strategy == .replaceAll {
      await store.replaceAllRules(merged.finalRules)
    } else if !merged.toUpsert.isEmpty {
      await store.saveRules(merged.toUpsert)
    }
    await refresh()
    return merged.result
  }

  func loadRawBuckets() async {
    rawBuckets = await store.fetchRecentBuckets(limit: 200)
  }

  func clearGraphSuppressions() async {
    await store.clearGraphSuppressions()
    await refresh()
  }

  func wipeObservations() async {
    await store.wipeObservations()
    rawBuckets = []
    await refresh()
  }

  func wipeEverything() async {
    await store.wipeEverything()
    rawBuckets = []
    await refresh()
  }

  func addExcludedApp(_ bundleId: String) {
    excludedApps.insert(bundleId)
  }

  func removeExcludedApp(_ bundleId: String) {
    excludedApps.remove(bundleId)
  }

  private func syncControllerSettings() {
    controller.updateSettings(
      mode: mode,
      excludedApps: excludedApps,
      engineConfig: engineConfig,
      autoFixTelexToneOrder: autoFixTelexToneOrder,
      typingMethod: typingMethod,
      contextGraphMode: contextGraphMode,
      isQwertyLayout: isQwertyLayout,
      autoFixEnglishTelex: autoFixEnglishTelex
    )
  }

  private func scheduleDebouncedRefresh() {
    pendingRefreshTask?.cancel()
    pendingRefreshTask = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(350))
      guard !Task.isCancelled else { return }
      await self?.refresh()
    }
  }
}
