//
//  SmartSettingsView.swift
//  Caffee
//

import AppKit
import SwiftUI

private enum SmartCategoryFilter: String, CaseIterable, Identifiable {
  case all
  case typo
  case engVi

  var id: String { rawValue }

  var title: String {
    switch self {
    case .all: return "Tất cả"
    case .typo: return "Lỗi gõ"
    case .engVi: return "Anh–Việt"
    }
  }
}

/// Settings tab for opt-in local typo/Eng-Vi learning, suggestions, active rules, and privacy.
struct SmartSettingsView: View {
  @Environment(AppState.self) var appState
  @State private var categoryFilter: SmartCategoryFilter = .all
  @State private var showingAddRuleSheet = false
  @State private var showingVaultSheet = false
  @State private var showingWipeObservationsConfirm = false
  @State private var showingWipeAllConfirm = false

  private var smart: SmartTypingService { appState.smart }

  private var filteredSuggestions: [CorrectionSuggestion] {
    smart.suggestions.filter { item in
      switch categoryFilter {
      case .all: return true
      case .typo: return !item.category.isEngVi
      case .engVi: return item.category.isEngVi
      }
    }
  }

  private var runningAppsNotExcluded: [String] {
    let excluded = smart.excludedApps
    let ids = Set(
      NSWorkspace.shared.runningApplications
        .filter { $0.activationPolicy == .regular }
        .compactMap(\.bundleIdentifier)
        .filter { !excluded.contains($0) && $0 != appState.bundleId }
    )
    return ids.sorted {
      AppInfo.name(for: $0).localizedCaseInsensitiveCompare(AppInfo.name(for: $1))
        == .orderedAscending
    }
  }

  var body: some View {
    @Bindable var smart = appState.smart
    Form {
      Section {
        Picker("Chế độ hoạt động", selection: $smart.mode) {
          ForEach(SmartLearningMode.allCases, id: \.self) { mode in
            Text(mode.title).tag(mode)
          }
        }
        if smart.mode == .smartGlide {
          Toggle(
            "Tự sửa trượt nhịp dấu Telex sau Space (vd: lfa → là, thfi → thì)",
            isOn: $smart.autoFixTelexToneOrder
          )
        }
      } header: {
        Text("Học & Tự sửa thông minh")
      } footer: {
        Text(
          "Mặc định tắt. Khi bật, Caffee chỉ lưu bộ đếm ẩn danh theo ngày trên máy (không nhật ký gõ, tắt ở ô mật khẩu). Chỉ tự sửa sau Space với các luật bạn duyệt; bấm ⌫ lần đầu trong 3 giây để hoàn tác."
        )
      }

      if smart.mode != .off || !smart.rules.isEmpty || smart.stats.totalObserved > 0 {
        Section {
          HStack(spacing: 10) {
            SmartStatTile(title: "Phát hiện", value: "\(smart.stats.totalObserved)")
            SmartStatTile(title: "Chờ duyệt", value: "\(smart.stats.pendingSuggestions)")
            SmartStatTile(title: "Luật bật", value: "\(smart.stats.activeRulesCount)")
            SmartStatTile(title: "Đã tự cứu", value: "\(smart.stats.totalAutoApplied)")
          }
          .padding(.vertical, 2)

          Picker("Khoảng thời gian", selection: $smart.selectedWindow) {
            ForEach(SmartTimeWindow.allCases) { window in
              Text(window.title).tag(window)
            }
          }
          .pickerStyle(.segmented)

          Picker("Nhóm gợi ý", selection: $categoryFilter) {
            ForEach(SmartCategoryFilter.allCases) { filter in
              Text(filter.title).tag(filter)
            }
          }
          .pickerStyle(.segmented)
        } header: {
          Text("Tổng quan")
        }

        Section {
          if filteredSuggestions.isEmpty {
            Text(
              "Chưa có gợi ý nào trong \(smart.selectedWindow.title.lowercased()) qua. Gợi ý xuất hiện khi một lỗi gõ hoặc hủy dấu Anh–Việt lặp lại ít nhất 2 lần."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
          } else {
            ForEach(filteredSuggestions) { suggestion in
              SuggestionRow(
                suggestion: suggestion,
                onApprove: { scope, prevWords in
                  Task {
                    await smart.approveSuggestion(
                      suggestion, scope: scope, requiredPreviousWords: prevWords)
                  }
                },
                onDismiss: {
                  Task { await smart.dismissSuggestion(suggestion) }
                }
              )
            }
          }
        } header: {
          Text("Gợi ý cho bạn (\(filteredSuggestions.count))")
        }

        Section {
          if smart.rules.isEmpty {
            Text("Chưa có luật nào được bật. Duyệt từ gợi ý phía trên hoặc thêm thủ công.")
              .font(.caption)
              .foregroundStyle(.secondary)
          } else {
            ForEach(smart.rules) { rule in
              SmartRuleRow(
                rule: rule,
                onToggle: { Task { await smart.toggleRule(id: rule.id) } },
                onDelete: { Task { await smart.deleteRule(id: rule.id) } }
              )
            }
          }

          Button("Thêm luật thủ công…", systemImage: "plus.circle") {
            showingAddRuleSheet = true
          }
        } header: {
          Text("Luật tự lướt sau Space (\(smart.rules.count))")
        }

        Section {
          Picker("Tự xóa dữ liệu học sau", selection: $smart.retentionDays) {
            ForEach(SmartTimeWindow.allCases) { window in
              Text(window.title).tag(window.rawValue)
            }
          }

          ForEach(Array(smart.excludedApps).sorted(), id: \.self) { bundleId in
            HStack {
              Image(nsImage: AppInfo.icon(for: bundleId))
                .resizable()
                .frame(width: 18, height: 18)
              Text(AppInfo.name(for: bundleId))
              Spacer()
              Button("Bỏ loại trừ", systemImage: "minus.circle") {
                smart.removeExcludedApp(bundleId)
              }
              .labelStyle(.iconOnly)
              .buttonStyle(.borderless)
              .help("Cho phép học lại trong ứng dụng này")
            }
          }

          Menu("Thêm ứng dụng loại trừ…") {
            if runningAppsNotExcluded.isEmpty {
              Text("Không còn ứng dụng đang chạy nào")
            } else {
              ForEach(runningAppsNotExcluded, id: \.self) { bundleId in
                Button(AppInfo.name(for: bundleId)) {
                  smart.addExcludedApp(bundleId)
                }
              }
            }
          }

          LabeledContent("Dung lượng dữ liệu cục bộ") {
            Text(
              ByteCountFormatter.string(
                fromByteCount: smart.stats.databaseSizeBytes, countStyle: .file)
            )
            .foregroundStyle(.secondary)
          }

          HStack {
            Button("Xem dữ liệu đang lưu…") {
              Task {
                await smart.loadRawBuckets()
                showingVaultSheet = true
              }
            }
            Spacer()
            Button("Xóa lịch sử học", role: .destructive) {
              showingWipeObservationsConfirm = true
            }
            Button("Xóa toàn bộ", role: .destructive) {
              showingWipeAllConfirm = true
            }
          }
        } header: {
          Text("Quyền riêng tư & Dữ liệu cục bộ")
        } footer: {
          Text(
            "Các trình quản lý mật khẩu (1Password, Bitwarden, Passwords, Keychain…) và ô Secure Input luôn bị loại trừ tự động."
          )
        }
      }
    }
    .formStyle(.grouped)
    .frame(minHeight: 380)
    .task {
      await smart.refresh()
    }
    .sheet(isPresented: $showingAddRuleSheet) {
      AddManualRuleSheet { triggerOut, triggerRaw, replacement, scope, prevWords in
        Task {
          await smart.addManualRule(
            triggerOutput: triggerOut,
            triggerRaw: triggerRaw,
            replacement: replacement,
            category: .manual,
            scope: scope,
            requiredPreviousWords: prevWords
          )
        }
      }
    }
    .sheet(isPresented: $showingVaultSheet) {
      SmartVaultInspectorSheet(rows: smart.rawBuckets)
    }
    .confirmationDialog(
      "Xóa lịch sử học cục bộ?",
      isPresented: $showingWipeObservationsConfirm,
      titleVisibility: .visible
    ) {
      Button("Xóa lịch sử học (giữ lại luật đã duyệt)", role: .destructive) {
        Task { await smart.wipeObservations() }
      }
      Button("Hủy", role: .cancel) {}
    }
    .confirmationDialog(
      "Xóa toàn bộ dữ liệu học và tất cả luật?",
      isPresented: $showingWipeAllConfirm,
      titleVisibility: .visible
    ) {
      Button("Xóa toàn bộ", role: .destructive) {
        Task { await smart.wipeEverything() }
      }
      Button("Hủy", role: .cancel) {}
    }
  }
}

private struct SmartStatTile: View {
  let title: String
  let value: String

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(title)
        .font(.caption)
        .foregroundStyle(.secondary)
      Text(value)
        .font(.title3.weight(.semibold))
        .monospacedDigit()
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(8)
    .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
  }
}

private struct SuggestionRow: View {
  let suggestion: CorrectionSuggestion
  let onApprove: (RuleScope, Set<String>) -> Void
  let onDismiss: () -> Void

  private var triggerLabel: String {
    if let raw = suggestion.triggerRaw, raw != suggestion.triggerOutput {
      return "\(raw) (→ \(suggestion.triggerOutput))"
    }
    return suggestion.triggerOutput
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .center, spacing: 8) {
        Text(triggerLabel)
          .font(.system(.body, design: .monospaced))
        Image(systemName: "arrow.right")
          .font(.caption)
          .foregroundStyle(.secondary)
        Text(suggestion.replacement)
          .font(.body.weight(.semibold))

        Text(suggestion.category.title)
          .font(.caption2.weight(.medium))
          .padding(.horizontal, 6)
          .padding(.vertical, 2)
          .background(.tint.opacity(0.14), in: Capsule())

        Spacer()

        Menu {
          Button("Áp dụng cho mọi ứng dụng") {
            onApprove(.allApps, [])
          }
          if !suggestion.topPreviousWords.isEmpty {
            Button("Chỉ khi đứng sau: \(suggestion.topPreviousWords.joined(separator: ", "))") {
              onApprove(.allApps, Set(suggestion.topPreviousWords))
            }
          }
          if let topApp = suggestion.topApps.first, !topApp.isEmpty {
            Button("Chỉ trong \(AppInfo.name(for: topApp))") {
              onApprove(.apps([topApp]), [])
            }
          }
        } label: {
          Text("Thêm")
        } primaryAction: {
          let defaultPrev: Set<String> =
            suggestion.category.isEngVi && !suggestion.topPreviousWords.isEmpty
            ? Set(suggestion.topPreviousWords)
            : []
          onApprove(.allApps, defaultPrev)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)

        Button("Bỏ qua", systemImage: "xmark", action: onDismiss)
          .labelStyle(.iconOnly)
          .buttonStyle(.borderless)
          .help("Ẩn gợi ý này")
      }

      HStack(spacing: 8) {
        Text("\(suggestion.totalCount) lần · \(suggestion.distinctDays) ngày")
          .font(.caption)
          .foregroundStyle(.secondary)

        if !suggestion.topPreviousWords.isEmpty {
          Text("Sau từ: \(suggestion.topPreviousWords.joined(separator: ", "))")
            .font(.caption)
            .foregroundStyle(.secondary)
        }

        if !suggestion.topApps.isEmpty {
          Text(
            suggestion.topApps
              .filter { !$0.isEmpty }
              .map { AppInfo.name(for: $0) }
              .joined(separator: ", ")
          )
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
        }
      }
    }
    .padding(.vertical, 2)
  }
}

private struct SmartRuleRow: View {
  let rule: SmartRule
  let onToggle: () -> Void
  let onDelete: () -> Void

  private var scopeDescription: String {
    var parts: [String] = []
    switch rule.scope {
    case .allApps:
      parts.append("Mọi app")
    case .apps(let ids):
      parts.append(ids.map { AppInfo.name(for: $0) }.sorted().joined(separator: ", "))
    }
    if !rule.requiredPreviousWords.isEmpty {
      parts.append("Sau: \(rule.requiredPreviousWords.sorted().joined(separator: ", "))")
    }
    parts.append("Đã cứu \(rule.appliedCount)")
    if rule.undoCount > 0 {
      parts.append("Hoàn tác \(rule.undoCount)")
    }
    return parts.joined(separator: " · ")
  }

  var body: some View {
    HStack(spacing: 10) {
      Toggle(
        isOn: Binding(
          get: { rule.isEnabled },
          set: { _ in onToggle() }
        )
      ) {
        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 6) {
            if let raw = rule.triggerRaw, raw != rule.triggerOutput {
              Text("\(rule.triggerOutput) (\(raw))")
                .font(.system(.body, design: .monospaced))
            } else {
              Text(rule.triggerOutput)
                .font(.system(.body, design: .monospaced))
            }
            Image(systemName: "arrow.right")
              .font(.caption)
              .foregroundStyle(.secondary)
            Text(rule.replacement)
              .font(.body.weight(.medium))
          }
          Text(scopeDescription)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }

      Button("Xóa luật", systemImage: "trash", role: .destructive, action: onDelete)
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .help("Xóa luật này")
    }
    .padding(.vertical, 2)
  }
}

private struct AddManualRuleSheet: View {
  @Environment(\.dismiss) private var dismiss
  @State private var triggerOutput = ""
  @State private var triggerRaw = ""
  @State private var replacement = ""
  @State private var prevWordsText = ""

  let onAdd: (String, String?, String, RuleScope, Set<String>) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Thêm luật tự sửa sau Space")
        .font(.headline)

      Form {
        TextField("Chữ hiển thị trên màn hình (vd: fgox hoặc í)", text: $triggerOutput)
        TextField("Phím gõ thô nếu có (tùy chọn, vd: is)", text: $triggerRaw)
        TextField("Đổi thành (vd: gõ hoặc is)", text: $replacement)
        TextField("Chỉ sửa sau các từ (tùy chọn, ngăn cách dấu phẩy)", text: $prevWordsText)
      }
      .formStyle(.grouped)

      HStack {
        Spacer()
        Button("Hủy") { dismiss() }
        Button("Lưu luật") {
          let prev = Set(
            prevWordsText
              .split(separator: ",")
              .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
              .filter { !$0.isEmpty }
          )
          onAdd(
            triggerOutput,
            triggerRaw.isEmpty ? nil : triggerRaw,
            replacement,
            .allApps,
            prev
          )
          dismiss()
        }
        .buttonStyle(.borderedProminent)
        .disabled(
          triggerOutput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || replacement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        )
      }
    }
    .padding(16)
    .frame(width: 440)
  }
}

private struct SmartVaultInspectorSheet: View {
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
      }

      if rows.isEmpty {
        Text("Kho dữ liệu đang trống.")
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        List(rows) { row in
          HStack(spacing: 10) {
            Text(row.dayBucket)
              .font(.system(.caption, design: .monospaced))
              .foregroundStyle(.secondary)
            Text(row.triggerRaw ?? row.triggerOutput)
              .font(.system(.caption, design: .monospaced))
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
        .listStyle(.inset)
      }
    }
    .padding(16)
    .frame(width: 560, height: 380)
  }
}
