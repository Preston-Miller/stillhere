// The phone's version of the desktop server's POST /api/chat: search the library, build the prompt, stream the
// answer as NDJSON events the shared UI already understands. Keep in step with apps/desktop/server/server.py.

import Foundation

public final class ChatService: @unchecked Sendable {
    let engine: Engine
    let library: Library?
    let maps: MapStore?
    let pins: URL?, me: URL?   // the user's pins.json and location.json (Router writes them)

    public init(engine: Engine, library: Library?, maps: MapStore? = nil, pins: URL? = nil, me: URL? = nil) {
        self.engine = engine
        self.library = library
        self.maps = maps
        self.pins = pins
        self.me = me
    }

    /// Answers one chat request (the UI's JSON body). `emit` gets each event; returns when the answer is done.
    /// Cancel the calling task to stop (the Stop button).
    public func run(body: Data, emit: @escaping @Sendable ([String: Any]) -> Void) async {
        guard let req = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            return emit(["type": "error", "message": "bad request"])
        }
        let messages: [[String: String]] = Array(((req["messages"] as? [[String: Any]]) ?? []).compactMap { m -> [String: String]? in
            guard let role = m["role"] as? String, role == "user" || role == "assistant", let content = m["content"] as? String else { return nil }
            return ["role": role, "content": content]
        }.suffix(8))
        guard let last = messages.last, last["role"] == "user" else {
            return emit(["type": "error", "message": "last message must be from the user"])
        }
        let fast = req["fast"] as? Bool == true, nolib = req["library"] as? Bool == false
        do {
            // Reading excerpts is most of the wait before the first word (about 300 tokens a second on an iPhone),
            // so the phone sends fewer, shorter ones than the desktop: 3 sources, 2 passages each, one PDF page widened.
            var hits: [Hit] = []
            let q = Self.retrievalQuery(messages)
            if !nolib, let library {
                let vector = engine.hasEmbedder ? try await engine.embed(Library.queryText(q)) : nil
                hits = fast ? library.search(q, vector: vector, limit: 3, widen: 0, passages: 1)
                     : library.search(q, vector: vector, limit: 3, widen: 1, carry: 80, passages: 2)
            }
            try Task.checkCancellation()
            let sources: [[String: Any]] = hits.enumerated().map { i, h in
                let c = h.chunk
                return ["n": i + 1, "id": c.id, "kind": c.kind, "title": c.title, "path": c.path, "page": c.page as Any? ?? NSNull(),
                        "url": c.url as Any? ?? NSNull(), "text": h.text, "cosine": h.cosine, "year": c.year as Any? ?? NSNull(),
                        "dated": c.dated as Any? ?? NSNull(), "mine": false]
            }
            // Map items: where the user is, their pins, and nearby places, only when the question is about places.
            var places: [[String: Any]] = [], mapText = ""
            if let maps, let pins, let me { (places, mapText) = MapContext.build(q, maps: maps, pins: pins, me: me) }
            emit(["type": "places", "places": places])
            emit(["type": "sources", "sources": sources])

            let evidence = sources.map { s -> String in
                let page = (s["page"] as? Int).map { ", page \($0)" } ?? ""
                return "[\(s["n"]!)] \(s["title"]!)\(page)\(Self.dated(s))\n\(s["text"]!)"
            }.joined(separator: "\n\n")
            var system = nolib ? Prompts.systemNolib
                : Prompts.system + "\n\nLIBRARY EXCERPTS:\n\n" + (!evidence.isEmpty ? evidence : mapText.isEmpty ? Prompts.noSources : Prompts.noSourcesMap)
            if !mapText.isEmpty { system += Prompts.mapRules + "\n\nMAP DATA:\n\n" + mapText }
            var history = messages.map { m in
                ["role": m["role"]!, "content": m["role"] == "assistant" ? Self.stripCitations(m["content"]!) : m["content"]!]
            }
            if history.count > 1 { history[history.count - 1]["content"]! += nolib ? Prompts.followupNolib : Prompts.followup + (sources.isEmpty ? "" : Prompts.followupCite) }
            if !sources.isEmpty { history[history.count - 1]["content"]! += Self.doseRows(messages, sources) }
            if !sources.isEmpty { history[history.count - 1]["content"]! += Self.olderNote(sources) }
            if fast { history[history.count - 1]["content"]! += Prompts.fast }

            var answer = "", seen = Set<String>(), lineStart = answer.startIndex, looped = false
            var stats: Engine.Stats?
            stream: for try await e in engine.respond([["role": "system", "content": system]] + history) {
                switch e {
                case .text(let t):
                    answer += t
                    emit(["type": "token", "text": t])
                    // Loop guard: a long line written a second time means the model is repeating itself.
                    while let nl = answer[lineStart...].firstIndex(of: "\n") {
                        let key = String(answer[lineStart..<nl]).replacing(#"\[\d+\]|^\s*(?:[-*•]|\d+[.)])\s*"#, with: "")
                            .trimmingCharacters(in: .whitespaces).lowercased()
                        if key.count >= 40 {
                            if seen.contains(key) {
                                answer = String(answer[..<lineStart]).trimmingCharacters(in: .whitespacesAndNewlines)
                                looped = true
                                break stream
                            }
                            seen.insert(key)
                        }
                        lineStart = answer.index(after: nl)
                    }
                case .done(let s): stats = s
                }
            }
            // The last line has no newline after it, so the guard above never saw it: check it too.
            if !looped, seen.contains(String(answer[lineStart...]).replacing(#"\[\d+\]|^\s*(?:[-*•]|\d+[.)])\s*"#, with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) {
                answer = String(answer[..<lineStart]).trimmingCharacters(in: .whitespacesAndNewlines)
                looped = true
            }
            try Task.checkCancellation()
            let r = { (x: Double) in (x * 10).rounded() / 10 }
            emit(["type": "done", "text": looped ? answer : NSNull(), "unverified": Self.unverifiedNumbers(answer, sources, places),
                  "truncated": stats?.truncated ?? false, "fast": fast, "nolib": nolib,
                  "stats": ["prompt_tokens": stats?.promptTokens ?? 0, "answer_tokens": stats?.answerTokens ?? 0,
                            "seconds": r((stats?.readSeconds ?? 0) + (stats?.writeSeconds ?? 0)),
                            "read_seconds": r(stats?.readSeconds ?? 0), "write_seconds": r(stats?.writeSeconds ?? 0)]])
        } catch is CancellationError {
        } catch {
            emit(["type": "error", "message": error.localizedDescription])
        }
    }

    /// The map data block the model would get for this question (for map-check).
    public func mapContext(_ question: String) -> String {
        guard let maps, let pins, let me else { return "" }
        return MapContext.build(question, maps: maps, pins: pins, me: me).1
    }

    // MARK: Helpers (same as server.py)

    static func dated(_ s: [String: Any]) -> String {
        guard let y = s["year"] as? Int else { return "" }
        switch s["dated"] as? String {
        case "retrieved": return " (web page, saved \(y))"
        case "stated": return " (published \(y))"
        default: return " (about \(y))"
        }
    }

    static func retrievalQuery(_ messages: [[String: String]]) -> String {
        let users = messages.filter { $0["role"] == "user" }.map { $0["content"]! }
        var q = users.last!
        // Short follow-ups ("what about at night?") need the previous question for context.
        if users.count > 1, q.split(whereSeparator: \.isWhitespace).count < 8 { q = users[users.count - 2] + " " + q }
        return q
    }

    static func stripCitations(_ text: String) -> String { text.replacing(#"\s*\[M?\d+\]"#, with: "") }

    /// Dosing charts: tells the model which chart rows match a weight the person gave, or "".
    static func doseRows(_ messages: [[String: String]], _ sources: [[String: Any]]) -> String {
        let weight = try! NSRegularExpression(pattern: #"(\d{1,3}(?:\.\d)?)\s*(lbs?|pounds?|kg|kilos?|kilograms?)\b"#, options: .caseInsensitive)
        var w: Double?
        for m in messages where m["role"] == "user" {
            let s = m["content"]!
            for r in weight.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
                let n = Double(s[Range(r.range(at: 1), in: s)!])!, unit = s[Range(r.range(at: 2), in: s)!].lowercased()
                w = n * (unit.hasPrefix("k") ? 2.2046 : 1)
            }
        }
        guard let w else { return "" }
        let lb = Int(w.rounded())
        let row = try! NSRegularExpression(pattern: #"- ([^-]+?), child weighing (\d+) to (\d+) lb \(or[^)]*\): (give [\d.]+ mL|ask a doctor)"#)
        var hits: [String] = [], seen = Set<String>()
        for s in sources {
            let text = s["text"] as! String
            for r in row.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                let g = (1...4).map { String(text[Range(r.range(at: $0), in: text)!]) }
                guard Int(g[1])! <= lb, lb <= Int(g[2])!, seen.insert(g[0] + g[1] + g[2]).inserted else { continue }
                hits.append("- \(g[0]): the \(g[1]) to \(g[2]) lb row says \(g[3]) [\(s["n"]!)]")
            }
        }
        if hits.isEmpty { return "" }
        return "\n\n(Weight check by the app: the child weighs about \(lb) lb, so these are the correct chart rows:\n" + hits.joined(separator: "\n") +
            "\nGive exactly that dose for the medicine asked about, and name the weight row. The weight is known, so the age column " +
            "does not apply: don't give the dose for the child's age.)"
    }

    /// A note naming which excerpts come from an older manual when a newer one was also found, or "".
    static func olderNote(_ sources: [[String: Any]]) -> String {
        let manuals = sources.filter { $0["dated"] as? String == "stated" && $0["kind"] as? String == "pdf" && $0["mine"] as? Bool != true }
        let years = Set(manuals.compactMap { $0["year"] as? Int })
        guard years.count > 1, let newest = years.max() else { return "" }
        func names(_ ss: [[String: Any]]) -> String { ss.map { "[\($0["n"]!)]" }.joined(separator: " ") }
        let new = names(manuals.filter { $0["year"] as? Int == newest }), old = names(manuals.filter { $0["year"] as? Int != newest })
        return "\n\n(Source check by the app: \(new) are from the newest manual (\(newest)). \(old) are from an older one, and some of its " +
            "advice is now known to do harm. If \(new) cover this problem, write the steps from those only: don't use any step, drug or " +
            "device that only \(old) mention, not even in the extra part at the end.)"
    }

    /// For each cited line, numbers that appear in none of the cited excerpts or map items.
    static func unverifiedNumbers(_ answer: String, _ sources: [[String: Any]], _ places: [[String: Any]] = []) -> [[String: Any]] {
        let texts = Dictionary(uniqueKeysWithValues: sources.map { ("\($0["n"]!)", $0["text"] as! String) }
            + places.map { ("M\($0["m"]!)", $0["text"] as! String) })
        var flags: [[String: Any]] = []
        for (i, line) in answer.components(separatedBy: "\n").enumerated() {
            let cites = Set(line.matches(#"\[(M?\d+)\]"#).map { String($0.dropFirst().dropLast()) }.filter { texts[$0] != nil })
            if cites.isEmpty { continue }
            let body = line.replacing(#"\[M?\d+\]"#, with: "").replacing(#"^\s*\d+[.)]\s+"#, with: "")
            let pool = cites.map { texts[$0]! }.joined(separator: " ").replacingOccurrences(of: ",", with: "")
            let missing = body.matches(#"\d+(?:[.,]\d+)?"#).filter { !pool.contains($0.replacingOccurrences(of: ",", with: "")) }
            if !missing.isEmpty { flags.append(["line": i, "numbers": missing]) }
        }
        return flags
    }
}
