// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only

/// One tool or subcommand: its own score, nested subcommands, and flags.
public struct CommandNode: Equatable, Sendable {
    public let name: String
    public let score: UInt8
    public let children: [CommandNode]
    public let flags: [ScoredWord]

    public init(name: String, score: UInt8, children: [CommandNode], flags: [ScoredWord]) {
        self.name = name
        self.score = score
        self.children = children
        self.flags = flags
    }
}

/// The shipped command knowledge: tools with nested subcommands and flags, plus
/// pipe-target ranking. Serialized as the `GCMT` v1 binary format.
///
/// Layout (little-endian): `47 43 4d 54 | version u8 = 1 | toolCount u16`, then nodes
/// depth-first as `len u8 | name | score u8 | flagCount u8 | flags (len u8 | text | score u8)...
/// | childCount u8 | children...`, then `pipeCount u16` and pipe targets encoded as flags.
/// Maximum nesting depth is 4 (the reader fails closed on deeper trees).
public struct CommandTree: Sendable {
    private static let magic: [UInt8] = [0x47, 0x43, 0x4d, 0x54]
    private static let version: UInt8 = 1
    private static let maxDepth = 4

    private let tools: [CommandNode]
    private let pipeTargets: [ScoredWord]
    /// Tool name -> score (first tool wins a duplicate name), for O(1) lookups.
    private let toolScores: [String: UInt8]
    /// Every node of the tree, flattened at init: tools first (ids `0..<tools.count`), then
    /// their descendants. Lets a ``CommandScope`` name a node by id.
    private let nodes: [IndexedNode]
    /// Every tool, sorted by folded name, for O(log n) prefix probes and run reads.
    private let toolIndex: FoldedNameIndex
    /// The pipe targets, sorted by folded name.
    private let pipeIndex: FoldedNameIndex
    /// Pipe-target names: after a pipe these replace the halved tool of the same name.
    private let pipeNames: Set<String>
    /// Tool name -> node id (first tool wins a duplicate name).
    private let toolIDs: [String: Int]

    public init(tools: [CommandNode], pipeTargets: [ScoredWord]) {
        self.tools = tools
        self.pipeTargets = pipeTargets
        var scores: [String: UInt8] = [:]
        for tool in tools where scores[tool.name] == nil { scores[tool.name] = tool.score }
        self.toolScores = scores
        var nodes: [IndexedNode] = []
        nodes.reserveCapacity(tools.count)
        for tool in tools {
            nodes.append(IndexedNode(word: ScoredWord(text: tool.name, score: tool.score), flags: tool.flags))
        }
        var pending = Array(zip(0..<tools.count, tools))
        while let entry = pending.popLast() {
            let (id, node) = entry
            guard !node.children.isEmpty else { continue }
            var childIDs: [Int] = []
            for child in node.children {
                childIDs.append(nodes.count)
                pending.append((nodes.count, child))
                nodes.append(IndexedNode(word: ScoredWord(text: child.name, score: child.score), flags: child.flags))
            }
            nodes[id].attach(children: childIDs, names: node.children.map(\.name))
        }
        self.nodes = nodes
        self.toolIndex = FoldedNameIndex(names: tools.map(\.name))
        self.pipeIndex = FoldedNameIndex(names: pipeTargets.map(\.text))
        self.pipeNames = Set(pipeTargets.map(\.text))
        var ids: [String: Int] = [:]
        for (id, tool) in tools.enumerated() where ids[tool.name] == nil { ids[tool.name] = id }
        self.toolIDs = ids
    }

    /// Number of top-level tools (for the App's load log).
    public var toolCount: Int { tools.count }

    /// Exact, case-sensitive tool-name lookup.
    public func isKnownTool(_ word: String) -> Bool {
        toolScores[word] != nil
    }

    /// The score of the tool named exactly `name` (case-sensitive), or nil.
    public func toolScore(named name: String) -> UInt8? {
        toolScores[name]
    }

    /// True when some tool's folded name starts with `prefix.lowercased()`. O(log n).
    func hasTool(withFoldedPrefix prefix: String) -> Bool {
        toolIndex.hasEntry(withFoldedPrefix: prefix)
    }

    /// Context-aware candidates for `typed`, given the words already in the current
    /// command segment. Results are case-matched, best `limit` first.
    public func candidates(segmentWords: [String], typed: String, afterPipe: Bool, limit: Int) -> [ScoredWord] {
        var cost = SearchCost()
        return scope(segmentWords: segmentWords, afterPipe: afterPipe, cost: &cost)
            .candidates(typed: typed, limit: limit, scanned: &cost.entriesScanned)
    }

    /// Resolves the words already in a command segment to where the next token stands:
    /// top level (no words), a node (the head tool, then each later word that names a
    /// child; flags such as `-v` are stepped over), flags only (a positional argument such
    /// as `grep x`: only a `-` token still completes, to the node's flags), or none (an
    /// unknown head such as `I`). Charges one probe for the head tool and one per later
    /// word walked; never scans.
    func scope(segmentWords: [String], afterPipe: Bool, cost: inout SearchCost) -> CommandScope {
        guard let head = segmentWords.first else {
            return CommandScope(tree: self, position: .topLevel(afterPipe: afterPipe))
        }
        cost.variantsProbed += 1
        guard var id = toolIDs[head] else { return CommandScope(tree: self, position: .none) }
        for word in segmentWords.dropFirst() {
            cost.variantsProbed += 1
            if let child = nodes[id].childIDs[word] {
                id = child
            } else if !word.hasPrefix("-") {
                return CommandScope(tree: self, position: .flagsOnly(node: id))
            }
        }
        return CommandScope(tree: self, position: .node(id))
    }

    fileprivate static func ranksBefore(_ a: ScoredWord, _ b: ScoredWord) -> Bool {
        if a.score != b.score { return a.score > b.score }
        return a.text.utf8.lexicographicallyPrecedes(b.text.utf8)
    }

    /// Case-matched forms of `words`, best `limit` first.
    fileprivate static func ranked(_ words: [ScoredWord], typed: String, limit: Int) -> [ScoredWord] {
        guard limit > 0 else { return [] }
        var matched: [ScoredWord] = []
        for item in words {
            guard let display = caseMatchedForm(typed: typed, candidate: item.text) else { continue }
            matched.append(ScoredWord(text: display, score: item.score))
        }
        matched.sort(by: ranksBefore)
        return Array(matched.prefix(limit))
    }

    /// The candidates of `scope` whose folded form starts with `typed.lowercased()` (a
    /// superset of the case-matched ones), adding every entry visited to `scanned`.
    fileprivate func entries(in position: CommandScope.Position, typed: String,
                             scanned: inout Int) -> [ScoredWord] {
        switch position {
        case .none:
            return []
        case .topLevel(let afterPipe):
            let run = toolIndex.run(withFoldedPrefix: typed)
            scanned += run.count
            guard afterPipe else { return run.map { ScoredWord(text: tools[$0].name, score: tools[$0].score) } }
            let pipeRun = pipeIndex.run(withFoldedPrefix: typed)
            scanned += pipeRun.count
            return pipeRun.map { pipeTargets[$0] } + run.compactMap { i -> ScoredWord? in
                pipeNames.contains(tools[i].name) ? nil : ScoredWord(text: tools[i].name, score: tools[i].score / 2)
            }
        case .node(let id):
            let node = nodes[id]
            if typed.hasPrefix("-") || node.childIDs.isEmpty {
                guard typed.hasPrefix("-") || typed.isEmpty else { return [] }
                scanned += node.flags.count
                return node.flags
            }
            let run = node.childIndex.run(withFoldedPrefix: typed)
            scanned += run.count
            return run.map { nodes[node.children[$0]].word }
        case .flagsOnly(let id):
            guard typed.hasPrefix("-") else { return [] }
            scanned += nodes[id].flags.count
            return nodes[id].flags
        }
    }

    /// True when `position` holds an entry whose folded form starts with `prefix.lowercased()`:
    /// O(log n) over tools, pipe targets or children; a `-` prefix reads the (short) flag list.
    fileprivate func hasEntry(in position: CommandScope.Position, withFoldedPrefix prefix: String,
                              scanned: inout Int) -> Bool {
        switch position {
        case .none:
            return false
        case .topLevel(let afterPipe):
            return toolIndex.hasEntry(withFoldedPrefix: prefix)
                || (afterPipe && pipeIndex.hasEntry(withFoldedPrefix: prefix))
        case .node(let id):
            let node = nodes[id]
            if prefix.hasPrefix("-") || node.childIDs.isEmpty {
                guard prefix.hasPrefix("-") else { return false }
                return Self.anyFlag(node.flags, withFoldedPrefix: prefix, scanned: &scanned)
            }
            return node.childIndex.hasEntry(withFoldedPrefix: prefix)
        case .flagsOnly(let id):
            guard prefix.hasPrefix("-") else { return false }
            return Self.anyFlag(nodes[id].flags, withFoldedPrefix: prefix, scanned: &scanned)
        }
    }

    private static func anyFlag(_ flags: [ScoredWord], withFoldedPrefix prefix: String, scanned: inout Int) -> Bool {
        let key = prefix.lowercased()
        for (i, flag) in flags.enumerated() where flag.text.lowercased().hasPrefix(key) {
            scanned += i + 1
            return true
        }
        scanned += flags.count
        return false
    }

    // MARK: - Serialization

    /// Encodes the tree as `GCMT` v1. Names are expected to be 1...255 bytes.
    public func serialize() -> [UInt8] {
        var out = CommandTree.magic
        out.append(CommandTree.version)
        appendLE16(&out, UInt16(tools.count))
        for tool in tools { CommandTree.write(tool, to: &out) }
        appendLE16(&out, UInt16(pipeTargets.count))
        for target in pipeTargets { CommandTree.write(target, to: &out) }
        return out
    }

    private static func write(_ word: ScoredWord, to out: inout [UInt8]) {
        let bytes = Array(word.text.utf8)
        out.append(UInt8(bytes.count))
        out += bytes
        out.append(word.score)
    }

    private static func write(_ node: CommandNode, to out: inout [UInt8]) {
        write(ScoredWord(text: node.name, score: node.score), to: &out)
        out.append(UInt8(node.flags.count))
        for flag in node.flags { write(flag, to: &out) }
        out.append(UInt8(node.children.count))
        for child in node.children { write(child, to: &out) }
    }

    /// Decodes `GCMT` v1, failing closed (nil) on any structural violation.
    public init?(deserializing bytes: [UInt8]) {
        guard bytes.count >= 7, Array(bytes[0..<4]) == CommandTree.magic,
            bytes[4] == CommandTree.version
        else { return nil }
        var pos = 5
        guard let toolCount = CommandTree.readU16(bytes, &pos) else { return nil }
        var tools: [CommandNode] = []
        for _ in 0..<toolCount {
            guard let tool = CommandTree.readNode(bytes, &pos, depth: 1) else { return nil }
            tools.append(tool)
        }
        guard let pipeCount = CommandTree.readU16(bytes, &pos) else { return nil }
        var pipes: [ScoredWord] = []
        for _ in 0..<pipeCount {
            guard let word = CommandTree.readWord(bytes, &pos) else { return nil }
            pipes.append(word)
        }
        guard pos == bytes.count else { return nil }
        self.init(tools: tools, pipeTargets: pipes)
    }

    private static func readU16(_ bytes: [UInt8], _ pos: inout Int) -> Int? {
        guard pos + 2 <= bytes.count else { return nil }
        let value = Int(bytes[pos]) | (Int(bytes[pos + 1]) << 8)
        pos += 2
        return value
    }

    private static func readU8(_ bytes: [UInt8], _ pos: inout Int) -> Int? {
        guard pos < bytes.count else { return nil }
        defer { pos += 1 }
        return Int(bytes[pos])
    }

    private static func readWord(_ bytes: [UInt8], _ pos: inout Int) -> ScoredWord? {
        guard let len = readU8(bytes, &pos), len > 0, pos + len + 1 <= bytes.count else { return nil }
        let raw = Array(bytes[pos..<pos + len])
        let score = bytes[pos + len]
        pos += len + 1
        let text = String(decoding: raw, as: UTF8.self)
        guard Array(text.utf8) == raw else { return nil }
        return ScoredWord(text: text, score: score)
    }

    private static func readNode(_ bytes: [UInt8], _ pos: inout Int, depth: Int) -> CommandNode? {
        guard depth <= maxDepth, let head = readWord(bytes, &pos), let flagCount = readU8(bytes, &pos) else {
            return nil
        }
        var flags: [ScoredWord] = []
        for _ in 0..<flagCount {
            guard let flag = readWord(bytes, &pos) else { return nil }
            flags.append(flag)
        }
        guard let childCount = readU8(bytes, &pos) else { return nil }
        var children: [CommandNode] = []
        for _ in 0..<childCount {
            guard let child = readNode(bytes, &pos, depth: depth + 1) else { return nil }
            children.append(child)
        }
        return CommandNode(name: head.text, score: head.score, children: children, flags: flags)
    }
}

private func appendLE16(_ out: inout [UInt8], _ value: UInt16) {
    out.append(UInt8(value & 0xff))
    out.append(UInt8(value >> 8))
}

/// Where the token being typed stands in a command segment, resolved once per ranking
/// pass by ``CommandTree/scope(segmentWords:afterPipe:cost:)``; every completion and typo
/// probe of the pass reads it instead of walking the tree again.
struct CommandScope: Sendable {
    enum Position: Equatable, Sendable {
        /// The first word of a segment: tools (after a pipe, pipe targets first and the
        /// other tools at half score).
        case topLevel(afterPipe: Bool)
        /// A node's children, or its flags for a `-` token or when it has no children (an
        /// empty token then lists its flags).
        case node(Int)
        /// A positional argument: only a `-` token completes, to the node's flags.
        case flagsOnly(node: Int)
        /// No candidates: the head is not a known tool.
        case none
    }

    fileprivate let tree: CommandTree
    let position: Position

    fileprivate init(tree: CommandTree, position: Position) {
        self.tree = tree
        self.position = position
    }

    /// True when some candidate's folded form starts with `prefix.lowercased()`. Charges
    /// one probe (none when the scope is ``Position/none``: nothing to look up).
    func hasEntry(withFoldedPrefix prefix: String, cost: inout SearchCost) -> Bool {
        guard position != .none else { return false }
        cost.variantsProbed += 1
        return tree.hasEntry(in: position, withFoldedPrefix: prefix, scanned: &cost.entriesScanned)
    }

    /// The case-matched candidates for `typed`, best `limit` first (score desc, then UTF-8
    /// text), adding every entry visited (the matching run, or the flag list) to `scanned`.
    func candidates(typed: String, limit: Int, scanned: inout Int) -> [ScoredWord] {
        guard limit > 0 else { return [] }
        return CommandTree.ranked(tree.entries(in: position, typed: typed, scanned: &scanned), typed: typed,
                                  limit: limit)
    }
}

/// One node of a ``CommandTree`` with its children by id and by name.
private struct IndexedNode: Sendable {
    let word: ScoredWord
    let flags: [ScoredWord]
    /// Child node ids, in stored order.
    private(set) var children: [Int] = []
    /// Child name -> node id (first child wins a duplicate name).
    private(set) var childIDs: [String: Int] = [:]
    /// The children by folded name; positions index ``children``.
    private(set) var childIndex = FoldedNameIndex(names: [])

    init(word: ScoredWord, flags: [ScoredWord]) {
        self.word = word
        self.flags = flags
    }

    mutating func attach(children ids: [Int], names: [String]) {
        children = ids
        for (id, name) in zip(ids, names) where childIDs[name] == nil { childIDs[name] = id }
        childIndex = FoldedNameIndex(names: names)
    }
}

/// Names sorted by folded UTF-8 bytes (ties: stored position), each mapped back to its
/// position in the list it was built from. A folded-prefix run is contiguous, so a prefix
/// probe is one binary search and a run read visits only its matches.
private struct FoldedNameIndex: Sendable {
    private let keys: [[UInt8]]
    private let positions: [Int]

    init(names: [String]) {
        let sorted = names.enumerated()
            .map { (key: Array($0.element.lowercased().utf8), position: $0.offset) }
            .sorted { a, b in a.key == b.key ? a.position < b.position : a.key.lexicographicallyPrecedes(b.key) }
        keys = sorted.map(\.key)
        positions = sorted.map(\.position)
    }

    private func lowerBound(_ key: [UInt8]) -> Int {
        var lo = 0
        var hi = keys.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if keys[mid].lexicographicallyPrecedes(key) { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    func hasEntry(withFoldedPrefix prefix: String) -> Bool {
        let key = Array(prefix.lowercased().utf8)
        let i = lowerBound(key)
        return i < keys.count && keys[i].starts(with: key)
    }

    /// Positions of every name whose fold starts with `prefix.lowercased()`, in folded order.
    func run(withFoldedPrefix prefix: String) -> [Int] {
        let key = Array(prefix.lowercased().utf8)
        var i = lowerBound(key)
        var out: [Int] = []
        while i < keys.count, keys[i].starts(with: key) {
            out.append(positions[i])
            i += 1
        }
        return out
    }
}
