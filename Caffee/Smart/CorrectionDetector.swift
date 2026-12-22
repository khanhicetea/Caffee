//
//  CorrectionDetector.swift
//  Caffee
//

import Foundation

/// Pure RAM-only state machine capturing the 3 pure-keystroke correction gestures
/// and a 3-second previous-word context window. Nothing here ever touches disk.
final class CorrectionDetector {
  static let contextWindowSeconds: TimeInterval = 3.0
  static let graphContextWindowSeconds: TimeInterval = 8.0
  static let postSpaceEditWindowSeconds: TimeInterval = 5.0
  static let abandonedRewriteWindowSeconds: TimeInterval = 3.0

  private struct CommittedWord {
    let raw: String
    let output: String
    let timestamp: Date
    let appBundleId: String
    let endedSentence: Bool
  }

  private struct AbandonedWord {
    let raw: String
    let output: String
    let timestamp: Date
    let appBundleId: String
    let previousWord: String?
    let atSentenceStart: Bool
    let gesture: CorrectionGesture
  }

  private struct PostSpaceTarget {
    let raw: String
    let output: String
    let previousWord: String?
    let appBundleId: String
    let atSentenceStart: Bool
  }

  private struct ToggleToRawRecord {
    let beforeRaw: String
    let beforeOutput: String
    let afterOutput: String
  }

  private let clock: () -> Date

  private var lastCommitted: CommittedWord?
  private var previousBeforeCurrent: CommittedWord?
  private var nextWordIsSentenceStart = false
  private var peakBeforeBackspace: (raw: String, output: String)?
  private var abandonedWord: AbandonedWord?
  private var postSpaceTarget: PostSpaceTarget?
  private var pendingToggleToRaw: ToggleToRawRecord?

  init(clock: @escaping () -> Date = Date.init) {
    self.clock = clock
  }

  /// Previous word in the same app within 3 seconds of the current word.
  func currentContextPreviousWord(for appBundleId: String) -> String? {
    guard let prev = previousBeforeCurrent,
      prev.appBundleId == appBundleId,
      clock().timeIntervalSince(prev.timestamp) <= Self.contextWindowSeconds
    else { return nil }
    return prev.output
  }

  /// 2-word RAM-only left context `(w_{t-2}, w_{t-1})` for `ContextGraphDecoder`.
  func currentGraphContext(for appBundleId: String) -> GraphContext {
    let now = clock()
    if nextWordIsSentenceStart {
      return GraphContext(prev2: nil, prev1: nil, atSentenceStart: true, appBundleId: appBundleId)
    }
    guard let prev1 = previousBeforeCurrent,
      prev1.appBundleId == appBundleId,
      !prev1.endedSentence,
      now.timeIntervalSince(prev1.timestamp) <= Self.graphContextWindowSeconds
    else {
      return GraphContext(prev2: nil, prev1: nil, atSentenceStart: false, appBundleId: appBundleId)
    }

    var prev2Output: String?
    if let prev2 = wordBeforeLastCommitted,
      prev2.appBundleId == appBundleId,
      !prev2.endedSentence,
      prev1.timestamp.timeIntervalSince(prev2.timestamp) <= Self.graphContextWindowSeconds
    {
      prev2Output = prev2.output
    }
    return GraphContext(
      prev2: prev2Output,
      prev1: prev1.output,
      atSentenceStart: false,
      appBundleId: appBundleId
    )
  }

  /// Reverts the most recently committed word in RAM context when the user triggers 1-Tap Undo
  /// so subsequent words see the restored original word and no phantom typo event is emitted.
  func noteAutoFixUndone(restoredOriginalWord: String, appBundleId: String) {
    if let prev = previousBeforeCurrent, prev.appBundleId == appBundleId {
      let reverted = CommittedWord(
        raw: prev.raw,
        output: restoredOriginalWord,
        timestamp: prev.timestamp,
        appBundleId: prev.appBundleId,
        endedSentence: prev.endedSentence
      )
      previousBeforeCurrent = reverted
      lastCommitted = reverted
    }
    peakBeforeBackspace = nil
    abandonedWord = nil
    postSpaceTarget = nil
    pendingToggleToRaw = nil
  }

  func noteToggleToRaw(beforeRaw: String, beforeOutput: String, afterOutput: String) {
    pendingToggleToRaw = ToggleToRawRecord(
      beforeRaw: beforeRaw,
      beforeOutput: beforeOutput,
      afterOutput: afterOutput
    )
  }

  func noteBackspace(
    currentRaw: String,
    currentOutput: String,
    isRestoringPreviousWord: Bool,
    appBundleId: String
  ) {
    if isRestoringPreviousWord {
      if let last = lastCommitted,
        last.appBundleId == appBundleId,
        clock().timeIntervalSince(last.timestamp) <= Self.postSpaceEditWindowSeconds
      {
        // Restore the word right before `last` (stored in `previousBeforeCurrent` only if `last`
        // wasn't already copied there; wait — when `last` was committed, `previousBeforeCurrent`
        // became `last`! Keep track via `wordBeforeLastCommitted`).
        postSpaceTarget = PostSpaceTarget(
          raw: last.raw,
          output: last.output,
          previousWord: wordBeforeLastContext(for: appBundleId, relativeTo: last),
          appBundleId: appBundleId,
          atSentenceStart: wordBeforeLastWasSentenceEnd
        )
        previousBeforeCurrent = wordBeforeLastCommitted
        nextWordIsSentenceStart = wordBeforeLastWasSentenceEnd
      }
      peakBeforeBackspace = nil
      pendingToggleToRaw = nil
      return
    }

    if peakBeforeBackspace == nil && currentOutput.count >= 2 {
      peakBeforeBackspace = (raw: currentRaw, output: currentOutput)
    }
  }

  func noteWordDeletedToEmpty(appBundleId: String) {
    if postSpaceTarget == nil, let peak = peakBeforeBackspace {
      abandonedWord = AbandonedWord(
        raw: peak.raw,
        output: peak.output,
        timestamp: clock(),
        appBundleId: appBundleId,
        previousWord: currentContextPreviousWord(for: appBundleId),
        atSentenceStart: nextWordIsSentenceStart,
        gesture: .midWordBackspace
      )
      peakBeforeBackspace = nil
    }
  }

  func noteOptionBackspace(raw: String, output: String, appBundleId: String) {
    if output.count >= 2 {
      abandonedWord = AbandonedWord(
        raw: raw,
        output: output,
        timestamp: clock(),
        appBundleId: appBundleId,
        previousWord: currentContextPreviousWord(for: appBundleId),
        atSentenceStart: nextWordIsSentenceStart,
        gesture: .optionBackspaceRewrite
      )
    }
    peakBeforeBackspace = nil
    pendingToggleToRaw = nil
    postSpaceTarget = nil
  }

  func noteWordCommitted(
    raw: String,
    output: String,
    boundary: Character,
    appBundleId: String
  ) -> CorrectionEvent? {
    let now = clock()
    var emitted: CorrectionEvent?

    if !output.isEmpty {
      if let toggle = pendingToggleToRaw,
        output.lowercased() == toggle.beforeRaw.lowercased(),
        toggle.beforeOutput.lowercased() != output.lowercased()
      {
        emitted = CorrectionEvent(
          wrongRaw: toggle.beforeRaw,
          wrongOutput: toggle.beforeOutput,
          rightRaw: raw,
          rightOutput: output,
          gesture: .doubleKeyCancel,
          appBundleId: appBundleId,
          previousWord: currentContextPreviousWord(for: appBundleId),
          isWordStartOfSentence: nextWordIsSentenceStart,
          timestamp: now
        )
      } else if let ps = postSpaceTarget, ps.appBundleId == appBundleId {
        emitted = CorrectionEvent(
          wrongRaw: ps.raw,
          wrongOutput: ps.output,
          rightRaw: raw,
          rightOutput: output,
          gesture: .postSpaceBackspace,
          appBundleId: appBundleId,
          previousWord: ps.previousWord,
          isWordStartOfSentence: ps.atSentenceStart,
          timestamp: now
        )
      } else if let ab = abandonedWord,
        ab.appBundleId == appBundleId,
        now.timeIntervalSince(ab.timestamp) <= Self.abandonedRewriteWindowSeconds
      {
        emitted = CorrectionEvent(
          wrongRaw: ab.raw,
          wrongOutput: ab.output,
          rightRaw: raw,
          rightOutput: output,
          gesture: ab.gesture,
          appBundleId: appBundleId,
          previousWord: ab.previousWord,
          isWordStartOfSentence: ab.atSentenceStart,
          timestamp: now
        )
      } else if let peak = peakBeforeBackspace, peak.output != output {
        emitted = CorrectionEvent(
          wrongRaw: peak.raw,
          wrongOutput: peak.output,
          rightRaw: raw,
          rightOutput: output,
          gesture: .midWordBackspace,
          appBundleId: appBundleId,
          previousWord: currentContextPreviousWord(for: appBundleId),
          isWordStartOfSentence: nextWordIsSentenceStart,
          timestamp: now
        )
      }
    }

    let endedSentence: Bool = [".", "!", "?", "\n"].contains(boundary)
    if !output.isEmpty {
      wordBeforeLastCommitted = previousBeforeCurrent
      wordBeforeLastWasSentenceEnd = nextWordIsSentenceStart
      let committed = CommittedWord(
        raw: raw,
        output: output,
        timestamp: now,
        appBundleId: appBundleId,
        endedSentence: endedSentence
      )
      lastCommitted = committed
      previousBeforeCurrent = committed
      nextWordIsSentenceStart = endedSentence
    } else if endedSentence {
      nextWordIsSentenceStart = true
    }

    peakBeforeBackspace = nil
    abandonedWord = nil
    postSpaceTarget = nil
    pendingToggleToRaw = nil

    return emitted
  }

  func noteHardReset() {
    peakBeforeBackspace = nil
    abandonedWord = nil
    postSpaceTarget = nil
    pendingToggleToRaw = nil
    lastCommitted = nil
    previousBeforeCurrent = nil
    wordBeforeLastCommitted = nil
    wordBeforeLastWasSentenceEnd = false
    nextWordIsSentenceStart = false
  }

  func noteAppChanged() {
    noteHardReset()
  }

  // MARK: - Private helpers for Post-Space restore context

  private var wordBeforeLastCommitted: CommittedWord?
  private var wordBeforeLastWasSentenceEnd = false

  private func wordBeforeLastContext(for appBundleId: String, relativeTo last: CommittedWord)
    -> String?
  {
    guard let prev = wordBeforeLastCommitted,
      prev.appBundleId == appBundleId,
      last.timestamp.timeIntervalSince(prev.timestamp) <= Self.contextWindowSeconds
    else { return nil }
    return prev.output
  }
}
