// Tests the phone's AI on a Mac, without an iPhone.
//
//   swift run -c release ai-check <models folder with chat/ and embed/> <library.sqlite> ["question"]
//
// 1. Re-embeds a few library passages and compares them with the vectors the desktop stored (should be ~1.0).
// 2. Searches the library for the question and prints the sources.
// 3. Answers the question with the chat model, streaming the NDJSON events the UI gets.

import Foundation
import StillhereAI

let args = CommandLine.arguments
guard args.count >= 3 else {
    print("usage: ai-check <models folder> <library.sqlite> [question]")
    exit(2)
}
let models = URL(fileURLWithPath: args[1]), db = URL(fileURLWithPath: args[2])
let question = args.count > 3 ? args[3] : "How do I make cloudy water safe to drink?"

let library = try Library(database: db)
let engine = Engine()
var t = Date()
try await engine.loadEmbedder(from: models.appendingPathComponent("embed"))
print("embedder loaded in \(String(format: "%.1f", Date().timeIntervalSince(t)))s")

// 1. Stored vectors were made from title + "\n" + text (build_index.py).
let sample = library.chunks.values.filter { $0.text.count < 1500 }.sorted { $0.id < $1.id }.prefix(5)
for c in sample {
    let v = try await engine.embed(c.title + "\n" + c.text)
    let stored = library.storedVector(c.id)!
    let cos = zip(v, stored).reduce(Float(0)) { $0 + $1.0 * $1.1 }
    print(String(format: "  cos %.4f  %@", cos, c.id))
}

// 2.
t = Date()
let qv = try await engine.embed(Library.queryText(question))
let hits = library.search(question, vector: qv, limit: 3, widen: 1, carry: 80, passages: 2)
print("\nsearch in \(String(format: "%.2f", Date().timeIntervalSince(t)))s for: \(question)")
for h in hits { print("  \(h.cosine)  \(h.chunk.title) p.\(h.chunk.page.map(String.init) ?? "-")  (\(h.text.count) chars)") }

// 3.
t = Date()
try await engine.loadChat(from: models.appendingPathComponent("chat"))
print("\nchat model loaded in \(String(format: "%.1f", Date().timeIntervalSince(t)))s\n")
let body = try JSONSerialization.data(withJSONObject: ["messages": [["role": "user", "content": question]]])
await ChatService(engine: engine, library: library).run(body: body) { e in
    switch e["type"] as? String {
    case "token": print(e["text"] as! String, terminator: "")
    case "sources": print("[\((e["sources"] as! [Any]).count) sources]")
    case "done": print("\n\n[done] \(e)")
    default: print("[\(e["type"]!)] \(e)")
    }
    fflush(stdout)
}
