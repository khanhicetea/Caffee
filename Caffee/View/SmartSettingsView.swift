//
//  SmartSettingsView.swift
//  Caffee
//
//  Visual Smart Mode settings pane with mode cards, searchable replacement rules,
//  import/export, suggestion review, and privacy controls.
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

private enum SmartSubTab: String, CaseIterable, Identifiable {
  case rules
  case suggestions
  case privacy

  var id: String { rawValue }
}

private enum SmartRuleFilter: String, CaseIterable, Identifiable {
  case all
  case enabled
  case disabled
  case manual
  case learned

  var id: String { rawValue }

  var title: String {
    switch self {
    case .all: return "Tất cả"
    case .enabled: return "Đang bật"
    case .disabled: return "Đang tắt"
    case .manual: return "Thủ công"
    case .learned: return "Đã học"
    }
  }
}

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

private enum RuleEditorTarget: Identifiable {
  case add
  case edit(SmartRule)

  var id: String {
    switch self {
    case .add: return "add"
    case .edit(let rule): return rule.id.uuidString
    }
  }

  var existingRule: SmartRule? {
    switch self {
    case .add: return nil
    case .edit(let rule): return rule
    }
  }
}

private struct ImportRulesPayload: Identifiable {
  let id = UUID()
  let fileName: String
  let parseResult: SmartRulesParseResult
}

private struct FeedbackBannerState: Equatable {
  let message: String
  let isError: Bool
  let revealURL: URL?
}

/// Settings tab for opt-in local typo/Eng-Vi learning, replacement rules, import/export, and privacy.
struct SmartSettingsView: View {
  @Environment(AppState.self) var appState

  @State private var selectedTab: SmartSubTab = .rules
  @State private var hasSelectedInitialTab = false
  @State private var ruleSearchText = ""
  @State private var ruleFilter: SmartRuleFilter = .all
  @State private var categoryFilter: SmartCategoryFilter = .all

  @State private var editorTarget: RuleEditorTarget?
  @State private var importPayload: ImportRulesPayload?
  @State private var showingVaultSheet = false
  @State private var showingWipeObservationsConfirm = false
  @State private var showingWipeAllConfirm = false
  @State private var feedbackBanner: FeedbackBannerState?

  private var smart: SmartTypingService { appState.smart }

  private var filteredRules: [SmartRule] {
    let query = ruleSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
    return smart.rules.filter { rule in
      switch ruleFilter {
      case .all: break
      case .enabled: guard rule.isEnabled else { return false }
      case .disabled: guard !rule.isEnabled else { return false }
      case .manual: guard rule.category == .manual else { return false }
      case .learned: guard rule.category != .manual else { return false }
      }

      guard !query.isEmpty else { return true }
      if rule.triggerOutput.localizedCaseInsensitiveContains(query) { return true }
      if rule.replacement.localizedCaseInsensitiveContains(query) { return true }
      if let raw = rule.triggerRaw, raw.localizedCaseInsensitiveContains(query) { return true }
      if rule.requiredPreviousWords.contains(where: { $0.localizedCaseInsensitiveContains(query) })
      {
        return true
      }
      return false
    }
  }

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

  private var enabledRulesCount: Int {
    smart.rules.filter(\.isEnabled).count
  }

  var body: some View {
    @Bindable var smart = appState.smart
    VStack(spacing: 0) {
      modeSelectorHeader(smart: $smart)

      Divider()

      subTabBar
        .padding(.horizontal, 16)
        .padding(.vertical, 10)

      Divider()

      Group {
        switch selectedTab {
        case .rules:
          rulesTab
        case .suggestions:
          suggestionsTab(smart: $smart)
        case .privacy:
          privacyTab(smart: $smart)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .frame(minHeight: 500, idealHeight: 540)
    .task {
      await smart.refresh()
      if !hasSelectedInitialTab {
        hasSelectedInitialTab = true
        if smart.rules.isEmpty && !smart.suggestions.isEmpty {
          selectedTab = .suggestions
        }
      }
    }
    .sheet(item: $editorTarget) { target in
      RuleEditorSheet(existingRule: target.existingRule) {
        triggerOut, triggerRaw, replacement, scope, prevWords in
        Task {
          if let existing = target.existingRule {
            let updated = SmartRule(
              id: existing.id,
              triggerOutput: triggerOut,
              triggerRaw: triggerRaw,
              replacement: replacement,
              category: existing.category,
              scope: scope,
              requiredPreviousWords: prevWords,
              isEnabled: existing.isEnabled,
              createdAt: existing.createdAt,
              appliedCount: existing.appliedCount,
              undoCount: existing.undoCount
            )
            await smart.updateRule(updated)
          } else {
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
    }
    .sheet(item: $importPayload) { payload in
      ImportRulesSheet(
        fileName: payload.fileName,
        parseResult: payload.parseResult,
        existingRules: smart.rules
      ) { items, strategy in
        Task {
          let result = await smart.importRules(items, strategy: strategy)
          showImportSuccessBanner(result: result)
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

  // MARK: - Top Mode Header

  @ViewBuilder
  private func modeSelectorHeader(smart: Bindable<SmartTypingService>) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 10) {
        SmartModeCard(
          mode: .off,
          icon: "power",
          title: "Tắt",
          subtitle: "Không học hay tự sửa",
          isSelected: smart.wrappedValue.mode == .off
        ) {
          smart.wrappedValue.mode = .off
        }

        SmartModeCard(
          mode: .learnOnly,
          icon: "sparkles",
          title: "Chỉ học",
          subtitle: "Ghi nhận lỗi để gợi ý",
          isSelected: smart.wrappedValue.mode == .learnOnly
        ) {
          smart.wrappedValue.mode = .learnOnly
        }

        SmartModeCard(
          mode: .smartGlide,
          icon: "wand.and.stars",
          title: "Tự sửa",
          subtitle: "Học + sửa sau Space",
          isSelected: smart.wrappedValue.mode == .smartGlide
        ) {
          smart.wrappedValue.mode = .smartGlide
        }
      }

      Group {
        if smart.wrappedValue.mode == .smartGlide {
          VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
              Label("Đồ thị ngữ cảnh 2 từ", systemImage: "point.3.connected.trianglepath.dotted")
                .font(.caption.weight(.medium))

              Picker("Đồ thị ngữ cảnh 2 từ", selection: smart.contextGraphMode) {
                ForEach(ContextGraphMode.allCases, id: \.self) { option in
                  Text(option.title).tag(option)
                }
              }
              .labelsHidden()
              .controlSize(.small)
              .frame(maxWidth: 210)

              Spacer()

              if smart.wrappedValue.contextGraphMode != .off {
                HStack(spacing: 4) {
                  TelexExamplePill(text: "khôgn → không")
                  if smart.wrappedValue.contextGraphMode == .balanced {
                    TelexExamplePill(text: "đi hộc → học")
                  } else {
                    TelexExamplePill(text: "lfa → là")
                  }
                }
              }
            }

            if smart.wrappedValue.contextGraphMode == .off {
              HStack(spacing: 8) {
                Toggle(
                  "Tự sửa trượt nhịp dấu Telex sau Space",
                  isOn: smart.autoFixTelexToneOrder
                )
                .toggleStyle(.switch)
                .controlSize(.small)

                Spacer()

                HStack(spacing: 4) {
                  TelexExamplePill(text: "lfa → là")
                  TelexExamplePill(text: "thfi → thì")
                }
              }
            } else {
              HStack(spacing: 6) {
                Image(
                  systemName: smart.wrappedValue.isContextGraphLoaded
                    ? "checkmark.seal.fill" : "exclamationmark.triangle.fill"
                )
                .font(.caption2)
                .foregroundStyle(smart.wrappedValue.isContextGraphLoaded ? .green : .orange)
                Text(
                  smart.wrappedValue.isContextGraphLoaded
                    ? "Tự sửa không cần luật ở ngưỡng ≥ 95% · Ưu tiên luật cá nhân · ⌫ trong 3s để hoàn tác & chặn lặp"
                    : "Không tìm thấy mô hình ngôn ngữ .cflm đi kèm"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
              }
            }
          }
        } else {
          Label(
            "Lưu cục bộ trên máy · Không nhật ký gõ · Tắt ở ô mật khẩu · ⌫ hoàn tác trong 3s",
            systemImage: "lock.shield"
          )
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
        }
      }
      .animation(.snappy(duration: 0.2), value: smart.wrappedValue.mode)
      .animation(.snappy(duration: 0.2), value: smart.wrappedValue.contextGraphMode)

      Divider()

      VStack(alignment: .leading, spacing: 5) {
        HStack(spacing: 8) {
          Toggle(
            "Tự sửa 3.000 từ tiếng Anh thông dụng khi gõ Telex",
            isOn: smart.autoFixEnglishTelex
          )
          .toggleStyle(.switch)
          .controlSize(.small)

          Spacer()

          HStack(spacing: 4) {
            TelexExamplePill(text: "ofice → office")
            TelexExamplePill(text: "fỏ → for")
          }
        }

        if appState.typingMethod != .telex {
          Label(
            "Chỉ áp dụng khi đang dùng kiểu gõ Telex (hiện tại: \(appState.typingMethod.rawValue)).",
            systemImage: "info.circle"
          )
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
        } else if !smart.wrappedValue.isEnglishTelexLoaded {
          Label(
            "Không tìm thấy từ điển english-top-3000.txt đi kèm.",
            systemImage: "exclamationmark.triangle.fill"
          )
          .font(.caption)
          .foregroundStyle(.orange)
          .lineLimit(1)
        } else {
          Text(
            "Chỉ sửa từ biến dấu không có nghĩa tiếng Việt · Giữ nguyên từ tiếng Việt (cả, sẽ, bên, tên…) · ⌫ trong 3s để hoàn tác"
          )
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
        }
      }
    }
    .padding(16)
    .background(.quaternary.opacity(0.28))
  }

  private var subTabBar: some View {
    Picker("Mục cài đặt thông minh", selection: $selectedTab) {
      Text(smart.rules.isEmpty ? "Từ thay thế" : "Từ thay thế (\(smart.rules.count))")
        .tag(SmartSubTab.rules)
      Text(smart.suggestions.isEmpty ? "Gợi ý" : "Gợi ý (\(smart.suggestions.count))")
        .tag(SmartSubTab.suggestions)
      Text("Riêng tư")
        .tag(SmartSubTab.privacy)
    }
    .pickerStyle(.segmented)
    .labelsHidden()
  }

  // MARK: - Sub-tab 1: Replacement Rules

  private var rulesTab: some View {
    VStack(spacing: 0) {
      VStack(spacing: 8) {
        if smart.mode != .smartGlide && !smart.rules.isEmpty {
          HStack(spacing: 8) {
            Image(systemName: "info.circle.fill")
              .foregroundStyle(.orange)
            Text("Chế độ «Tự sửa» đang tắt nên các từ thay thế chưa tự chạy.")
              .font(.caption)
            Spacer()
            Button("Bật Tự sửa") {
              smart.mode = .smartGlide
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
          }
          .padding(.horizontal, 10)
          .padding(.vertical, 7)
          .background(.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
        }

        if let banner = feedbackBanner {
          HStack(spacing: 8) {
            Image(
              systemName: banner.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
            )
            .foregroundStyle(banner.isError ? .red : .green)

            Text(banner.message)
              .font(.caption)
              .lineLimit(2)

            Spacer()

            if let revealURL = banner.revealURL {
              Button("Hiện trong Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([revealURL])
              }
              .buttonStyle(.bordered)
              .controlSize(.small)
            }

            Button("Đóng thông báo", systemImage: "xmark") {
              feedbackBanner = nil
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
          }
          .padding(.horizontal, 10)
          .padding(.vertical, 7)
          .background(
            (banner.isError ? Color.red : Color.green).opacity(0.10),
            in: RoundedRectangle(cornerRadius: 8)
          )
        }

        // Toolbar
        HStack(spacing: 8) {
          HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
              .foregroundStyle(.secondary)
              .font(.caption)
            TextField("Tìm từ gõ hoặc thay thế…", text: $ruleSearchText)
              .textFieldStyle(.plain)
            if !ruleSearchText.isEmpty {
              Button("Xóa tìm kiếm", systemImage: "xmark.circle.fill") {
                ruleSearchText = ""
              }
              .labelStyle(.iconOnly)
              .buttonStyle(.borderless)
              .foregroundStyle(.secondary)
            }
          }
          .padding(.horizontal, 8)
          .padding(.vertical, 5)
          .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 7))

          Menu {
            ForEach(SmartRuleFilter.allCases) { option in
              Button {
                ruleFilter = option
              } label: {
                if ruleFilter == option {
                  Label(option.title, systemImage: "checkmark")
                } else {
                  Text(option.title)
                }
              }
            }
          } label: {
            Label(
              ruleFilter == .all ? "Lọc" : ruleFilter.title,
              systemImage: "line.3.horizontal.decrease.circle"
            )
          }
          .controlSize(.regular)

          Button("Nhập…", systemImage: "square.and.arrow.down", action: beginImport)
            .controlSize(.regular)

          Menu {
            Button("File JSON (.json) — đầy đủ cài đặt…") {
              exportRules(format: .json)
            }
            Button("Văn bản (.txt) — chỉ cặp từ…") {
              exportRules(format: .plainText)
            }
          } label: {
            Label("Xuất", systemImage: "square.and.arrow.up")
          }
          .disabled(smart.rules.isEmpty)
          .controlSize(.regular)

          Button("Thêm", systemImage: "plus") {
            editorTarget = .add
          }
          .buttonStyle(.borderedProminent)
          .controlSize(.regular)
        }
      }
      .padding(.horizontal, 16)
      .padding(.top, 12)
      .padding(.bottom, 10)

      Divider()

      if smart.rules.isEmpty {
        ContentUnavailableView {
          Label("Chưa có từ thay thế nào", systemImage: "text.badge.plus")
        } description: {
          Text("Thêm cặp viết tắt, sửa lỗi gõ quen tay, hoặc nhập từ file JSON / văn bản.")
        } actions: {
          Button("Thêm từ thay thế") {
            editorTarget = .add
          }
          .buttonStyle(.borderedProminent)

          Button("Nhập từ file…", action: beginImport)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if filteredRules.isEmpty {
        ContentUnavailableView {
          Label("Không tìm thấy kết quả", systemImage: "magnifyingglass")
        } description: {
          Text("Không có từ thay thế nào khớp với bộ lọc hiện tại.")
        } actions: {
          Button("Xóa bộ lọc") {
            ruleSearchText = ""
            ruleFilter = .all
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        List {
          ForEach(filteredRules) { rule in
            SmartRuleCardRow(
              rule: rule,
              onToggle: { Task { await smart.toggleRule(id: rule.id) } },
              onEdit: { editorTarget = .edit(rule) },
              onDelete: { Task { await smart.deleteRule(id: rule.id) } }
            )
          }
        }
        .listStyle(.inset(alternatesRowBackgrounds: true))

        Divider()

        HStack {
          Text("Đang bật \(enabledRulesCount) / \(smart.rules.count) từ thay thế")
          Spacer()
          Text("Gõ xong bấm Space · ⌫ trong 3s để hoàn tác")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
      }
    }
  }

  // MARK: - Sub-tab 2: Suggestions

  @ViewBuilder
  private func suggestionsTab(smart: Bindable<SmartTypingService>) -> some View {
    if smart.wrappedValue.mode == .off
      && smart.wrappedValue.suggestions.isEmpty
      && smart.wrappedValue.stats.totalObserved == 0
    {
      ContentUnavailableView {
        Label("Chế độ học đang tắt", systemImage: "sparkles")
      } description: {
        Text(
          "Bật «Chỉ học» hoặc «Tự sửa» để Caffee nhận diện lỗi gõ lặp lại hoặc từ tiếng Anh bị gõ nhầm dấu."
        )
      } actions: {
        Button("Bật Chỉ học") {
          smart.wrappedValue.mode = .learnOnly
        }
        Button("Bật Tự sửa") {
          smart.wrappedValue.mode = .smartGlide
        }
        .buttonStyle(.borderedProminent)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      VStack(spacing: 0) {
        VStack(spacing: 10) {
          HStack(spacing: 10) {
            SmartStatTile(
              title: "Phát hiện",
              value: "\(smart.wrappedValue.stats.totalObserved)",
              icon: "eye"
            )
            SmartStatTile(
              title: "Chờ duyệt",
              value: "\(smart.wrappedValue.stats.pendingSuggestions)",
              icon: "tray.full"
            )
            SmartStatTile(
              title: "Đang bật",
              value: "\(smart.wrappedValue.stats.activeRulesCount)",
              icon: "checkmark.circle"
            )
            SmartStatTile(
              title: "Đã tự cứu",
              value:
                "\(smart.wrappedValue.stats.totalAutoApplied + smart.wrappedValue.stats.graphAutoAppliedCount)",
              icon: "wand.and.stars"
            )
          }

          HStack(spacing: 10) {
            Picker("Nhóm gợi ý", selection: $categoryFilter) {
              ForEach(SmartCategoryFilter.allCases) { filter in
                Text(filter.title).tag(filter)
              }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Picker("Khoảng thời gian", selection: smart.selectedWindow) {
              ForEach(SmartTimeWindow.allCases) { window in
                Text(window.title).tag(window)
              }
            }
            .labelsHidden()
            .frame(width: 110)
          }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)

        Divider()

        if filteredSuggestions.isEmpty {
          ContentUnavailableView {
            Label("Chưa có gợi ý mới", systemImage: "sparkles")
          } description: {
            Text(
              "Gợi ý xuất hiện trong \(smart.wrappedValue.selectedWindow.title.lowercased()) khi một lỗi gõ hoặc hủy dấu Anh–Việt lặp lại ít nhất 2 lần."
            )
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
          List {
            ForEach(filteredSuggestions) { suggestion in
              SuggestionCardRow(
                suggestion: suggestion,
                onApprove: { scope, prevWords in
                  Task {
                    await smart.wrappedValue.approveSuggestion(
                      suggestion,
                      scope: scope,
                      requiredPreviousWords: prevWords
                    )
                  }
                },
                onDismiss: {
                  Task { await smart.wrappedValue.dismissSuggestion(suggestion) }
                }
              )
            }
          }
          .listStyle(.inset(alternatesRowBackgrounds: true))
        }
      }
    }
  }

  // MARK: - Sub-tab 3: Privacy & Local Storage

  @ViewBuilder
  private func privacyTab(smart: Bindable<SmartTypingService>) -> some View {
    Form {
      Section {
        Picker("Tự xóa dữ liệu học sau", selection: smart.retentionDays) {
          ForEach(SmartTimeWindow.allCases) { window in
            Text(window.title).tag(window.rawValue)
          }
        }

        LabeledContent("Dung lượng dữ liệu cục bộ") {
          HStack(spacing: 10) {
            Text(
              ByteCountFormatter.string(
                fromByteCount: smart.wrappedValue.stats.databaseSizeBytes,
                countStyle: .file
              )
            )
            .foregroundStyle(.secondary)
            .monospacedDigit()

            Button("Xem dữ liệu…") {
              Task {
                await smart.wrappedValue.loadRawBuckets()
                showingVaultSheet = true
              }
            }
            .controlSize(.small)
          }
        }

        LabeledContent("Mô hình ngữ cảnh 2 từ (offline)") {
          Text(smart.wrappedValue.graphModelSummary)
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }

        LabeledContent("Từ điển tiếng Anh Telex (offline)") {
          Text(
            smart.wrappedValue.isEnglishTelexLoaded
              ? "\(smart.wrappedValue.englishTelexWordCount.formatted()) từ"
              : "chưa nạp"
          )
          .font(.caption)
          .foregroundStyle(.secondary)
          .monospacedDigit()
        }

        LabeledContent("Cặp từ đã chặn sau khi hoàn tác (⌫)") {
          HStack(spacing: 10) {
            Text("\(smart.wrappedValue.stats.graphSuppressedCount)")
              .foregroundStyle(.secondary)
              .monospacedDigit()
            if smart.wrappedValue.stats.graphSuppressedCount > 0 {
              Button("Đặt lại") {
                Task { await smart.wrappedValue.clearGraphSuppressions() }
              }
              .controlSize(.small)
            }
          }
        }
      } header: {
        Text("Lưu trữ & tự dọn dẹp")
      }

      Section {
        if smart.wrappedValue.excludedApps.isEmpty {
          Text("Chưa loại trừ ứng dụng nào thêm.")
            .font(.caption)
            .foregroundStyle(.secondary)
        } else {
          ForEach(Array(smart.wrappedValue.excludedApps).sorted(), id: \.self) { bundleId in
            HStack {
              Image(nsImage: AppInfo.icon(for: bundleId))
                .resizable()
                .frame(width: 18, height: 18)
              Text(AppInfo.name(for: bundleId))
              Spacer()
              Button("Bỏ loại trừ", systemImage: "minus.circle") {
                smart.wrappedValue.removeExcludedApp(bundleId)
              }
              .labelStyle(.iconOnly)
              .buttonStyle(.borderless)
              .help("Cho phép học lại trong ứng dụng này")
            }
          }
        }

        Menu("Thêm ứng dụng loại trừ…") {
          if runningAppsNotExcluded.isEmpty {
            Text("Không còn ứng dụng đang chạy nào")
          } else {
            ForEach(runningAppsNotExcluded, id: \.self) { bundleId in
              Button(AppInfo.name(for: bundleId)) {
                smart.wrappedValue.addExcludedApp(bundleId)
              }
            }
          }
        }
      } header: {
        Text("Ứng dụng loại trừ")
      } footer: {
        Text(
          "Các trình quản lý mật khẩu (1Password, Bitwarden, Passwords, Keychain…) và ô Secure Input luôn bị loại trừ tự động."
        )
      }

      Section {
        HStack {
          Button("Xóa lịch sử học", role: .destructive) {
            showingWipeObservationsConfirm = true
          }
          Spacer()
          Button("Xóa toàn bộ", role: .destructive) {
            showingWipeAllConfirm = true
          }
        }
      } header: {
        Text("Xóa dữ liệu")
      } footer: {
        Text("«Xóa lịch sử học» giữ lại danh sách từ thay thế của bạn.")
      }
    }
    .formStyle(.grouped)
  }

  // MARK: - Import & Export Actions

  private func beginImport() {
    let panel = NSOpenPanel()
    panel.title = "Nhập từ thay thế"
    panel.prompt = "Chọn file"
    panel.allowsMultipleSelection = false
    panel.canChooseDirectories = false
    panel.allowedContentTypes = [.json, .plainText, .commaSeparatedText, .tabSeparatedText]

    guard panel.runModal() == .OK, let url = panel.url else { return }

    do {
      let data = try Data(contentsOf: url)
      let parsed = try SmartRulesCodec.decode(data, fileExtension: url.pathExtension)
      feedbackBanner = nil
      importPayload = ImportRulesPayload(fileName: url.lastPathComponent, parseResult: parsed)
    } catch {
      feedbackBanner = FeedbackBannerState(
        message: "Không nhập được «\(url.lastPathComponent)»: \(error.localizedDescription)",
        isError: true,
        revealURL: nil
      )
    }
  }

  private func exportRules(format: SmartRulesExportFormat) {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd"
    let dateStamp = formatter.string(from: Date())

    let panel = NSSavePanel()
    panel.title = "Xuất danh sách từ thay thế"
    panel.nameFieldStringValue = "caffee-rules-\(dateStamp).\(format.fileExtension)"
    panel.allowedContentTypes = [format.contentType]

    guard panel.runModal() == .OK, let url = panel.url else { return }

    do {
      let data = try smart.exportRulesData(format: format)
      try data.write(to: url, options: .atomic)
      feedbackBanner = FeedbackBannerState(
        message: "Đã xuất \(smart.rules.count) từ thay thế ra «\(url.lastPathComponent)».",
        isError: false,
        revealURL: url
      )
    } catch {
      feedbackBanner = FeedbackBannerState(
        message: "Không xuất được file: \(error.localizedDescription)",
        isError: true,
        revealURL: nil
      )
    }
  }

  private func showImportSuccessBanner(result: SmartRulesImportResult) {
    var parts: [String] = []
    if result.replacedPreviousCount > 0 {
      parts.append("đã thay thế danh sách cũ bằng \(result.added) từ")
    } else {
      if result.added > 0 { parts.append("thêm \(result.added)") }
      if result.updated > 0 { parts.append("cập nhật \(result.updated)") }
      if result.skipped > 0 { parts.append("bỏ qua \(result.skipped) trùng") }
    }
    let summary = parts.isEmpty ? "không có thay đổi" : parts.joined(separator: ", ")
    feedbackBanner = FeedbackBannerState(
      message: "Nhập hoàn tất: \(summary).",
      isError: false,
      revealURL: nil
    )
  }
}

// MARK: - Subviews

private struct SmartModeCard: View {
  let mode: SmartLearningMode
  let icon: String
  let title: String
  let subtitle: String
  let isSelected: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      VStack(alignment: .leading, spacing: 6) {
        HStack {
          Image(systemName: icon)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
          Spacer()
          if isSelected {
            Image(systemName: "checkmark.circle.fill")
              .font(.subheadline)
              .foregroundStyle(.tint)
          }
        }

        Text(title)
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(.primary)

        Text(subtitle)
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      .padding(10)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        isSelected ? AnyShapeStyle(.tint.opacity(0.10)) : AnyShapeStyle(.background),
        in: RoundedRectangle(cornerRadius: 10)
      )
      .overlay {
        RoundedRectangle(cornerRadius: 10)
          .strokeBorder(
            isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator.opacity(0.7)),
            lineWidth: isSelected ? 1.5 : 1
          )
      }
      .contentShape(RoundedRectangle(cornerRadius: 10))
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }
}

private struct TelexExamplePill: View {
  let text: String

  var body: some View {
    Text(text)
      .font(.system(.caption2, design: .monospaced))
      .foregroundStyle(.secondary)
      .padding(.horizontal, 6)
      .padding(.vertical, 2)
      .background(.quaternary, in: Capsule())
  }
}

private struct SmartStatTile: View {
  let title: String
  let value: String
  let icon: String

  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      HStack(spacing: 4) {
        Image(systemName: icon)
          .font(.caption2)
          .foregroundStyle(.secondary)
        Text(title)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      Text(value)
        .font(.title3.weight(.semibold))
        .monospacedDigit()
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 10)
    .padding(.vertical, 8)
    .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
  }
}

private struct RuleEnableToggle: View {
  let isEnabled: Bool
  let onToggle: () -> Void

  @State private var checked: Bool

  init(isEnabled: Bool, onToggle: @escaping () -> Void) {
    self.isEnabled = isEnabled
    self.onToggle = onToggle
    _checked = State(initialValue: isEnabled)
  }

  var body: some View {
    Toggle("Bật từ thay thế", isOn: $checked)
      .toggleStyle(.switch)
      .labelsHidden()
      .controlSize(.mini)
      .onChange(of: isEnabled) { _, newValue in
        if checked != newValue { checked = newValue }
      }
      .onChange(of: checked) { _, newValue in
        if newValue != isEnabled { onToggle() }
      }
  }
}

private struct SmartRuleCardRow: View {
  let rule: SmartRule
  let onToggle: () -> Void
  let onEdit: () -> Void
  let onDelete: () -> Void

  private var scopeText: String {
    switch rule.scope {
    case .allApps:
      return "Mọi app"
    case .apps(let ids):
      return ids.map { AppInfo.name(for: $0) }.sorted().joined(separator: ", ")
    }
  }

  var body: some View {
    HStack(spacing: 10) {
      RuleEnableToggle(isEnabled: rule.isEnabled, onToggle: onToggle)

      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 6) {
          Text(rule.triggerOutput)
            .font(.system(.body, design: .monospaced).weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))

          if let raw = rule.triggerRaw, raw != rule.triggerOutput {
            Text("phím: \(raw)")
              .font(.system(.caption2, design: .monospaced))
              .foregroundStyle(.secondary)
              .padding(.horizontal, 5)
              .padding(.vertical, 2)
              .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
          }

          Image(systemName: "arrow.right")
            .font(.caption)
            .foregroundStyle(.secondary)

          Text(rule.replacement)
            .font(.body.weight(.semibold))
        }
        .opacity(rule.isEnabled ? 1.0 : 0.55)

        HStack(spacing: 6) {
          Text(rule.category.title)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(.tint.opacity(0.12), in: Capsule())

          Text("· \(scopeText)")
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)

          if !rule.requiredPreviousWords.isEmpty {
            Text("· Sau: \(rule.requiredPreviousWords.sorted().joined(separator: ", "))")
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }

          if rule.appliedCount > 0 {
            Text("· Dùng \(rule.appliedCount)")
              .font(.caption)
              .foregroundStyle(.secondary)
              .monospacedDigit()
          }

          if rule.undoCount > 0 {
            Text("· Hoàn tác \(rule.undoCount)")
              .font(.caption)
              .foregroundStyle(.secondary)
              .monospacedDigit()
          }
        }
      }

      Spacer()

      Button("Sửa luật", systemImage: "pencil", action: onEdit)
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .help("Chỉnh sửa từ thay thế này")

      Button("Xóa luật", systemImage: "trash", role: .destructive, action: onDelete)
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .help("Xóa từ thay thế này")
    }
    .padding(.vertical, 4)
  }
}

private struct SuggestionCardRow: View {
  let suggestion: CorrectionSuggestion
  let onApprove: (RuleScope, Set<String>) -> Void
  let onDismiss: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .center, spacing: 8) {
        Text(suggestion.triggerOutput)
          .font(.system(.body, design: .monospaced).weight(.medium))
          .padding(.horizontal, 6)
          .padding(.vertical, 2)
          .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))

        if let raw = suggestion.triggerRaw, raw != suggestion.triggerOutput {
          Text("phím: \(raw)")
            .font(.system(.caption2, design: .monospaced))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
        }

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
          Text("Duyệt")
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
          .foregroundStyle(.secondary)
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
    .padding(.vertical, 4)
  }
}
