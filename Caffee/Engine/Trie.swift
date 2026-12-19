//
//  Trie.swift
//  Caffee
//
//  Compact flat-array, case-insensitive ASCII Trie for zero-allocation prefix matching.
//

import Foundation

/// Flat, contiguous-memory ASCII prefix trie (a-z, case-insensitive).
///
/// Each node stores 26 `Int16` child indices inline (no per-node heap allocations or dictionary
/// hashing). Patterns are stored in lowercase ASCII; queries fold `A...Z` to `a...z` on the fly
/// via `byte | 0x20`.
public struct Trie: Sendable {
  /// Result of a zero-allocation longest-prefix match.
  public struct Match: Sendable, Equatable {
    /// Number of matched ASCII characters.
    public let length: Int
    /// Caller-assigned compact identifier for the matched pattern.
    public let id: Int

    public init(length: Int, id: Int) {
      self.length = length
      self.id = id
    }
  }

  private struct Node: Sendable {
    /// 26 child indices (`-1` = absent), stored inline as a fixed-size value tuple.
    var c0: Int16 = -1
    var c1: Int16 = -1
    var c2: Int16 = -1
    var c3: Int16 = -1
    var c4: Int16 = -1
    var c5: Int16 = -1
    var c6: Int16 = -1
    var c7: Int16 = -1
    var c8: Int16 = -1
    var c9: Int16 = -1
    var c10: Int16 = -1
    var c11: Int16 = -1
    var c12: Int16 = -1
    var c13: Int16 = -1
    var c14: Int16 = -1
    var c15: Int16 = -1
    var c16: Int16 = -1
    var c17: Int16 = -1
    var c18: Int16 = -1
    var c19: Int16 = -1
    var c20: Int16 = -1
    var c21: Int16 = -1
    var c22: Int16 = -1
    var c23: Int16 = -1
    var c24: Int16 = -1
    var c25: Int16 = -1

    /// `-1` if not end of word, otherwise the stored pattern ID.
    var matchID: Int16 = -1

    @inline(__always)
    func child(at slot: Int) -> Int16 {
      switch slot {
      case 0: return c0
      case 1: return c1
      case 2: return c2
      case 3: return c3
      case 4: return c4
      case 5: return c5
      case 6: return c6
      case 7: return c7
      case 8: return c8
      case 9: return c9
      case 10: return c10
      case 11: return c11
      case 12: return c12
      case 13: return c13
      case 14: return c14
      case 15: return c15
      case 16: return c16
      case 17: return c17
      case 18: return c18
      case 19: return c19
      case 20: return c20
      case 21: return c21
      case 22: return c22
      case 23: return c23
      case 24: return c24
      case 25: return c25
      default: return -1
      }
    }

    @inline(__always)
    mutating func setChild(_ value: Int16, at slot: Int) {
      switch slot {
      case 0: c0 = value
      case 1: c1 = value
      case 2: c2 = value
      case 3: c3 = value
      case 4: c4 = value
      case 5: c5 = value
      case 6: c6 = value
      case 7: c7 = value
      case 8: c8 = value
      case 9: c9 = value
      case 10: c10 = value
      case 11: c11 = value
      case 12: c12 = value
      case 13: c13 = value
      case 14: c14 = value
      case 15: c15 = value
      case 16: c16 = value
      case 17: c17 = value
      case 18: c18 = value
      case 19: c19 = value
      case 20: c20 = value
      case 21: c21 = value
      case 22: c22 = value
      case 23: c23 = value
      case 24: c24 = value
      case 25: c25 = value
      default: break
      }
    }
  }

  private var nodes: [Node]

  public init() {
    self.nodes = [Node()]
  }

  /// Number of contiguous nodes currently allocated in the flat array.
  public var nodeCount: Int { nodes.count }

  @inline(__always)
  private static func asciiSlot(for byte: UInt8) -> Int? {
    let lower = byte | 0x20
    guard lower >= 0x61 && lower <= 0x7A else { return nil }
    return Int(lower - 0x61)
  }

  /// Insert a lowercase (or mixed-case) ASCII pattern with an optional compact ID.
  public mutating func insert(_ word: String, id: Int = 0) {
    precondition(id >= 0 && id <= Int(Int16.max), "Trie pattern ID out of Int16 range")
    var current = 0
    for byte in word.utf8 {
      guard let slot = Self.asciiSlot(for: byte) else {
        preconditionFailure("ASCII Trie only accepts a-z/A-Z patterns, got: \(word)")
      }
      let next = nodes[current].child(at: slot)
      if next >= 0 {
        current = Int(next)
      } else {
        precondition(nodes.count <= Int(Int16.max), "Trie node count exceeded Int16 capacity")
        let newIndex = Int16(nodes.count)
        nodes.append(Node())
        nodes[current].setChild(newIndex, at: slot)
        current = Int(newIndex)
      }
    }
    nodes[current].matchID = Int16(id)
  }

  /// Zero-allocation longest-prefix match starting at `startIndex` in a `[Character]` buffer.
  public func matchLongestPrefix(in chars: [Character], from startIndex: Int = 0) -> Match? {
    var current = 0
    var bestLength = 0
    var bestID: Int16 = -1
    var index = startIndex
    let end = chars.count

    while index < end {
      guard let ascii = chars[index].asciiValue,
        let slot = Self.asciiSlot(for: ascii)
      else { break }

      let next = nodes[current].child(at: slot)
      guard next >= 0 else { break }

      current = Int(next)
      index += 1
      let id = nodes[current].matchID
      if id >= 0 {
        bestLength = index - startIndex
        bestID = id
      }
    }

    guard bestLength > 0 else { return nil }
    return Match(length: bestLength, id: Int(bestID))
  }

  /// Zero-allocation longest-prefix match over a sequence of UTF-8 / ASCII bytes.
  public func matchLongestPrefix<Bytes: Sequence>(utf8 bytes: Bytes) -> Match?
  where Bytes.Element == UInt8 {
    var current = 0
    var depth = 0
    var bestLength = 0
    var bestID: Int16 = -1

    for byte in bytes {
      guard let slot = Self.asciiSlot(for: byte) else { break }
      let next = nodes[current].child(at: slot)
      guard next >= 0 else { break }

      current = Int(next)
      depth += 1
      let id = nodes[current].matchID
      if id >= 0 {
        bestLength = depth
        bestID = id
      }
    }

    guard bestLength > 0 else { return nil }
    return Match(length: bestLength, id: Int(bestID))
  }

  /// Find the longest prefix of `text` that exists in the Trie (case-insensitive ASCII).
  /// Returns the matched slice of `text`, preserving its casing.
  public func findLongestPrefix(in text: String) -> String? {
    var current = 0
    var bestEndIndex: String.Index?
    var idx = text.startIndex

    while idx < text.endIndex {
      guard let ascii = text[idx].asciiValue,
        let slot = Self.asciiSlot(for: ascii)
      else { break }

      let next = nodes[current].child(at: slot)
      guard next >= 0 else { break }

      current = Int(next)
      idx = text.index(after: idx)
      if nodes[current].matchID >= 0 {
        bestEndIndex = idx
      }
    }

    guard let bestEndIndex else { return nil }
    return String(text[..<bestEndIndex])
  }
}
