// Everything the app's router needs from the AI: health and setup status, starting the download, the Sources list,
// and answering a chat. Loads the models in the background once they're on the phone.

import Foundation

public final class AIService: @unchecked Sendable {
    public let engine = Engine()
    public let store: ModelStore
    public let library: Library?
    public let libraryRoot: URL        // the folder holding Final_Sources/
    public let chat: ChatService
    public let maps: MapStore
    /// False where MLX can't run (the iOS Simulator): the UI says the AI isn't running.
    public let canRun: Bool
    private let lock = NSLock()
    private var loadError: String?

    /// `data` holds pins.json, location.json and maps/; `mapsSource` is the state files' base URL.
    public init(libraryRoot: URL, database: URL, models: URL, data: URL, mapsSource: String, canRun: Bool) {
        self.libraryRoot = libraryRoot
        self.canRun = canRun
        library = try? Library(database: database)
        store = ModelStore(root: models)
        maps = MapStore(root: data.appendingPathComponent("maps", isDirectory: true), source: mapsSource)
        chat = ChatService(engine: engine, library: library, maps: maps,
                           pins: data.appendingPathComponent("pins.json"), me: data.appendingPathComponent("location.json"))
        store.onInstalled = { [weak self] m in self?.load(m) }
        for m in ModelSpec.all where store.installed(m) { load(m) }
    }

    private func load(_ m: ModelSpec) {
        guard canRun else { return }
        let folder = store.folder(m)
        Task.detached(priority: .userInitiated) { [self] in
            do {
                if m.name == ModelSpec.embed.name { try await engine.loadEmbedder(from: folder) } else { try await engine.loadChat(from: folder) }
            } catch {
                lock.withLock { loadError = "Couldn't load the AI: \(error.localizedDescription)" }
            }
        }
    }

    nonisolated(unsafe) static let tier: [String: Any] = [
        "id": "phone", "model": ModelSpec.chat.name, "name": "Small", "bytes": ModelSpec.chat.bytes, "ram_gb": 8,
        "blurb": "Qwen 3.5 with 4 billion parameters, made to run on a phone.",
    ]

    public func health() -> [String: Any] {
        ["ollama": canRun, "chat_model": ModelSpec.chat.name, "chat_name": "Small",
         "chat_model_installed": store.installed(ModelSpec.chat), "chunks": library?.chunks.count ?? 0,
         "loaded": engine.hasChat, "error": lock.withLock { loadError } as Any? ?? NSNull()]
    }

    public func setup() -> [String: Any] {
        var s = store.status()
        var tier = Self.tier
        tier["installed"] = store.installed(ModelSpec.chat)
        tier["current"] = true
        s["ollama"] = true   // downloading works everywhere, even where the model can't run (the Simulator)
        s["chat_model"] = ModelSpec.chat.name
        s["chosen"] = true
        s["tiers"] = [tier]
        s["recommended"] = "phone"
        s["ram_gb"] = (Double(ProcessInfo.processInfo.physicalMemory) / 1e9).rounded()
        return s
    }

    public func startSetup() -> [String: Any] {
        store.start()
        return setup()
    }

    /// The Sources view: one row per built-in document, plus the category list (server.py's builtin_docs).
    public func libraryListing() -> [String: Any] {
        guard let library else { return ["mine": [], "builtin": [], "hidden": [], "categories": []] }
        struct Cat: Decodable { let name: String; let blurb: String? }
        struct Cats: Decodable { let categories: [Cat] }
        let cats = (try? JSONDecoder().decode(Cats.self, from: Data(contentsOf: libraryRoot.appendingPathComponent("Final_Sources/categories.json"))))?.categories ?? []
        var docs: [String: [String: Any]] = [:]
        for c in library.chunks.values {
            var d = docs[c.doc] ?? ["doc": c.doc, "title": c.kind == "guide" ? String(c.title.components(separatedBy: " — ")[0]) : c.title,
                                    "kind": c.kind, "path": c.path, "url": c.url as Any? ?? NSNull(), "year": c.year as Any? ?? NSNull(),
                                    "dated": c.dated as Any? ?? NSNull(), "passages": 0, "pages": 0,
                                    "category": c.doc.split(separator: "/").count >= 3 ? String(c.doc.split(separator: "/")[1]) : "Other"]
            d["passages"] = (d["passages"] as! Int) + 1
            if let p = c.page { d["pages"] = max(d["pages"] as! Int, p) }
            docs[c.doc] = d
        }
        var categories = cats.map { ["name": $0.name, "blurb": $0.blurb ?? ""] }
        for name in Set(docs.values.map { $0["category"] as! String }).subtracting(cats.map(\.name)).sorted() {
            categories.append(["name": name, "blurb": ""])
        }
        let builtin = docs.values.sorted { ($0["title"] as! String).lowercased() < ($1["title"] as! String).lowercased() }
        return ["mine": [], "builtin": builtin, "hidden": [], "categories": categories]
    }
}
