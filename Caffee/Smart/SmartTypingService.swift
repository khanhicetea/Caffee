//
//  SmartTypingService.swift
//  Caffee
//

import Defaults
import Foundation
import Observation

/// Nonisolated hook invoked from `InputProcessor` during typing.
protocol SmartTypingHook: AnyObject {
  var isSmartGlideEnabled: Bool { get }

  func contextPreviousWord(for appBundleId: String) -> String?
  func matchRule(
    wordOutput: String,
    rawKeys: String,
    appBundleId: String,
    previousWord: String?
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
  func noteAutoUndone(ruleId: UUID)
}

/// Nonisolated runtime bridge connecting `InputProcessor` (RAM hot path) to `SmartLearningStore`.
final class SmartTypingController: SmartTypingHook, @unchecked Sendable {
  private let lock = NSLock()
  private let detector: CorrectionDetector
  private let ruleEngine = SmartRuleEngine()
  private let store: SmartLearningStore

  private var mode: SmartLearningMode = .off
  private var excludedApps: Set<String> = []
  private var engineConfig = EngineConfig()
  private var autoFixTelexToneOrder = true
  private var typingMethod: TypingMethods = .telex

  var onStoreMutated: (@Sendable () -> Void)?

  init(store: SmartLearningStore, clock: @escaping () -> Date = Date.init) {
    self.store = store
    self.detector = CorrectionDetector(clock: clock)
  }

  var isSmartGlideEnabled: Bool {
    lock.withLock { mode == .smartGlide }
  }

  func updateSettings(
    mode: SmartLearningMode,
    excludedApps: Set<String>,
    engineConfig: EngineConfig,
    autoFixTelexToneOrder: Bool = true,
    typingMethod: TypingMethods = .telex
  ) {
    lock.withLock {
      self.mode = mode
      self.excludedApps = excludedApps
      self.engineConfig = engineConfig
      self.autoFixTelexToneOrder = autoFixTelexToneOrder
      self.typingMethod = typingMethod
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

  func contextPreviousWord(for appBundleId: String) -> String? {
    lock.withLock {
      guard mode != .off else { return nil }
      return detector.currentContextPreviousWord(for: appBundleId)
    }
  }

  func matchRule(
    wordOutput: String,
    rawKeys: String,
    appBundleId: String,
    previousWord: String?
  ) -> SmartRuleMatch? {
    lock.withLock {
      guard mode == .smartGlide else { return nil }
      guard !PrivacyGate.isExcludedApp(appBundleId, userExcluded: excludedApps) else { return nil }
      if let ruleMatch = ruleEngine.match(
        wordOutput: wordOutput,
        rawKeys: rawKeys,
        appBundleId: appBundleId,
        previousWord: previousWord
      ) {
        return ruleMatch
      }
      if autoFixTelexToneOrder, typingMethod == .telex,
        let rescued = TypoClassifier.resolveTelexEarlyTone(wordOutput, config: engineConfig)
      {
        return SmartRuleMatch(ruleId: nil, replacementText: rescued)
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
    let classified: ClassifiedCorrection? = lock.withLock {
      guard mode != .off else { return nil }
      guard
        let event = detector.noteWordCommitted(
          raw: raw,
          output: output,
          boundary: boundary,
          appBundleId: appBundleId
        )
      else { return nil }
      return TypoClassifier.classify(
        event,
        excludedApps: excludedApps,
        engineConfig: engineConfig,
        typingMethod: typingMethod
      )
    }

    guard let classified else { return }
    let store = self.store
    let notify = lock.withLock { onStoreMutated }
    Task.detached(priority: .utility) {
      await store.record(classified)
      notify?()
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
    let store = self.store
    let notify = lock.withLock { onStoreMutated }
    Task.detached(priority: .utility) {
      await store.incrementApplied(ruleId: ruleId)
      notify?()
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
  @ObservationIgnored private var started = false
  @ObservationIgnored private var pendingRefreshTask: Task<Void, Never>?

  init(store: SmartLearningStore = SmartLearningStore()) {
    self.store = store
    self.controller = SmartTypingController(store: store)
    self.mode = Defaults[.smartLearningMode]
    self.retentionDays = Defaults[.smartRetentionDays]
    self.excludedApps = Set(Defaults[.smartExcludedApps])
    self.autoFixTelexToneOrder = Defaults[.smartFixTelexToneOrder]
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
    Task {
      if mode != .off {
        await store.pruneExpired(retentionDays: retentionDays)
      }
      await refresh()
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

    rules = loadedRules
    suggestions = loadedSuggestions
    stats = loadedStats
    controller.replaceRules(loadedRules)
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
      typingMethod: typingMethod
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
