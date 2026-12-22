//
//  SmartLearningStore.swift
//  Caffee
//

import Foundation
import SQLite3

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

private final class SQLiteHandleBox: @unchecked Sendable {
  var handle: OpaquePointer?
  deinit {
    if let handle { sqlite3_close(handle) }
  }
}

/// Local-only Zero-Diary SQLite store using daily buckets (`YYYY-MM-DD`, no timestamps).
actor SmartLearningStore {
  static var defaultDatabaseURL: URL {
    let appSupport =
      FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(
        "Library/Application Support")
    return appSupport.appendingPathComponent("Caffee", isDirectory: true)
      .appendingPathComponent("smart-learning.sqlite")
  }

  let databaseURL: URL
  private let dbBox = SQLiteHandleBox()
  private var db: OpaquePointer? {
    get { dbBox.handle }
    set { dbBox.handle = newValue }
  }
  private let decoder = JSONDecoder()
  private let encoder = JSONEncoder()

  init(databaseURL: URL = SmartLearningStore.defaultDatabaseURL) {
    self.databaseURL = databaseURL
  }

  // MARK: - Observations (Daily Buckets)

  func record(_ correction: ClassifiedCorrection, on date: Date = Date()) {
    guard openIfNeeded() else { return }
    let day = Self.dayBucketString(for: date)
    let sql = """
      INSERT INTO daily_buckets (
        day_bucket, trigger_output, trigger_raw, replacement,
        category, app_bundle_id, previous_word, count, confidence_sum
      ) VALUES (?, ?, ?, ?, ?, ?, ?, 1, ?)
      ON CONFLICT(day_bucket, trigger_output, trigger_raw, replacement, category, app_bundle_id, previous_word)
      DO UPDATE SET
        count = count + 1,
        confidence_sum = confidence_sum + excluded.confidence_sum;
      """
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
    defer { sqlite3_finalize(stmt) }

    bindText(stmt, index: 1, value: day)
    bindText(stmt, index: 2, value: correction.triggerOutput)
    bindText(stmt, index: 3, value: correction.triggerRaw ?? "")
    bindText(stmt, index: 4, value: correction.replacement)
    bindText(stmt, index: 5, value: correction.category.rawValue)
    bindText(stmt, index: 6, value: correction.appBundleId)
    bindText(stmt, index: 7, value: correction.previousWord ?? "")
    sqlite3_bind_double(stmt, 8, correction.confidence)

    sqlite3_step(stmt)
  }

  func pruneExpired(retentionDays: Int, referenceDate: Date = Date()) {
    guard retentionDays > 0, openIfNeeded() else { return }
    let cutoffDate =
      Calendar.current.date(byAdding: .day, value: -retentionDays, to: referenceDate)
      ?? referenceDate
    let cutoffDay = Self.dayBucketString(for: cutoffDate)

    let sql = "DELETE FROM daily_buckets WHERE day_bucket < ?;"
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
    defer { sqlite3_finalize(stmt) }
    bindText(stmt, index: 1, value: cutoffDay)
    sqlite3_step(stmt)
  }

  func suggestions(windowDays: Int, minCount: Int = 2, referenceDate: Date = Date())
    -> [CorrectionSuggestion]
  {
    guard openIfNeeded() else { return [] }
    let startDay = windowStartDay(windowDays: windowDays, referenceDate: referenceDate)

    let approvedKeys = Set(fetchRules().map(\.suggestionKey))
    let dismissedKeys = fetchDismissedKeys()

    let sql = """
      SELECT
        trigger_output,
        trigger_raw,
        replacement,
        category,
        SUM(count) AS total_count,
        COUNT(DISTINCT day_bucket) AS distinct_days,
        SUM(confidence_sum) AS total_conf
      FROM daily_buckets
      WHERE day_bucket >= ?
      GROUP BY trigger_output, trigger_raw, replacement, category
      HAVING total_count >= ?
      ORDER BY total_count DESC, distinct_days DESC;
      """
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
    defer { sqlite3_finalize(stmt) }
    bindText(stmt, index: 1, value: startDay)
    sqlite3_bind_int(stmt, 2, Int32(minCount))

    var results: [CorrectionSuggestion] = []
    while sqlite3_step(stmt) == SQLITE_ROW {
      let triggerOutput = columnText(stmt, index: 0)
      let rawText = columnText(stmt, index: 1)
      let triggerRaw = rawText.isEmpty ? nil : rawText
      let replacement = columnText(stmt, index: 2)
      let category = CorrectionCategory(rawValue: columnText(stmt, index: 3)) ?? .similarTypo
      let totalCount = Int(sqlite3_column_int64(stmt, 4))
      let distinctDays = Int(sqlite3_column_int64(stmt, 5))
      let confSum = sqlite3_column_double(stmt, 6)

      let key = SmartRule.makeSuggestionKey(
        triggerOutput: triggerOutput,
        triggerRaw: triggerRaw,
        replacement: replacement
      )
      if approvedKeys.contains(key) || dismissedKeys.contains(key) { continue }

      let topApps = fetchTopValues(
        column: "app_bundle_id",
        startDay: startDay,
        triggerOutput: triggerOutput,
        triggerRaw: rawText,
        replacement: replacement,
        limit: 3
      )
      let topPrev = fetchTopValues(
        column: "previous_word",
        startDay: startDay,
        triggerOutput: triggerOutput,
        triggerRaw: rawText,
        replacement: replacement,
        limit: 4
      )

      results.append(
        CorrectionSuggestion(
          id: key,
          triggerOutput: triggerOutput,
          triggerRaw: triggerRaw,
          replacement: replacement,
          category: category,
          totalCount: totalCount,
          distinctDays: distinctDays,
          topApps: topApps,
          topPreviousWords: topPrev,
          confidence: totalCount > 0 ? confSum / Double(totalCount) : 0.85
        )
      )
    }
    return results
  }

  func fetchRecentBuckets(limit: Int = 200) -> [DailyBucketRow] {
    guard openIfNeeded() else { return [] }
    let sql = """
      SELECT id, day_bucket, trigger_output, trigger_raw, replacement,
             category, app_bundle_id, previous_word, count
      FROM daily_buckets
      ORDER BY day_bucket DESC, count DESC, id DESC
      LIMIT ?;
      """
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
    defer { sqlite3_finalize(stmt) }
    sqlite3_bind_int(stmt, 1, Int32(limit))

    var rows: [DailyBucketRow] = []
    while sqlite3_step(stmt) == SQLITE_ROW {
      let rawText = columnText(stmt, index: 3)
      let prevText = columnText(stmt, index: 7)
      rows.append(
        DailyBucketRow(
          id: sqlite3_column_int64(stmt, 0),
          dayBucket: columnText(stmt, index: 1),
          triggerOutput: columnText(stmt, index: 2),
          triggerRaw: rawText.isEmpty ? nil : rawText,
          replacement: columnText(stmt, index: 4),
          category: CorrectionCategory(rawValue: columnText(stmt, index: 5)) ?? .similarTypo,
          appBundleId: columnText(stmt, index: 6),
          previousWord: prevText.isEmpty ? nil : prevText,
          count: Int(sqlite3_column_int64(stmt, 8))
        )
      )
    }
    return rows
  }

  func summaryStats(windowDays: Int, minCount: Int = 2, referenceDate: Date = Date())
    -> SmartSummaryStats
  {
    guard openIfNeeded() else { return .empty }
    let startDay = windowStartDay(windowDays: windowDays, referenceDate: referenceDate)

    var totalObserved = 0
    let countSQL = "SELECT COALESCE(SUM(count), 0) FROM daily_buckets WHERE day_bucket >= ?;"
    var stmt: OpaquePointer?
    if sqlite3_prepare_v2(db, countSQL, -1, &stmt, nil) == SQLITE_OK {
      bindText(stmt, index: 1, value: startDay)
      if sqlite3_step(stmt) == SQLITE_ROW {
        totalObserved = Int(sqlite3_column_int64(stmt, 0))
      }
      sqlite3_finalize(stmt)
    }

    let rules = fetchRules()
    let pending = suggestions(
      windowDays: windowDays, minCount: minCount, referenceDate: referenceDate
    ).count

    let fileSize =
      (try? FileManager.default.attributesOfItem(atPath: databaseURL.path)[.size] as? Int64) ?? 0
    let graphApplied = fetchGraphStat(key: "auto_applied")
    let graphUndos = fetchGraphStat(key: "auto_undone")
    let graphSuppressed = fetchSuppressionCount()

    return SmartSummaryStats(
      totalObserved: totalObserved,
      pendingSuggestions: pending,
      activeRulesCount: rules.filter(\.isEnabled).count,
      totalAutoApplied: rules.reduce(0) { $0 + $1.appliedCount },
      totalUndos: rules.reduce(0) { $0 + $1.undoCount },
      databaseSizeBytes: fileSize,
      graphAutoAppliedCount: graphApplied,
      graphUndoCount: graphUndos,
      graphSuppressedCount: graphSuppressed
    )
  }

  // MARK: - Approved Rules & Dismissals

  func fetchRules() -> [SmartRule] {
    guard openIfNeeded() else { return [] }
    let sql = """
      SELECT id, trigger_output, trigger_raw, replacement, category,
             scope_json, prev_words_json, is_enabled, created_at,
             applied_count, undo_count
      FROM approved_rules
      ORDER BY created_at DESC;
      """
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
    defer { sqlite3_finalize(stmt) }

    var rules: [SmartRule] = []
    while sqlite3_step(stmt) == SQLITE_ROW {
      guard let uuid = UUID(uuidString: columnText(stmt, index: 0)) else { continue }
      let rawText = columnText(stmt, index: 2)
      let scopeData = columnText(stmt, index: 5).data(using: .utf8) ?? Data()
      let prevData = columnText(stmt, index: 6).data(using: .utf8) ?? Data()

      let scope = (try? decoder.decode(RuleScope.self, from: scopeData)) ?? .allApps
      let prevWords = (try? decoder.decode(Set<String>.self, from: prevData)) ?? []

      rules.append(
        SmartRule(
          id: uuid,
          triggerOutput: columnText(stmt, index: 1),
          triggerRaw: rawText.isEmpty ? nil : rawText,
          replacement: columnText(stmt, index: 3),
          category: CorrectionCategory(rawValue: columnText(stmt, index: 4)) ?? .manual,
          scope: scope,
          requiredPreviousWords: prevWords,
          isEnabled: sqlite3_column_int(stmt, 7) != 0,
          createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 8)),
          appliedCount: Int(sqlite3_column_int64(stmt, 9)),
          undoCount: Int(sqlite3_column_int64(stmt, 10))
        )
      )
    }
    return rules
  }

  func saveRule(_ rule: SmartRule) {
    guard openIfNeeded() else { return }
    upsertRuleStatement(rule)
  }

  func saveRules(_ rules: [SmartRule]) {
    guard !rules.isEmpty, openIfNeeded() else { return }
    guard execResult("BEGIN IMMEDIATE;") == SQLITE_OK else { return }
    for rule in rules {
      upsertRuleStatement(rule)
    }
    _ = execResult("COMMIT;")
  }

  func replaceAllRules(_ rules: [SmartRule]) {
    guard openIfNeeded() else { return }
    guard execResult("BEGIN IMMEDIATE;") == SQLITE_OK else { return }
    if execResult("DELETE FROM approved_rules;") != SQLITE_OK {
      _ = execResult("ROLLBACK;")
      return
    }
    for rule in rules {
      upsertRuleStatement(rule)
    }
    _ = execResult("COMMIT;")
  }

  private func upsertRuleStatement(_ rule: SmartRule) {
    let scopeJSON =
      (try? encoder.encode(rule.scope)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    let prevJSON =
      (try? encoder.encode(rule.requiredPreviousWords)).flatMap {
        String(data: $0, encoding: .utf8)
      } ?? "[]"

    let sql = """
      INSERT INTO approved_rules (
        id, trigger_output, trigger_raw, replacement, category,
        scope_json, prev_words_json, is_enabled, created_at,
        applied_count, undo_count
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(id) DO UPDATE SET
        trigger_output = excluded.trigger_output,
        trigger_raw = excluded.trigger_raw,
        replacement = excluded.replacement,
        category = excluded.category,
        scope_json = excluded.scope_json,
        prev_words_json = excluded.prev_words_json,
        is_enabled = excluded.is_enabled,
        applied_count = excluded.applied_count,
        undo_count = excluded.undo_count;
      """
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
    defer { sqlite3_finalize(stmt) }

    bindText(stmt, index: 1, value: rule.id.uuidString)
    bindText(stmt, index: 2, value: rule.triggerOutput.lowercased())
    bindText(stmt, index: 3, value: rule.triggerRaw?.lowercased() ?? "")
    bindText(stmt, index: 4, value: rule.replacement)
    bindText(stmt, index: 5, value: rule.category.rawValue)
    bindText(stmt, index: 6, value: scopeJSON)
    bindText(stmt, index: 7, value: prevJSON)
    sqlite3_bind_int(stmt, 8, rule.isEnabled ? 1 : 0)
    sqlite3_bind_double(stmt, 9, rule.createdAt.timeIntervalSince1970)
    sqlite3_bind_int64(stmt, 10, Int64(rule.appliedCount))
    sqlite3_bind_int64(stmt, 11, Int64(rule.undoCount))
    sqlite3_step(stmt)
  }

  func deleteRule(id: UUID) {
    guard openIfNeeded() else { return }
    let sql = "DELETE FROM approved_rules WHERE id = ?;"
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
    defer { sqlite3_finalize(stmt) }
    bindText(stmt, index: 1, value: id.uuidString)
    sqlite3_step(stmt)
  }

  func incrementApplied(ruleId: UUID) {
    guard openIfNeeded() else { return }
    let sql = "UPDATE approved_rules SET applied_count = applied_count + 1 WHERE id = ?;"
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
    defer { sqlite3_finalize(stmt) }
    bindText(stmt, index: 1, value: ruleId.uuidString)
    sqlite3_step(stmt)
  }

  func incrementUndo(ruleId: UUID) {
    guard openIfNeeded() else { return }
    let sql = "UPDATE approved_rules SET undo_count = undo_count + 1 WHERE id = ?;"
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
    defer { sqlite3_finalize(stmt) }
    bindText(stmt, index: 1, value: ruleId.uuidString)
    sqlite3_step(stmt)
  }

  func dismissSuggestion(key: String) {
    guard openIfNeeded() else { return }
    let sql = "INSERT OR IGNORE INTO dismissed_suggestions (suggestion_key) VALUES (?);"
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
    defer { sqlite3_finalize(stmt) }
    bindText(stmt, index: 1, value: key)
    sqlite3_step(stmt)
  }

  func clearDismissed() {
    guard openIfNeeded() else { return }
    exec("DELETE FROM dismissed_suggestions;")
  }

  // MARK: - Context Graph Personal Delta (Zero-Diary)

  func fetchPersonalGraphFeedback(minCleanVocabCount: Int = 5) -> PersonalGraphFeedback {
    guard openIfNeeded() else { return .empty }
    var feedback = PersonalGraphFeedback()

    // 1. Suppressed pairs and triggers undone >= 2 times.
    //    Mechanical typos (repeat/transposition/markReorder) require >= 2 undos to suppress;
    //    all other channels (or any pair marked with undo_count >= 2) suppress after 1 undo.
    var triggerUndoTotals: [String: Int] = [:]
    let supSQL =
      "SELECT trigger_canon, replacement_canon, undo_count, min_undos FROM graph_suppressions;"
    var stmt: OpaquePointer?
    if sqlite3_prepare_v2(db, supSQL, -1, &stmt, nil) == SQLITE_OK {
      while sqlite3_step(stmt) == SQLITE_ROW {
        let trig = columnText(stmt, index: 0)
        let rep = columnText(stmt, index: 1)
        let count = Int(sqlite3_column_int64(stmt, 2))
        let minUndos = max(1, Int(sqlite3_column_int64(stmt, 3)))
        guard !trig.isEmpty, !rep.isEmpty else { continue }
        if count >= minUndos {
          feedback.suppressedPairs.insert("\(trig)|\(rep)")
        }
        triggerUndoTotals[trig, default: 0] += count
      }
      sqlite3_finalize(stmt)
    }
    for (trig, total) in triggerUndoTotals where total >= 2 {
      feedback.suppressedTriggers.insert(trig)
    }

    // 2. Single-token personal vocabulary (typed cleanly >= minCleanVocabCount times)
    let vocabSQL = "SELECT token_canon FROM personal_vocab WHERE clean_count >= ?;"
    var vStmt: OpaquePointer?
    if sqlite3_prepare_v2(db, vocabSQL, -1, &vStmt, nil) == SQLITE_OK {
      sqlite3_bind_int(vStmt, 1, Int32(minCleanVocabCount))
      while sqlite3_step(vStmt) == SQLITE_ROW {
        let tok = columnText(vStmt, index: 0)
        if !tok.isEmpty { feedback.personalWhitelist.insert(tok) }
      }
      sqlite3_finalize(vStmt)
    }
    return feedback
  }

  func recordGraphAutoApplied() {
    guard openIfNeeded() else { return }
    incrementGraphStat(key: "auto_applied")
  }

  func recordGraphUndo(trigger: String, replacement: String, minUndosToSuppress: Int = 1) {
    guard openIfNeeded() else { return }
    let trig = CompactTrigramLM.canonicalize(trigger)
    let rep = CompactTrigramLM.canonicalize(replacement)
    guard !trig.isEmpty, !rep.isEmpty else { return }

    incrementGraphStat(key: "auto_undone")
    let sql = """
      INSERT INTO graph_suppressions (trigger_canon, replacement_canon, undo_count, min_undos)
      VALUES (?, ?, 1, ?)
      ON CONFLICT(trigger_canon, replacement_canon)
      DO UPDATE SET
        undo_count = undo_count + 1,
        min_undos = MIN(min_undos, excluded.min_undos);
      """
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
    defer { sqlite3_finalize(stmt) }
    bindText(stmt, index: 1, value: trig)
    bindText(stmt, index: 2, value: rep)
    sqlite3_bind_int(stmt, 3, Int32(max(1, minUndosToSuppress)))
    sqlite3_step(stmt)
  }

  func recordCleanPersonalToken(_ token: String) {
    guard openIfNeeded() else { return }
    let canon = CompactTrigramLM.canonicalize(token)
    guard (2...20).contains(canon.count) else { return }
    let sql = """
      INSERT INTO personal_vocab (token_canon, clean_count)
      VALUES (?, 1)
      ON CONFLICT(token_canon)
      DO UPDATE SET clean_count = clean_count + 1;
      """
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
    defer { sqlite3_finalize(stmt) }
    bindText(stmt, index: 1, value: canon)
    sqlite3_step(stmt)
  }

  func clearGraphSuppressions() {
    guard openIfNeeded() else { return }
    exec("DELETE FROM graph_suppressions;")
    exec("DELETE FROM personal_vocab;")
  }

  private func incrementGraphStat(key: String) {
    let sql = """
      INSERT INTO graph_stats (key, value) VALUES (?, 1)
      ON CONFLICT(key) DO UPDATE SET value = value + 1;
      """
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
    defer { sqlite3_finalize(stmt) }
    bindText(stmt, index: 1, value: key)
    sqlite3_step(stmt)
  }

  private func fetchGraphStat(key: String) -> Int {
    let sql = "SELECT value FROM graph_stats WHERE key = ?;"
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return 0 }
    defer { sqlite3_finalize(stmt) }
    bindText(stmt, index: 1, value: key)
    return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int64(stmt, 0)) : 0
  }

  private func fetchSuppressionCount() -> Int {
    let sql = "SELECT COUNT(*) FROM graph_suppressions WHERE undo_count >= min_undos;"
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return 0 }
    defer { sqlite3_finalize(stmt) }
    return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int64(stmt, 0)) : 0
  }

  func wipeObservations() {
    guard openIfNeeded() else { return }
    exec("DELETE FROM daily_buckets;")
    exec("DELETE FROM dismissed_suggestions;")
    exec("DELETE FROM personal_vocab;")
  }

  func wipeEverything() {
    guard openIfNeeded() else { return }
    exec("DELETE FROM daily_buckets;")
    exec("DELETE FROM approved_rules;")
    exec("DELETE FROM dismissed_suggestions;")
    exec("DELETE FROM graph_suppressions;")
    exec("DELETE FROM graph_stats;")
    exec("DELETE FROM personal_vocab;")
  }

  // MARK: - Helpers

  static func dayBucketString(for date: Date) -> String {
    let comps = Calendar.current.dateComponents([.year, .month, .day], from: date)
    return String(
      format: "%04d-%02d-%02d", comps.year ?? 1970, comps.month ?? 1, comps.day ?? 1)
  }

  private func windowStartDay(windowDays: Int, referenceDate: Date) -> String {
    let offset = -max(0, windowDays - 1)
    let start =
      Calendar.current.date(byAdding: .day, value: offset, to: referenceDate) ?? referenceDate
    return Self.dayBucketString(for: start)
  }

  private func fetchDismissedKeys() -> Set<String> {
    let sql = "SELECT suggestion_key FROM dismissed_suggestions;"
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
    defer { sqlite3_finalize(stmt) }
    var keys = Set<String>()
    while sqlite3_step(stmt) == SQLITE_ROW {
      keys.insert(columnText(stmt, index: 0))
    }
    return keys
  }

  private func fetchTopValues(
    column: String,
    startDay: String,
    triggerOutput: String,
    triggerRaw: String,
    replacement: String,
    limit: Int
  ) -> [String] {
    let sql = """
      SELECT \(column), SUM(count) AS total
      FROM daily_buckets
      WHERE day_bucket >= ?
        AND trigger_output = ?
        AND trigger_raw = ?
        AND replacement = ?
        AND \(column) != ''
      GROUP BY \(column)
      ORDER BY total DESC
      LIMIT ?;
      """
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
    defer { sqlite3_finalize(stmt) }

    bindText(stmt, index: 1, value: startDay)
    bindText(stmt, index: 2, value: triggerOutput)
    bindText(stmt, index: 3, value: triggerRaw)
    bindText(stmt, index: 4, value: replacement)
    sqlite3_bind_int(stmt, 5, Int32(limit))

    var values: [String] = []
    while sqlite3_step(stmt) == SQLITE_ROW {
      let value = columnText(stmt, index: 0)
      if !value.isEmpty { values.append(value) }
    }
    return values
  }

  private func openIfNeeded() -> Bool {
    if db != nil { return true }

    let dir = databaseURL.deletingLastPathComponent()
    try? FileManager.default.createDirectory(
      at: dir,
      withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700]
    )

    var handle: OpaquePointer?
    let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
    guard sqlite3_open_v2(databaseURL.path, &handle, flags, nil) == SQLITE_OK, let handle else {
      if let handle { sqlite3_close(handle) }
      Log.smart.error("Failed to open smart learning SQLite database")
      return false
    }

    db = handle
    chmod(databaseURL.path, 0o600)
    sqlite3_busy_timeout(handle, 1000)

    exec("PRAGMA journal_mode=WAL;")
    exec(
      """
      CREATE TABLE IF NOT EXISTS daily_buckets (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        day_bucket TEXT NOT NULL,
        trigger_output TEXT NOT NULL,
        trigger_raw TEXT NOT NULL,
        replacement TEXT NOT NULL,
        category TEXT NOT NULL,
        app_bundle_id TEXT NOT NULL,
        previous_word TEXT NOT NULL,
        count INTEGER NOT NULL DEFAULT 1,
        confidence_sum REAL NOT NULL DEFAULT 0.9,
        UNIQUE(day_bucket, trigger_output, trigger_raw, replacement, category, app_bundle_id, previous_word)
      );
      """
    )
    exec("CREATE INDEX IF NOT EXISTS idx_daily_buckets_day ON daily_buckets(day_bucket);")
    exec(
      """
      CREATE TABLE IF NOT EXISTS approved_rules (
        id TEXT PRIMARY KEY,
        trigger_output TEXT NOT NULL,
        trigger_raw TEXT NOT NULL,
        replacement TEXT NOT NULL,
        category TEXT NOT NULL,
        scope_json TEXT NOT NULL,
        prev_words_json TEXT NOT NULL,
        is_enabled INTEGER NOT NULL,
        created_at REAL NOT NULL,
        applied_count INTEGER NOT NULL DEFAULT 0,
        undo_count INTEGER NOT NULL DEFAULT 0
      );
      """
    )
    exec(
      """
      CREATE TABLE IF NOT EXISTS dismissed_suggestions (
        suggestion_key TEXT PRIMARY KEY
      );
      """
    )
    exec(
      """
      CREATE TABLE IF NOT EXISTS graph_suppressions (
        trigger_canon TEXT NOT NULL,
        replacement_canon TEXT NOT NULL,
        undo_count INTEGER NOT NULL DEFAULT 1,
        min_undos INTEGER NOT NULL DEFAULT 1,
        PRIMARY KEY (trigger_canon, replacement_canon)
      );
      """
    )
    // Safe forward migration if table already existed without `min_undos`
    _ = execResult(
      "ALTER TABLE graph_suppressions ADD COLUMN min_undos INTEGER NOT NULL DEFAULT 1;")
    exec(
      """
      CREATE TABLE IF NOT EXISTS graph_stats (
        key TEXT PRIMARY KEY,
        value INTEGER NOT NULL DEFAULT 0
      );
      """
    )
    exec(
      """
      CREATE TABLE IF NOT EXISTS personal_vocab (
        token_canon TEXT PRIMARY KEY,
        clean_count INTEGER NOT NULL DEFAULT 1
      );
      """
    )
    return true
  }

  private func exec(_ sql: String) {
    _ = execResult(sql)
  }

  @discardableResult
  private func execResult(_ sql: String) -> Int32 {
    guard let db else { return SQLITE_MISUSE }
    return sqlite3_exec(db, sql, nil, nil, nil)
  }

  private func bindText(_ stmt: OpaquePointer?, index: Int32, value: String) {
    sqlite3_bind_text(stmt, index, value, -1, sqliteTransient)
  }

  private func columnText(_ stmt: OpaquePointer?, index: Int32) -> String {
    guard let cString = sqlite3_column_text(stmt, index) else { return "" }
    return String(cString: cString)
  }
}
