//
//  SmartRulesCodec.swift
//  Caffee
//
//  Import/export codec and merge logic for SmartRule replacement lists.
//

import Foundation
import UniformTypeIdentifiers

/// Supported export formats for replacement rules.
enum SmartRulesExportFormat: String, CaseIterable, Identifiable, Sendable {
  case json
  case plainText

  var id: String { rawValue }

  var fileExtension: String {
    switch self {
    case .json: return "json"
    case .plainText: return "txt"
    }
  }

  var contentType: UTType {
    switch self {
    case .json: return .json
    case .plainText: return .plainText
    }
  }

  var title: String {
    switch self {
    case .json: return "File JSON (.json) — đầy đủ cài đặt"
    case .plainText: return "Văn bản đơn giản (.txt) — chỉ cặp từ"
    }
  }

  var shortLabel: String {
    switch self {
    case .json: return "JSON"
    case .plainText: return "Văn bản"
    }
  }
}

/// How imported rules are combined with existing rules.
enum SmartRulesImportStrategy: String, CaseIterable, Identifiable, Sendable {
  case mergeSkipExisting
  case mergeOverwriteExisting
  case replaceAll

  var id: String { rawValue }

  var title: String {
    switch self {
    case .mergeSkipExisting: return "Gộp — giữ từ hiện có"
    case .mergeOverwriteExisting: return "Gộp — cập nhật mục trùng"
    case .replaceAll: return "Thay thế toàn bộ danh sách"
    }
  }
}

/// Portable JSON representation of a replacement rule.
struct ExportedSmartRule: Codable, Equatable, Sendable, Identifiable {
  let trigger: String
  let triggerRaw: String?
  let replacement: String
  let category: CorrectionCategory?
  let apps: [String]?
  let previousWords: [String]?
  let enabled: Bool?

  var id: String {
    SmartRulesCodec.identityKey(
      triggerOutput: trigger,
      triggerRaw: triggerRaw,
      scope: resolvedScope,
      requiredPreviousWords: resolvedPreviousWords
    )
  }

  var resolvedScope: RuleScope {
    let cleaned = Set(
      (apps ?? [])
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
    )
    return cleaned.isEmpty ? .allApps : .apps(cleaned)
  }

  var resolvedPreviousWords: Set<String> {
    Set(
      (previousWords ?? [])
        .map {
          $0.trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCanonicalMapping
            .lowercased()
        }
        .filter { !$0.isEmpty }
    )
  }

  var resolvedCategory: CorrectionCategory {
    category ?? .manual
  }

  var resolvedEnabled: Bool {
    enabled ?? true
  }

  init(
    trigger: String,
    triggerRaw: String? = nil,
    replacement: String,
    category: CorrectionCategory? = nil,
    apps: [String]? = nil,
    previousWords: [String]? = nil,
    enabled: Bool? = nil
  ) {
    self.trigger = trigger
    self.triggerRaw = triggerRaw
    self.replacement = replacement
    self.category = category
    self.apps = apps
    self.previousWords = previousWords
    self.enabled = enabled
  }

  init(rule: SmartRule) {
    self.trigger = rule.triggerOutput.lowercased()
    let cleanedRaw = rule.triggerRaw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    self.triggerRaw = (cleanedRaw?.isEmpty == false) ? cleanedRaw : nil
    self.replacement = rule.replacement
    self.category = rule.category
    switch rule.scope {
    case .allApps:
      self.apps = nil
    case .apps(let ids):
      let sorted = ids.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
        .sorted()
      self.apps = sorted.isEmpty ? nil : sorted
    }
    let sortedPrev = rule.requiredPreviousWords
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
      .filter { !$0.isEmpty }
      .sorted()
    self.previousWords = sortedPrev.isEmpty ? nil : sortedPrev
    self.enabled = rule.isEnabled
  }

  func toSmartRule(
    id: UUID = UUID(),
    createdAt: Date = Date(),
    appliedCount: Int = 0,
    undoCount: Int = 0
  ) -> SmartRule {
    SmartRule(
      id: id,
      triggerOutput: trigger.precomposedStringWithCanonicalMapping.lowercased(),
      triggerRaw: triggerRaw?.precomposedStringWithCanonicalMapping.lowercased(),
      replacement: replacement.precomposedStringWithCanonicalMapping,
      category: resolvedCategory,
      scope: resolvedScope,
      requiredPreviousWords: resolvedPreviousWords,
      isEnabled: resolvedEnabled,
      createdAt: createdAt,
      appliedCount: appliedCount,
      undoCount: undoCount
    )
  }
}

/// Top-level JSON container exported by Caffee.
struct SmartRuleExportDocument: Codable, Equatable, Sendable {
  var version: Int = 1
  var app: String = "Caffee"
  var exportedAt: Date = Date()
  var rules: [ExportedSmartRule]

  private enum CodingKeys: String, CodingKey {
    case version
    case app
    case exportedAt
    case rules
  }

  init(
    version: Int = 1,
    app: String = "Caffee",
    exportedAt: Date = Date(),
    rules: [ExportedSmartRule]
  ) {
    self.version = version
    self.app = app
    self.exportedAt = exportedAt
    self.rules = rules
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
    self.app = try container.decodeIfPresent(String.self, forKey: .app) ?? "Caffee"
    self.exportedAt = try container.decodeIfPresent(Date.self, forKey: .exportedAt) ?? Date()
    self.rules = try container.decode([ExportedSmartRule].self, forKey: .rules)
  }
}

/// Result of parsing an imported file.
struct SmartRulesParseResult: Equatable, Sendable {
  let rules: [ExportedSmartRule]
  let invalidLineCount: Int
  let duplicateCount: Int
  let format: SmartRulesExportFormat

  init(
    rules: [ExportedSmartRule],
    invalidLineCount: Int,
    duplicateCount: Int = 0,
    format: SmartRulesExportFormat
  ) {
    self.rules = rules
    self.invalidLineCount = invalidLineCount
    self.duplicateCount = duplicateCount
    self.format = format
  }
}

/// Comparison status between an imported item and existing local rules.
enum SmartRulesImportItemStatus: Equatable, Sendable {
  case new
  case unchanged
  case conflict(existingReplacement: String, existingEnabled: Bool)
}

/// Preview entry shown in `ImportRulesSheet`.
struct SmartRulesImportPreviewItem: Identifiable, Equatable, Sendable {
  let id: String
  let rule: ExportedSmartRule
  let status: SmartRulesImportItemStatus
}

/// Summary counts returned after applying an import.
struct SmartRulesImportResult: Equatable, Sendable {
  let added: Int
  let updated: Int
  let skipped: Int
  let replacedPreviousCount: Int
}

/// Errors thrown while decoding or encoding replacement rule files.
enum SmartRulesCodecError: LocalizedError, Equatable {
  case invalidUTF8
  case emptyFile
  case noValidRules
  case unsupportedFormat

  var errorDescription: String? {
    switch self {
    case .invalidUTF8:
      return "Không đọc được file văn bản UTF-8."
    case .emptyFile:
      return "File đang trống, không có từ thay thế nào."
    case .noValidRules:
      return "Không tìm thấy cặp từ thay thế hợp lệ nào trong file."
    case .unsupportedFormat:
      return "Định dạng file không hợp lệ hoặc bị hỏng."
    }
  }
}

/// Encodes, decodes, previews, and merges `SmartRule` collections.
enum SmartRulesCodec {
  private static let headerTriggers: Set<String> = [
    "trigger", "từ gõ", "tu go", "từ viết tắt", "tu viet tat", "shortcut", "from", "key",
  ]
  private static let headerReplacements: Set<String> = [
    "replacement", "thay thế", "thay the", "từ thay thế", "tu thay the", "to", "value",
  ]

  static func identityKey(
    triggerOutput: String,
    triggerRaw: String?,
    scope: RuleScope,
    requiredPreviousWords: Set<String>
  ) -> String {
    let normalizedTrigger =
      triggerOutput
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .precomposedStringWithCanonicalMapping
      .lowercased()
    let normalizedRaw =
      triggerRaw?
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .precomposedStringWithCanonicalMapping
      .lowercased() ?? ""
    let scopePart: String
    switch scope {
    case .allApps:
      scopePart = "*"
    case .apps(let ids):
      let cleaned = ids.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
        .sorted()
      scopePart = cleaned.isEmpty ? "*" : cleaned.joined(separator: ",")
    }
    let prevPart =
      requiredPreviousWords
      .map {
        $0.trimmingCharacters(in: .whitespacesAndNewlines)
          .precomposedStringWithCanonicalMapping
          .lowercased()
      }
      .filter { !$0.isEmpty }
      .sorted()
      .joined(separator: ",")
    return "\(normalizedTrigger)|\(normalizedRaw)|\(scopePart)|\(prevPart)"
  }

  static func identityKey(for rule: SmartRule) -> String {
    identityKey(
      triggerOutput: rule.triggerOutput,
      triggerRaw: rule.triggerRaw,
      scope: rule.scope,
      requiredPreviousWords: rule.requiredPreviousWords
    )
  }

  static func encode(
    _ rules: [SmartRule],
    format: SmartRulesExportFormat,
    exportedAt: Date = Date()
  ) throws -> Data {
    let exported = rules.map(ExportedSmartRule.init(rule:))
    switch format {
    case .json:
      let document = SmartRuleExportDocument(exportedAt: exportedAt, rules: exported)
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
      encoder.dateEncodingStrategy = .iso8601
      return try encoder.encode(document)

    case .plainText:
      var lines = [
        "# Caffee — Danh sách từ thay thế",
        "# Định dạng: từ_gõ<Tab>từ_thay_thế",
      ]
      for item in exported {
        lines.append("\(item.trigger)\t\(item.replacement)")
      }
      let content = lines.joined(separator: "\n") + "\n"
      guard let data = content.data(using: .utf8) else {
        throw SmartRulesCodecError.invalidUTF8
      }
      return data
    }
  }

  static func decode(_ data: Data, fileExtension: String? = nil) throws -> SmartRulesParseResult {
    guard var text = String(data: data, encoding: .utf8) else {
      throw SmartRulesCodecError.invalidUTF8
    }
    if text.hasPrefix("\u{FEFF}") {
      text.removeFirst()
    }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      throw SmartRulesCodecError.emptyFile
    }

    let ext = fileExtension?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let looksLikeJSON = ext == "json" || trimmed.hasPrefix("{") || trimmed.hasPrefix("[")

    if looksLikeJSON {
      let jsonData = Data(trimmed.utf8)
      return try decodeJSON(jsonData)
    }
    return try decodePlainText(text)
  }

  static func preview(
    imported: [ExportedSmartRule],
    existing: [SmartRule]
  ) -> [SmartRulesImportPreviewItem] {
    var existingByKey: [String: SmartRule] = [:]
    for rule in existing {
      existingByKey[identityKey(for: rule)] = rule
    }

    let uniqueImported = deduplicateKeepingLast(imported).rules
    return uniqueImported.map { item in
      let key = item.id
      let status: SmartRulesImportItemStatus
      if let match = existingByKey[key] {
        let normalizedMatchReplacement = match.replacement.precomposedStringWithCanonicalMapping
        let normalizedItemReplacement = item.replacement.precomposedStringWithCanonicalMapping
        if normalizedMatchReplacement == normalizedItemReplacement
          && match.isEnabled == item.resolvedEnabled
        {
          status = .unchanged
        } else {
          status = .conflict(
            existingReplacement: match.replacement,
            existingEnabled: match.isEnabled
          )
        }
      } else {
        status = .new
      }
      return SmartRulesImportPreviewItem(id: key, rule: item, status: status)
    }
  }

  static func merge(
    imported: [ExportedSmartRule],
    into existing: [SmartRule],
    strategy: SmartRulesImportStrategy,
    now: Date = Date()
  ) -> (finalRules: [SmartRule], toUpsert: [SmartRule], result: SmartRulesImportResult) {
    let uniqueImported = deduplicateKeepingLast(imported).rules
    switch strategy {
    case .replaceAll:
      let newRules = uniqueImported.enumerated().map { index, item in
        item.toSmartRule(createdAt: now.addingTimeInterval(-Double(index) * 0.001))
      }
      return (
        finalRules: newRules,
        toUpsert: newRules,
        result: SmartRulesImportResult(
          added: newRules.count,
          updated: 0,
          skipped: 0,
          replacedPreviousCount: existing.count
        )
      )

    case .mergeSkipExisting, .mergeOverwriteExisting:
      var finalRules = existing
      var indexByKey: [String: Int] = [:]
      for (index, rule) in existing.enumerated() {
        indexByKey[identityKey(for: rule)] = index
      }

      var toUpsert: [SmartRule] = []
      var added = 0
      var updated = 0
      var skipped = 0

      for (offset, item) in uniqueImported.enumerated() {
        let key = item.id
        if let existingIndex = indexByKey[key] {
          let current = finalRules[existingIndex]
          let normalizedCurrentReplacement =
            current.replacement.precomposedStringWithCanonicalMapping
          let normalizedItemReplacement = item.replacement.precomposedStringWithCanonicalMapping
          if strategy == .mergeOverwriteExisting
            && (normalizedCurrentReplacement != normalizedItemReplacement
              || current.isEnabled != item.resolvedEnabled)
          {
            let updatedRule = SmartRule(
              id: current.id,
              triggerOutput: current.triggerOutput.precomposedStringWithCanonicalMapping,
              triggerRaw: current.triggerRaw?.precomposedStringWithCanonicalMapping,
              replacement: normalizedItemReplacement,
              category: item.resolvedCategory,
              scope: item.resolvedScope,
              requiredPreviousWords: item.resolvedPreviousWords,
              isEnabled: item.resolvedEnabled,
              createdAt: current.createdAt,
              appliedCount: current.appliedCount,
              undoCount: current.undoCount
            )
            finalRules[existingIndex] = updatedRule
            toUpsert.append(updatedRule)
            updated += 1
          } else {
            skipped += 1
          }
        } else {
          let newRule = item.toSmartRule(
            createdAt: now.addingTimeInterval(Double(offset) * 0.001)
          )
          finalRules.append(newRule)
          indexByKey[key] = finalRules.count - 1
          toUpsert.append(newRule)
          added += 1
        }
      }

      finalRules.sort { $0.createdAt > $1.createdAt }
      return (
        finalRules: finalRules,
        toUpsert: toUpsert,
        result: SmartRulesImportResult(
          added: added,
          updated: updated,
          skipped: skipped,
          replacedPreviousCount: 0
        )
      )
    }
  }

  // MARK: - Private Decoding Helpers

  private static func decodeJSON(_ data: Data) throws -> SmartRulesParseResult {
    let isoDecoder = JSONDecoder()
    isoDecoder.dateDecodingStrategy = .iso8601
    let defaultDecoder = JSONDecoder()

    let rawItems: [ExportedSmartRule]
    if let doc = try? isoDecoder.decode(SmartRuleExportDocument.self, from: data) {
      rawItems = doc.rules
    } else if let doc = try? defaultDecoder.decode(SmartRuleExportDocument.self, from: data) {
      rawItems = doc.rules
    } else if let list = try? isoDecoder.decode([ExportedSmartRule].self, from: data) {
      rawItems = list
    } else if let map = try? isoDecoder.decode([String: String].self, from: data) {
      rawItems = map.keys.sorted().map { key in
        ExportedSmartRule(trigger: key, replacement: map[key] ?? "")
      }
    } else {
      throw SmartRulesCodecError.unsupportedFormat
    }

    var sanitized: [ExportedSmartRule] = []
    var invalidCount = 0
    for item in rawItems {
      if let cleaned = sanitize(item) {
        sanitized.append(cleaned)
      } else {
        invalidCount += 1
      }
    }

    let deduped = deduplicateKeepingLast(sanitized)
    guard !deduped.rules.isEmpty else {
      throw SmartRulesCodecError.noValidRules
    }
    return SmartRulesParseResult(
      rules: deduped.rules,
      invalidLineCount: invalidCount,
      duplicateCount: deduped.duplicateCount,
      format: .json
    )
  }

  private static func decodePlainText(_ text: String) throws -> SmartRulesParseResult {
    let lines = text.components(separatedBy: .newlines)
    var parsed: [ExportedSmartRule] = []
    var invalidCount = 0
    var checkedHeader = false

    for rawLine in lines {
      let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
      if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("//") {
        continue
      }

      guard let (rawTrigger, rawReplacement) = splitRuleLine(line) else {
        invalidCount += 1
        continue
      }

      if !checkedHeader {
        checkedHeader = true
        if headerTriggers.contains(rawTrigger.lowercased())
          && headerReplacements.contains(rawReplacement.lowercased())
        {
          continue
        }
      } else {
        checkedHeader = true
      }

      let candidate = ExportedSmartRule(trigger: rawTrigger, replacement: rawReplacement)
      if let cleaned = sanitize(candidate) {
        parsed.append(cleaned)
      } else {
        invalidCount += 1
      }
    }

    let deduped = deduplicateKeepingLast(parsed)
    guard !deduped.rules.isEmpty else {
      throw SmartRulesCodecError.noValidRules
    }
    return SmartRulesParseResult(
      rules: deduped.rules,
      invalidLineCount: invalidCount,
      duplicateCount: deduped.duplicateCount,
      format: .plainText
    )
  }

  private static func splitRuleLine(_ line: String) -> (String, String)? {
    for delimiter in ["\t", "=", ":"] {
      if let range = line.range(of: delimiter) {
        let lhs = unquoteCSVField(String(line[..<range.lowerBound]))
        let rhs = unquoteCSVField(String(line[range.upperBound...]))
        return (lhs, rhs)
      }
    }

    if let (lhs, rhs) = splitCSVLine(line) {
      return (lhs, rhs)
    }
    return nil
  }

  private static func splitCSVLine(_ line: String) -> (String, String)? {
    var inQuotes = false
    var index = line.startIndex
    while index < line.endIndex {
      let ch = line[index]
      if ch == "\"" {
        let next = line.index(after: index)
        if inQuotes && next < line.endIndex && line[next] == "\"" {
          index = line.index(after: next)
          continue
        }
        inQuotes.toggle()
      } else if ch == "," && !inQuotes {
        let lhs = unquoteCSVField(String(line[..<index]))
        let rhs = unquoteCSVField(String(line[line.index(after: index)...]))
        return (lhs, rhs)
      }
      index = line.index(after: index)
    }
    return nil
  }

  private static func unquoteCSVField(_ value: String) -> String {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.count >= 2, trimmed.hasPrefix("\""), trimmed.hasSuffix("\"") else {
      return trimmed
    }
    let inner = trimmed.dropFirst().dropLast()
    return inner.replacingOccurrences(of: "\"\"", with: "\"")
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func sanitize(_ item: ExportedSmartRule) -> ExportedSmartRule? {
    let trigger = item.trigger
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .precomposedStringWithCanonicalMapping
      .lowercased()
    let replacement = item.replacement
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .precomposedStringWithCanonicalMapping
    guard !trigger.isEmpty, !replacement.isEmpty else { return nil }

    let cleanedRaw = item.triggerRaw?
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .precomposedStringWithCanonicalMapping
      .lowercased()
    let cleanedApps = (item.apps ?? [])
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
      .sorted()
    let cleanedPrev = Array(
      Set(
        (item.previousWords ?? [])
          .map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
              .precomposedStringWithCanonicalMapping
              .lowercased()
          }
          .filter { !$0.isEmpty }
      )
    ).sorted()

    return ExportedSmartRule(
      trigger: trigger,
      triggerRaw: (cleanedRaw?.isEmpty == false) ? cleanedRaw : nil,
      replacement: replacement,
      category: item.category,
      apps: cleanedApps.isEmpty ? nil : cleanedApps,
      previousWords: cleanedPrev.isEmpty ? nil : cleanedPrev,
      enabled: item.enabled
    )
  }

  private static func deduplicateKeepingLast(
    _ items: [ExportedSmartRule]
  ) -> (rules: [ExportedSmartRule], duplicateCount: Int) {
    var result: [ExportedSmartRule] = []
    var indexByKey: [String: Int] = [:]
    var duplicateCount = 0
    for item in items {
      let key = item.id
      if let existingIndex = indexByKey[key] {
        result[existingIndex] = item
        duplicateCount += 1
      } else {
        indexByKey[key] = result.count
        result.append(item)
      }
    }
    return (result, duplicateCount)
  }
}
