//
//  SmartTypingModels.swift
//  Caffee
//

import Defaults
import Foundation

/// How proactive Caffee's local learning and Space-triggered auto-correction are.
enum SmartLearningMode: String, CaseIterable, Defaults.Serializable, Sendable {
  case off
  case learnOnly
  case smartGlide

  var title: String {
    switch self {
    case .off: return "Tắt"
    case .learnOnly: return "Chỉ học & gợi ý"
    case .smartGlide: return "Học + Tự lướt sau Space"
    }
  }
}

/// Time windows shown in the Smart Settings review panel.
enum SmartTimeWindow: Int, CaseIterable, Identifiable, Sendable {
  case week = 7
  case month = 30
  case quarter = 90
  case year = 365

  var id: Int { rawValue }

  var title: String {
    switch self {
    case .week: return "7 ngày"
    case .month: return "30 ngày"
    case .quarter: return "90 ngày"
    case .year: return "1 năm"
    }
  }
}

/// Classification of a detected user correction or English-Vietnamese conflict.
enum CorrectionCategory: String, CaseIterable, Codable, Sendable {
  case adjacentKey
  case transposition
  case telexOrder
  case engViCancel
  case overTapCancel
  case similarTypo
  case manual

  var isEngVi: Bool { self == .engViCancel }

  var title: String {
    switch self {
    case .adjacentKey: return "Phím kế bên"
    case .transposition: return "Đảo phím"
    case .telexOrder: return "Trượt nhịp dấu"
    case .engViCancel: return "Anh–Việt"
    case .overTapCancel: return "Lỡ tay hủy dấu"
    case .similarTypo: return "Sửa chính tả"
    case .manual: return "Thủ công"
    }
  }
}

/// Pure-keystroke user gesture that revealed the correction.
enum CorrectionGesture: String, Codable, Sendable {
  case postSpaceBackspace
  case midWordBackspace
  case optionBackspaceRewrite
  case doubleKeyCancel
}

/// Raw correction event emitted by `CorrectionDetector` before privacy/typo classification.
struct CorrectionEvent: Equatable, Sendable {
  let wrongRaw: String
  let wrongOutput: String
  let rightRaw: String
  let rightOutput: String
  let gesture: CorrectionGesture
  let appBundleId: String
  let previousWord: String?
  let isWordStartOfSentence: Bool
  let timestamp: Date
}

/// Privacy-checked, classified correction eligible for daily bucket aggregation.
struct ClassifiedCorrection: Equatable, Sendable {
  let triggerOutput: String
  let triggerRaw: String?
  let replacement: String
  let category: CorrectionCategory
  let appBundleId: String
  let previousWord: String?
  let confidence: Double
}

/// Which applications a user-approved smart rule applies to.
enum RuleScope: Codable, Equatable, Hashable, Sendable {
  case allApps
  case apps(Set<String>)

  var isAllApps: Bool {
    if case .allApps = self { return true }
    return false
  }
}

/// A user-approved (100% opt-in) rule evaluated on Space/punctuation.
struct SmartRule: Identifiable, Codable, Equatable, Sendable {
  let id: UUID
  let triggerOutput: String
  let triggerRaw: String?
  let replacement: String
  let category: CorrectionCategory
  var scope: RuleScope
  var requiredPreviousWords: Set<String>
  var isEnabled: Bool
  let createdAt: Date
  var appliedCount: Int
  var undoCount: Int

  var suggestionKey: String {
    Self.makeSuggestionKey(
      triggerOutput: triggerOutput,
      triggerRaw: triggerRaw,
      replacement: replacement
    )
  }

  static func makeSuggestionKey(
    triggerOutput: String,
    triggerRaw: String?,
    replacement: String
  ) -> String {
    "\(triggerOutput.lowercased())|\(triggerRaw?.lowercased() ?? "")|\(replacement.lowercased())"
  }
}

/// Aggregated suggestion presented to the user in Settings for explicit approval.
struct CorrectionSuggestion: Identifiable, Equatable, Sendable {
  let id: String
  let triggerOutput: String
  let triggerRaw: String?
  let replacement: String
  let category: CorrectionCategory
  let totalCount: Int
  let distinctDays: Int
  let topApps: [String]
  let topPreviousWords: [String]
  let confidence: Double
}

/// One aggregated row inside `daily_buckets` (Zero-Diary: day only, no timestamps).
struct DailyBucketRow: Identifiable, Equatable, Sendable {
  let id: Int64
  let dayBucket: String
  let triggerOutput: String
  let triggerRaw: String?
  let replacement: String
  let category: CorrectionCategory
  let appBundleId: String
  let previousWord: String?
  let count: Int
}

/// Summary metrics shown in Smart Settings.
struct SmartSummaryStats: Equatable, Sendable {
  let totalObserved: Int
  let pendingSuggestions: Int
  let activeRulesCount: Int
  let totalAutoApplied: Int
  let totalUndos: Int
  let databaseSizeBytes: Int64
  let graphAutoAppliedCount: Int
  let graphUndoCount: Int
  let graphSuppressedCount: Int

  init(
    totalObserved: Int,
    pendingSuggestions: Int,
    activeRulesCount: Int,
    totalAutoApplied: Int,
    totalUndos: Int,
    databaseSizeBytes: Int64,
    graphAutoAppliedCount: Int = 0,
    graphUndoCount: Int = 0,
    graphSuppressedCount: Int = 0
  ) {
    self.totalObserved = totalObserved
    self.pendingSuggestions = pendingSuggestions
    self.activeRulesCount = activeRulesCount
    self.totalAutoApplied = totalAutoApplied
    self.totalUndos = totalUndos
    self.databaseSizeBytes = databaseSizeBytes
    self.graphAutoAppliedCount = graphAutoAppliedCount
    self.graphUndoCount = graphUndoCount
    self.graphSuppressedCount = graphSuppressedCount
  }

  static let empty = SmartSummaryStats(
    totalObserved: 0,
    pendingSuggestions: 0,
    activeRulesCount: 0,
    totalAutoApplied: 0,
    totalUndos: 0,
    databaseSizeBytes: 0
  )
}

/// Which subsystem produced a Space/punctuation auto-fix.
enum SmartAutoFixSource: Equatable, Sendable {
  case rule(UUID)
  case telexHeuristic
  case englishTelexDict(trigger: String, replacement: String)
  case contextGraph(
    trigger: String,
    replacement: String,
    confidence: Float,
    channel: LatticeChannel,
    isRealWordFix: Bool
  )
}

/// Result returned when an explicit rule or the 2-word context graph triggers on Space/punctuation.
struct SmartRuleMatch: Equatable, Sendable {
  let ruleId: UUID?
  let replacementText: String
  let source: SmartAutoFixSource

  init(ruleId: UUID?, replacementText: String, source: SmartAutoFixSource? = nil) {
    self.ruleId = ruleId
    self.replacementText = replacementText
    if let source {
      self.source = source
    } else if let ruleId {
      self.source = .rule(ruleId)
    } else {
      self.source = .telexHeuristic
    }
  }
}
