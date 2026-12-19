//
//  SmartRuleSheets.swift
//  Caffee
//
//  Modal sheets for adding/editing replacement rules, previewing imports,
//  and inspecting local daily bucket storage.
//

import AppKit
import SwiftUI

private enum RuleScopeMode: String, CaseIterable, Identifiable {
  case allApps
  case specificApps

  var id: String { rawValue }

  var title: String {
    switch self {
    case .allApps: return "Mọi ứng dụng"
    case .specificApps: return "Chỉ ứng dụng đã chọn"
    }
  }
}

/// Add or edit a Smart replacement rule with live preview and optional app/context scope.
struct RuleEditorSheet: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(AppState.self) private var appState

  let existingRule: SmartRule?
  let onSave: (String, String?, String, RuleScope, Set<String>) -> Void

  @State private var triggerOutput: String
  @State private var triggerRaw: String
  @State private var replacement: String
  @State private var prevWordsText: String
  @State private var scopeMode: RuleScopeMode
  @State private var selectedApps: Set<String>
  @State private var isAdvancedExpanded: Bool

  init(
    existingRule: SmartRule? = nil,
    onSave: @escaping (String, String?, String, RuleScope, Set<String>) -> Void
  ) {
    self.existingRule = existingRule
    self.onSave = onSave

    let hasAdvanced =
      existingRule.map {
        $0.triggerRaw != nil || !$0.requiredPreviousWords.isEmpty || !$0.scope.isAllApps
      } ?? false

    _triggerOutput = State(initialValue: existingRule?.triggerOutput ?? "")
    _triggerRaw = State(initialValue: existingRule?.triggerRaw ?? "")
    _replacement = State(initialValue: existingRule?.replacement ?? "")
    _prevWordsText = State(
      initialValue: existingRule?.requiredPreviousWords.sorted().joined(separator: ", ") ?? ""
    )

    if let rule = existingRule, case .apps(let ids) = rule.scope {
      _scopeMode = State(initialValue: .specificApps)
      _selectedApps = State(initialValue: ids)
    } else {
      _scopeMode = State(initialValue: .allApps)
      _selectedApps = State(initialValue: [])
    }
    _isAdvancedExpanded = State(initialValue: hasAdvanced)
  }

  private var cleanedTrigger: String {
    triggerOutput.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private var cleanedReplacement: String {
    replacement.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private var availableAppsToAdd: [String] {
    let running = NSWorkspace.shared.runningApplications
      .filter { $0.activationPolicy == .regular }
      .compactMap(\.bundleIdentifier)
    let candidates = Set(running).union(appState.store.knownApps)
      .subtracting(selectedApps)
      .subtracting([appState.bundleId])
    return candidates.sorted {
      AppInfo.name(for: $0).localizedCaseInsensitiveCompare(AppInfo.name(for: $1))
        == .orderedAscending
    }
  }

  private var canSave: Bool {
    !cleanedTrigger.isEmpty
      && !cleanedReplacement.isEmpty
      && (scopeMode == .allApps || !selectedApps.isEmpty)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text(existingRule == nil ? "Thêm từ thay thế" : "Chỉnh sửa từ thay thế")
          .font(.headline)
        Spacer()
      }

      // Live preview card
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 8) {
          Text(cleanedTrigger.isEmpty ? "từ gõ" : cleanedTrigger.lowercased())
            .font(.system(.body, design: .monospaced).weight(.medium))
            .foregroundStyle(cleanedTrigger.isEmpty ? .tertiary : .primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))

          Text("+ ␣")
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)

          Image(systemName: "arrow.right")
            .font(.caption)
            .foregroundStyle(.secondary)

          Text(cleanedReplacement.isEmpty ? "từ thay thế" : cleanedReplacement)
            .font(.body.weight(.semibold))
            .foregroundStyle(cleanedReplacement.isEmpty ? .tertiary : .primary)

          Spacer()
        }

        Text("Tự giữ kiểu viết hoa (vd: Fgox → Gõ, FGOX → GÕ)")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      .padding(12)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
      .overlay {
        RoundedRectangle(cornerRadius: 10)
          .strokeBorder(.separator.opacity(0.6), lineWidth: 1)
      }

      Form {
        Section {
          TextField("Khi gõ", text: $triggerOutput, prompt: Text("vd: fgox, dc, k"))
          TextField("Thay thế thành", text: $replacement, prompt: Text("vd: gõ, được, không"))
        }

        Section {
          DisclosureGroup(
            "Tùy chọn nâng cao (phạm vi app, ngữ cảnh)",
            isExpanded: $isAdvancedExpanded
          ) {
            TextField(
              "Phím gõ thô",
              text: $triggerRaw,
              prompt: Text("Tùy chọn, vd: is khi màn hình hiện í")
            )
            TextField(
              "Chỉ sửa sau từ",
              text: $prevWordsText,
              prompt: Text("Ngăn cách dấu phẩy, vd: this, it")
            )

            Picker("Phạm vi ứng dụng", selection: $scopeMode) {
              ForEach(RuleScopeMode.allCases) { mode in
                Text(mode.title).tag(mode)
              }
            }

            if scopeMode == .specificApps {
              ForEach(selectedApps.sorted(), id: \.self) { bundleId in
                HStack(spacing: 8) {
                  Image(nsImage: AppInfo.icon(for: bundleId))
                    .resizable()
                    .frame(width: 16, height: 16)
                  Text(AppInfo.name(for: bundleId))
                  Spacer()
                  Button("Bỏ ứng dụng", systemImage: "minus.circle") {
                    selectedApps.remove(bundleId)
                  }
                  .labelStyle(.iconOnly)
                  .buttonStyle(.borderless)
                }
              }

              Menu("Thêm ứng dụng…") {
                if availableAppsToAdd.isEmpty {
                  Text("Không còn ứng dụng nào khả dụng")
                } else {
                  ForEach(availableAppsToAdd, id: \.self) { bundleId in
                    Button(AppInfo.name(for: bundleId)) {
                      selectedApps.insert(bundleId)
                    }
                  }
                }
              }
            }
          }
        }
      }
      .formStyle(.grouped)
      .scrollContentBackground(.hidden)
      .frame(maxHeight: 280)

      HStack {
        Spacer()
        Button("Hủy") { dismiss() }
          .keyboardShortcut(.cancelAction)
        Button("Lưu") {
          let prev = Set(
            prevWordsText
              .split(separator: ",")
              .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
              .filter { !$0.isEmpty }
          )
          let cleanedRaw = triggerRaw.trimmingCharacters(in: .whitespacesAndNewlines)
          let scope: RuleScope = scopeMode == .allApps ? .allApps : .apps(selectedApps)
          onSave(
            cleanedTrigger,
            cleanedRaw.isEmpty ? nil : cleanedRaw,
            cleanedReplacement,
            scope,
            prev
          )
          dismiss()
        }
        .buttonStyle(.borderedProminent)
        .keyboardShortcut(.defaultAction)
        .disabled(!canSave)
      }
    }
    .padding(16)
    .frame(width: 470)
  }
}

/// Preview sheet before importing replacement rules from JSON or plain text.
struct ImportRulesSheet: View {
  @Environment(\.dismiss) private var dismiss

  let fileName: String
  let parseResult: SmartRulesParseResult
  let existingRules: [SmartRule]
  let onImport: ([ExportedSmartRule], SmartRulesImportStrategy) -> Void

  @State private var strategy: SmartRulesImportStrategy = .mergeSkipExisting

  private var previewItems: [SmartRulesImportPreviewItem] {
    SmartRulesCodec.preview(imported: parseResult.rules, existing: existingRules)
  }

  private var newCount: Int {
    previewItems.filter { $0.status == .new }.count
  }

  private var conflictCount: Int {
    previewItems.filter {
      if case .conflict = $0.status { return true }
      return false
    }.count
  }

  private var unchangedCount: Int {
    previewItems.filter { $0.status == .unchanged }.count
  }

  private var actionableCount: Int {
    switch strategy {
    case .replaceAll:
      return previewItems.count
    case .mergeSkipExisting:
      return newCount
    case .mergeOverwriteExisting:
      return newCount + conflictCount
    }
  }

  private var actionButtonTitle: String {
    switch strategy {
    case .replaceAll:
      return "Thay thế bằng \(parseResult.rules.count) từ"
    case .mergeSkipExisting, .mergeOverwriteExisting:
      return actionableCount > 0 ? "Nhập \(actionableCount) từ" : "Không có thay đổi"
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      // Header
      HStack(spacing: 10) {
        Image(systemName: "doc.text")
          .font(.title2)
          .foregroundStyle(.tint)
          .frame(width: 34, height: 34)
          .background(.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))

        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 6) {
            Text(fileName)
              .font(.headline)
              .lineLimit(1)
            Text(parseResult.format.shortLabel)
              .font(.caption2.weight(.semibold))
              .padding(.horizontal, 6)
              .padding(.vertical, 2)
              .background(.tint.opacity(0.14), in: Capsule())
          }
          HStack(spacing: 6) {
            ImportStatChip(title: "Tổng \(parseResult.rules.count)", color: .secondary)
            ImportStatChip(title: "Mới \(newCount)", color: .green)
            if conflictCount + unchangedCount > 0 {
              ImportStatChip(
                title: strategy == .mergeSkipExisting
                  ? "Bỏ qua trùng \(conflictCount + unchangedCount)"
                  : "Trùng \(conflictCount + unchangedCount)",
                color: .orange
              )
            }
            if parseResult.duplicateCount > 0 {
              ImportStatChip(
                title: "Bỏ trùng \(parseResult.duplicateCount)",
                color: .secondary
              )
            }
            if parseResult.invalidLineCount > 0 {
              ImportStatChip(
                title: "Bỏ qua \(parseResult.invalidLineCount) dòng lỗi",
                color: .red
              )
            }
          }
        }
        Spacer()
      }

      // Strategy Picker
      VStack(alignment: .leading, spacing: 6) {
        Picker("Khi gặp từ đã có", selection: $strategy) {
          ForEach(SmartRulesImportStrategy.allCases) { option in
            Text(option.title).tag(option)
          }
        }

        if strategy == .replaceAll && !existingRules.isEmpty {
          Label(
            "Thao tác này sẽ xóa toàn bộ \(existingRules.count) từ thay thế hiện tại.",
            systemImage: "exclamationmark.triangle.fill"
          )
          .font(.caption)
          .foregroundStyle(.orange)
        }
      }

      // Preview list
      List(previewItems) { item in
        HStack(spacing: 8) {
          VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
              Text(item.rule.trigger)
                .font(.system(.body, design: .monospaced))
              Image(systemName: "arrow.right")
                .font(.caption)
                .foregroundStyle(.secondary)
              Text(item.rule.replacement)
                .font(.body.weight(.semibold))
            }

            if let subtitle = itemSubtitle(for: item.rule) {
              Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
          }

          Spacer()

          statusBadge(for: item)
        }
        .padding(.vertical, 2)
      }
      .listStyle(.inset(alternatesRowBackgrounds: true))
      .clipShape(.rect(cornerRadius: 8))
      .overlay {
        RoundedRectangle(cornerRadius: 8)
          .strokeBorder(.separator.opacity(0.5), lineWidth: 1)
      }

      // Footer
      HStack {
        Spacer()
        Button("Hủy") { dismiss() }
          .keyboardShortcut(.cancelAction)
        Button(actionButtonTitle) {
          onImport(parseResult.rules, strategy)
          dismiss()
        }
        .buttonStyle(.borderedProminent)
        .keyboardShortcut(.defaultAction)
        .disabled(actionableCount == 0)
      }
    }
    .padding(16)
    .frame(width: 520, height: 430)
  }

  private func itemSubtitle(for rule: ExportedSmartRule) -> String? {
    var parts: [String] = []
    if let raw = rule.triggerRaw, raw != rule.trigger {
      parts.append("Phím: \(raw)")
    }
    if let apps = rule.apps, !apps.isEmpty {
      parts.append(apps.map { AppInfo.name(for: $0) }.joined(separator: ", "))
    }
    if let prev = rule.previousWords, !prev.isEmpty {
      parts.append("Sau: \(prev.joined(separator: ", "))")
    }
    if rule.enabled == false {
      parts.append("Đang tắt")
    }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  @ViewBuilder
  private func statusBadge(for item: SmartRulesImportPreviewItem) -> some View {
    switch strategy {
    case .replaceAll:
      ImportStatusCapsule(label: "Thay thế", tint: .blue)
    case .mergeSkipExisting:
      switch item.status {
      case .new:
        ImportStatusCapsule(label: "Mới", tint: .green)
      case .unchanged, .conflict:
        ImportStatusCapsule(label: "Bỏ qua", tint: .secondary)
      }
    case .mergeOverwriteExisting:
      switch item.status {
      case .new:
        ImportStatusCapsule(label: "Mới", tint: .green)
      case .unchanged:
        ImportStatusCapsule(label: "Bỏ qua", tint: .secondary)
      case .conflict:
        ImportStatusCapsule(label: "Cập nhật", tint: .orange)
      }
    }
  }
}

private struct ImportStatChip: View {
  let title: String
  let color: Color

  var body: some View {
    Text(title)
      .font(.caption2.weight(.medium))
      .foregroundStyle(color)
      .padding(.horizontal, 6)
      .padding(.vertical, 2)
      .background(color.opacity(0.12), in: Capsule())
  }
}

private struct ImportStatusCapsule: View {
  let label: String
  let tint: Color

  var body: some View {
    Text(label)
      .font(.caption2.weight(.semibold))
      .foregroundStyle(tint)
      .padding(.horizontal, 7)
      .padding(.vertical, 2)
      .background(tint.opacity(0.14), in: Capsule())
  }
}

/// Inspector sheet showing local-only daily bucket counters.
struct SmartVaultInspectorSheet: View {
  @Environment(\.dismiss) private var dismiss
  let rows: [DailyBucketRow]

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        VStack(alignment: .leading, spacing: 2) {
          Text("Dữ liệu học cục bộ (Daily Buckets)")
            .font(.headline)
          Text("Chỉ lưu bộ đếm theo ngày — không lưu giờ:phút hay nội dung văn bản bạn gõ.")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        Spacer()
        Button("Đóng") { dismiss() }
          .keyboardShortcut(.cancelAction)
      }

      if rows.isEmpty {
        ContentUnavailableView(
          "Kho dữ liệu đang trống",
          systemImage: "tray",
          description: Text("Chưa có bộ đếm sửa lỗi nào được ghi nhận.")
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        List(rows) { row in
          HStack(spacing: 10) {
            Text(row.dayBucket)
              .font(.system(.caption, design: .monospaced))
              .foregroundStyle(.secondary)
            Text(row.triggerRaw ?? row.triggerOutput)
              .font(.system(.caption, design: .monospaced))
              .padding(.horizontal, 5)
              .padding(.vertical, 1)
              .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
            Image(systemName: "arrow.right")
              .font(.caption2)
              .foregroundStyle(.secondary)
            Text(row.replacement)
              .font(.caption.weight(.semibold))
            if let prev = row.previousWord {
              Text("(sau: \(prev))")
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            Text("×\(row.count)")
              .font(.system(.caption, design: .monospaced))
              .foregroundStyle(.secondary)
          }
        }
        .listStyle(.inset(alternatesRowBackgrounds: true))
        .clipShape(.rect(cornerRadius: 8))
      }
    }
    .padding(16)
    .frame(width: 560, height: 380)
  }
}
