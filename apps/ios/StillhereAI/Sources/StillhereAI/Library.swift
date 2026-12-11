// The phone's version of apps/desktop/server/library.py: hybrid (keyword + embedding) search over the
// built library.sqlite. Keep the numbers and rules here in step with library.py.

import Foundation
import SQLite3

public struct Chunk: Sendable {
    public let id, kind, doc, title, path, text: String
    public let page: Int?
    public let url: String?
    public let year: Int?
    public let dated: String?

    var dict: [String: Any] {
        ["id": id, "kind": kind, "doc": doc, "title": title, "path": path, "text": text,
         "page": page as Any? ?? NSNull(), "url": url as Any? ?? NSNull(),
         "year": year as Any? ?? NSNull(), "dated": dated as Any? ?? NSNull()]
    }
}

/// One search result: a source (a PDF page, or a whole web page / guide) built from its best passages.
public struct Hit: Sendable {
    public let chunk: Chunk   // the best-matching passage; its id is the source id
    public let text: String
    public let cosine: Double
}

public final class Library: @unchecked Sendable {
    public static let embedModel = "qwen3-embedding:0.6b"   // what library.sqlite was embedded with
    static let queryTemplate = "Instruct: Given a question from someone preparing for or dealing with an emergency, retrieve passages from survival and emergency manuals that help answer it\nQuery: "
    static let rrfK = 60.0
    static let overlap = 60
    static let cosineFloor: Float = 0.40
    static let bm25Strong = -12.0
    static let stop = Set("a an the is it i we you to of for and or in on with what how do does can should my at this that use where when why which who would could please tell me about if are be our there their they them your was were has have had get got from as by".split(separator: " ").map(String.init))

    public let chunks: [String: Chunk]
    let vectors: [String: [Float]]
    let pages: [String: [Chunk]]   // "doc\u{1}page" -> that page's windows in reading order
    private var db: OpaquePointer?
    private let lock = NSLock()

    public init(database: URL) throws {
        guard sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            throw AIError("Couldn't open the library index.")
        }
        var chunks: [String: Chunk] = [:]
        try Self.rows(db, "SELECT id,kind,doc,title,path,page,url,text,year,dated FROM chunks") { s in
            let c = Chunk(id: col(s, 0)!, kind: col(s, 1) ?? "", doc: col(s, 2) ?? "", title: col(s, 3) ?? "",
                          path: col(s, 4) ?? "", text: col(s, 7) ?? "", page: intCol(s, 5), url: col(s, 6),
                          year: intCol(s, 8), dated: col(s, 9))
            chunks[c.id] = c
        }
        var meta: [String: String] = [:]
        try Self.rows(db, "SELECT key,value FROM meta") { s in meta[col(s, 0)!] = col(s, 1) }
        guard meta["embed_model"] == Self.embedModel else {
            throw AIError("The library was embedded with \(meta["embed_model"] ?? "?"), not \(Self.embedModel).")
        }
        var vectors: [String: [Float]] = [:]
        try Self.rows(db, "SELECT id,vector FROM vectors") { s in
            let n = Int(sqlite3_column_bytes(s, 1)) / 4
            guard let p = sqlite3_column_blob(s, 1) else { return }
            vectors[col(s, 0)!] = Array(UnsafeBufferPointer(start: p.assumingMemoryBound(to: Float.self), count: n))
        }
        var pages: [String: [Chunk]] = [:]
        for c in chunks.values where c.kind == "pdf" { pages[Self.pageKey(c.doc, c.page), default: []].append(c) }
        for k in pages.keys { pages[k]!.sort { windowIndex($0.id) < windowIndex($1.id) } }
        self.chunks = chunks
        self.vectors = vectors
        self.pages = pages
    }

    deinit { sqlite3_close(db) }

    public func storedVector(_ id: String) -> [Float]? { vectors[id] }

    /// The text to embed for a search question (Qwen3-Embedding's instruction format).
    public static func queryText(_ q: String) -> String { queryTemplate + q }

    func keyword(_ query: String, _ n: Int) -> [(String, Double)] {
        let terms = query.lowercased().matches(#"[a-z0-9]+"#).filter { !Self.stop.contains($0) && $0.count > 1 }.prefix(30)
        guard !terms.isEmpty else { return [] }
        let match = terms.map { "\"\($0)\"" }.joined(separator: " OR ")
        var out: [(String, Double)] = []
        lock.lock(); defer { lock.unlock() }
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT id,bm25(fts,0,4,1) FROM fts WHERE fts MATCH ? ORDER BY bm25(fts,0,4,1) LIMIT ?", -1, &s, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(s) }
        sqlite3_bind_text(s, 1, match, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int(s, 2, Int32(n))
        while sqlite3_step(s) == SQLITE_ROW { out.append((col(s, 0)!, sqlite3_column_double(s, 1))) }
        return out
    }

    /// Top `limit` sources for a question. `vector` is the embedded `queryText(query)`, or nil for keyword-only.
    /// The first `widen` PDF sources get their whole page plus the first `carry` words of the next page.
    /// Each source joins its best `passages` matching windows (the desktop uses 3).
    public func search(_ query: String, vector: [Float]?, limit: Int = 8, candidates: Int = 24, widen: Int = 4, carry: Int = 150,
                       passages: Int = 3) -> [Hit] {
        var cos: [String: Float] = [:]
        if let q = vector {
            for (id, v) in vectors where v.count == q.count {
                var d: Float = 0
                for i in 0..<q.count { d += q[i] * v[i] }
                cos[id] = d
            }
        }
        let vec = cos.keys.sorted { cos[$0]! > cos[$1]! }.prefix(candidates)
        let lex = keyword(query, candidates)
        let bm = Dictionary(lex, uniquingKeysWith: { a, _ in a })
        var fused: [String: Double] = [:]
        for (rank, id) in vec.enumerated() { fused[id, default: 0] += 1 / (Self.rrfK + Double(rank) + 1) }
        for (rank, (id, _)) in lex.enumerated() { fused[id, default: 0] += 1 / (Self.rrfK + Double(rank) + 1) }
        let keep = fused.keys.sorted { fused[$0]! > fused[$1]! }.filter {
            chunks[$0] != nil && ((cos[$0] ?? 0) >= Self.cosineFloor || (bm[$0] ?? 0) <= Self.bm25Strong)
        }
        // Group passages from the same PDF page (or the same web page / guide) into one source.
        var groups: [String: [String]] = [:], order: [String] = [], perDoc: [String: Int] = [:]
        for id in keep {
            let c = chunks[id]!, key = Self.sourceKey(c)
            if groups[key] == nil {
                if perDoc[c.doc, default: 0] >= 3 || order.count >= limit { continue }
                perDoc[c.doc, default: 0] += 1
                groups[key] = []
                order.append(key)
            }
            groups[key]!.append(id)
        }
        var out: [Hit] = []
        for (rank, key) in order.enumerated() {
            let ids = Array(groups[key]!.prefix(passages)), c = chunks[ids[0]]!
            var text = Self.mergeWindows(ids.map { chunks[$0]! })
            if c.kind == "pdf", rank < widen, let all = pages[key] {
                text = Self.mergeWindows(all)
                if let page = c.page, let next = pages[Self.pageKey(c.doc, page + 1)]?.first {
                    let words = next.text.split(whereSeparator: \.isWhitespace)
                    text += "\n[continues on page \(page + 1)] " + words.prefix(carry).joined(separator: " ") + (words.count > carry ? " …" : "")
                }
            }
            let best = ids.map { Double(cos[$0] ?? 0) }.max() ?? 0
            out.append(Hit(chunk: c, text: text, cosine: (best * 10000).rounded() / 10000))
        }
        return out
    }

    static func pageKey(_ doc: String, _ page: Int?) -> String { doc + "\u{1}" + (page.map(String.init) ?? "") }
    static func sourceKey(_ c: Chunk) -> String { c.kind == "pdf" ? pageKey(c.doc, c.page) : c.doc + "\u{1}" }

    /// Join matched windows of one page in reading order, dropping the overlap between adjacent windows.
    static func mergeWindows(_ chunks: [Chunk]) -> String {
        let sorted = chunks.sorted { windowIndex($0.id) < windowIndex($1.id) }
        var text = sorted[0].text, prev = windowIndex(sorted[0].id)
        for c in sorted.dropFirst() {
            let i = windowIndex(c.id)
            text += i == prev + 1 ? " " + c.text.split(whereSeparator: \.isWhitespace).dropFirst(overlap).joined(separator: " ") : " … " + c.text
            prev = i
        }
        return text
    }

    private static func rows(_ db: OpaquePointer?, _ sql: String, _ each: (OpaquePointer?) throws -> Void) throws {
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK else { throw AIError("Library index is damaged.") }
        defer { sqlite3_finalize(s) }
        while sqlite3_step(s) == SQLITE_ROW { try each(s) }
    }
}

/// PDF ids: "<path>#p12" or "<path>#p12.3"; web ids: "<path>#3"; guide ids have no window.
func windowIndex(_ id: String) -> Int {
    guard let m = id.firstGroups(#"(?:#p\d+\.(\d+)|#(\d+))$"#) else { return 0 }
    return Int(m[0] ?? m[1] ?? "") ?? 0
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
private func col(_ s: OpaquePointer?, _ i: Int32) -> String? {
    sqlite3_column_type(s, i) == SQLITE_NULL ? nil : String(cString: sqlite3_column_text(s, i))
}
private func intCol(_ s: OpaquePointer?, _ i: Int32) -> Int? {
    sqlite3_column_type(s, i) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(s, i))
}

public struct AIError: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

extension String {
    func matches(_ pattern: String) -> [String] {
        let re = try! NSRegularExpression(pattern: pattern)
        return re.matches(in: self, range: NSRange(startIndex..., in: self)).compactMap { Range($0.range, in: self).map { String(self[$0]) } }
    }

    /// Capture groups of the first match (nil for a group that didn't take part), or nil if no match.
    func firstGroups(_ pattern: String, options: NSRegularExpression.Options = []) -> [String?]? {
        let re = try! NSRegularExpression(pattern: pattern, options: options)
        guard let m = re.firstMatch(in: self, range: NSRange(startIndex..., in: self)) else { return nil }
        return (1..<max(m.numberOfRanges, 1)).map { Range(m.range(at: $0), in: self).map { String(self[$0]) } }
    }

    func replacing(_ pattern: String, with template: String) -> String {
        let re = try! NSRegularExpression(pattern: pattern)
        return re.stringByReplacingMatches(in: self, range: NSRange(startIndex..., in: self), withTemplate: template)
    }
}
