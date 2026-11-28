//
//  SmartRuleEngine.swift
//  Caffee
//

import Foundation

/// O(1) in-memory rule matcher evaluated when the user presses Space or punctuation.
final class SmartRuleEngine {
  private var byTrigger: [String: [SmartRule]] = [:]

  func replaceRules(_ rules: [SmartRule]) {
    var grouped: [String: [SmartRule]] = [:]
    for rule in rules {
      let key = rule.triggerOutput.lowercased()
      grouped[key, default: []].append(rule)
    }

    for (key, bucket) in grouped {
      grouped[key] = bucket.sorted { lhs, rhs in
        let lhsScore = specificityScore(lhs)
        let rhsScore = specificityScore(rhs)
        if lhsScore != rhsScore { return lhsScore > rhsScore }
        return lhs.createdAt > rhs.createdAt
      }
    }
    byTrigger = grouped
  }

  func match(
    wordOutput: String,
    rawKeys: String,
    appBundleId: String,
    previousWord: String?
  ) -> SmartRuleMatch? {
    let lowerOutput = wordOutput.lowercased()
    guard let candidates = byTrigger[lowerOutput], !candidates.isEmpty else {
      return nil
    }

    let lowerRaw = rawKeys.lowercased()
    let lowerPrev = previousWord?.lowercased()

    for rule in candidates {
      guard rule.isEnabled else { continue }
      if let requiredRaw = rule.triggerRaw, requiredRaw.lowercased() != lowerRaw {
        continue
      }

      switch rule.scope {
      case .allApps:
        break
      case .apps(let allowedApps):
        guard allowedApps.contains(appBundleId) else { continue }
      }

      if !rule.requiredPreviousWords.isEmpty {
        guard let lowerPrev, rule.requiredPreviousWords.contains(lowerPrev) else {
          continue
        }
      }

      let replacement = Self.preserveCase(of: wordOutput, onto: rule.replacement)
      return SmartRuleMatch(ruleId: rule.id, replacementText: replacement)
    }

    return nil
  }

  static func preserveCase(of source: String, onto target: String) -> String {
    guard !source.isEmpty, !target.isEmpty else { return target }
    if source.count > 1 && source == source.uppercased() && source != source.lowercased() {
      return target.uppercased()
    }
    if let first = source.first, first.isUppercase {
      let rest = target.dropFirst()
      return String(target.prefix(1)).uppercased() + rest
    }
    return target
  }

  private func specificityScore(_ rule: SmartRule) -> Int {
    var score = 0
    if !rule.requiredPreviousWords.isEmpty { score += 4 }
    if !rule.scope.isAllApps { score += 2 }
    if rule.triggerRaw != nil { score += 1 }
    return score
  }
}
