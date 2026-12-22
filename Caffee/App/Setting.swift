//
//  Setting.swift
//  Caffee
//
//  Created by KhanhIceTea on 11/3/24.
//

import Defaults
import Foundation
import KeyboardShortcuts

extension Bundle {
  public var appName: String { getInfo("CFBundleName") }
  public var displayName: String { getInfo("CFBundleDisplayName") }
  public var language: String { getInfo("CFBundleDevelopmentRegion") }
  public var identifier: String { getInfo("CFBundleIdentifier") }

  public var appBuild: String { getInfo("CFBundleVersion") }
  public var appVersionLong: String { getInfo("CFBundleShortVersionString") }

  fileprivate func getInfo(_ str: String) -> String { infoDictionary?[str] as? String ?? "⚠️" }
}

extension KeyboardShortcuts.Name {
  static let toggleInputMode = Self("toggleInputMode", default: .init(.z, modifiers: [.option]))
}

extension TonePlacement: Defaults.Serializable {}
extension TypingMethods: Defaults.Serializable {}

extension Defaults.Keys {
  static let currentVersion = Key<String>("current-version", default: "0.1")
  static let typingMethod = Key<TypingMethods>("typing-method", default: .telex)
  static let allowedZWJF = Key<Bool>("allowed-zwjf", default: true)
  static let checkForUpdatesAutomatically = Key<Bool>("check-updates-automatically", default: true)
  static let tonePlacement = Key<TonePlacement>("tone-placement", default: .firstVowel)
  static let spellingCheck = Key<Bool>("spelling-check", default: true)
  static let showModeHUD = Key<Bool>("show-mode-hud", default: false)
  static let smartLearningMode = Key<SmartLearningMode>("smart-learning-mode", default: .off)
  static let smartRetentionDays = Key<Int>("smart-retention-days", default: 365)
  static let smartExcludedApps = Key<[String]>("smart-excluded-apps", default: [])
  static let smartFixTelexToneOrder = Key<Bool>("smart-fix-telex-tone-order", default: true)
  static let smartAutoFixEnglishTelex = Key<Bool>("smart-auto-fix-english-telex", default: false)
  static let smartContextGraphMode = Key<ContextGraphMode>(
    "smart-context-graph-mode", default: .balanced)
  /// Remembered Vietnamese on/off state per app (bundle identifier).
  static let appModes = Key<[String: Bool]>("app-modes", default: [:])
  /// Apps pinned to Vietnamese or English instead of remembering the last choice.
  static let appModePreferences = Key<[String: AppModePreference]>(
    "app-mode-preferences", default: [:])
  /// User-chosen way of sending replacements per app (bundle identifier).
  static let appStrategyOverrides = Key<[String: SendingStrategyOverride]>(
    "app-strategy-overrides", default: [:])

  //            ^            ^         ^                ^
  //           Key          Type   UserDefaults name   Default value
}
