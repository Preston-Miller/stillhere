// The phone's stand-in for apps/desktop/server/server.py: answers the same /api/* requests the shared UI
// (packages/ui) makes. The AI (health, setup, chat, library) lives in the StillhereAI package.
//
// Done: chats, pins, location (files in Application Support, same formats as the desktop app), AI chat, Sources,
// offline maps (tiles, place search, state downloads). Not on the phone: videos, adding your own documents.

import Foundation
import StillhereAI

struct Request {
    let method: String
    let path: String
    let query: [String: String]
    let body: Data
}

/// A streaming reply in progress: write NDJSON lines as they come, like the desktop server.
final class StreamSink: @unchecked Sendable {
    let emit: (Data) -> Void
    let finish: () -> Void
    private let lock = NSLock()
    private var cancel: (() -> Void)?
    private var cancelled = false

    init(emit: @escaping (Data) -> Void, finish: @escaping () -> Void) {
        self.emit = emit
        self.finish = finish
    }

    /// Called when the page stops the request (the Stop button, leaving the chat).
    var onCancel: (() -> Void)? {
        get { lock.withLock { cancel } }
        set {
            let now = lock.withLock { () -> Bool in cancel = newValue; return cancelled }
            if now { newValue?() }
        }
    }

    func cancelNow() {
        let f = lock.withLock { () -> (() -> Void)? in cancelled = true; return cancel }
        f?()
    }
}

/// What a route sends back.
enum Reply {
    case json(Int, Any)
    case raw(Int, Data, String)
    case stream(String, (StreamSink) -> Void)
}

final class Router {
    let data: URL
    let ai: AIService
    private let chats: URL
    private let pins: URL
    private let me: URL
    private let chatID = try! NSRegularExpression(pattern: "^[a-z0-9-]{8,64}$")
    private let tilePath = try! NSRegularExpression(pattern: #"^/tiles/(\d{1,2})/(\d+)/(\d+)\.mvt$"#)
    private let statePath = try! NSRegularExpression(pattern: #"^/api/maps/([A-Za-z]{2})(/install)?$"#)

    init(dataFolder: URL, ai: AIService) {
        data = dataFolder
        self.ai = ai
        chats = dataFolder.appendingPathComponent("chats", isDirectory: true)
        pins = dataFolder.appendingPathComponent("pins.json")
        me = dataFolder.appendingPathComponent("location.json")
        try? FileManager.default.createDirectory(at: chats, withIntermediateDirectories: true)
    }

    func handle(_ r: Request) -> Reply {
        switch (r.method, r.path) {
        case ("GET", "/api/health"):
            return .json(200, ai.health())
        case ("GET", "/api/setup"):
            return .json(200, ai.setup())
        case ("POST", "/api/setup/start"):
            return .json(200, ai.startSetup())
        case ("POST", "/api/models/use"), ("POST", "/api/models/remove"):
            return .json(409, ["error": "The phone has one AI size."])
        case ("POST", "/api/chat"):
            let ai = ai, body = r.body
            return .stream("application/x-ndjson") { sink in
                guard ai.canRun else {
                    sink.emit(Router.line(["type": "error", "message": "The AI can't run in the iOS Simulator. Use a real iPhone."]))
                    return sink.finish()
                }
                let task = Task {
                    await ai.chat.run(body: body) { sink.emit(Router.line($0)) }
                    sink.finish()
                }
                sink.onCancel = { task.cancel() }
            }
        case ("GET", "/api/chats"):
            return .json(200, listChats())
        case ("GET", "/api/pins"):
            return .raw(200, (try? Data(contentsOf: pins)) ?? Data("[]".utf8), "application/json")
        case ("PUT", "/api/pins"):
            guard let arr = try? JSONSerialization.jsonObject(with: r.body) as? [Any] else { return .json(400, ["error": "bad pins"]) }
            save(r.body, to: pins)
            return .json(200, ["ok": true, "count": arr.count])
        case ("GET", "/api/location"):
            return .raw(200, (try? Data(contentsOf: me)) ?? Data("null".utf8), "application/json")
        case ("PUT", "/api/location"):
            guard let obj = try? JSONSerialization.jsonObject(with: r.body, options: .fragmentsAllowed) else { return .json(400, ["error": "bad location"]) }
            if obj is NSNull { try? FileManager.default.removeItem(at: me) } else { save(r.body, to: me) }
            return .json(200, ["ok": true])
        case ("GET", "/api/library"):
            return .json(200, ai.libraryListing())
        case ("POST", "/api/library"):
            return .json(400, ["error": "Adding your own documents isn't on the phone yet."])
        case ("GET", "/api/maps"):
            let maps = ai.maps
            var out: [String: Any] = ["installed": maps.installed(), "jobs": maps.jobsJSON(), "source": maps.source]
            do { out["catalog"] = try maps.catalog() } catch {
                out["catalog_error"] = "Could not reach the map download server. Connect to the internet to add states."
            }
            return .json(200, out)
        case ("GET", "/api/search"):
            let num = { (k: String) in r.query[k].flatMap(Double.init) }
            return .json(200, ["results": ai.maps.search(String((r.query["q"] ?? "").prefix(100)), lon: num("lon"), lat: num("lat"),
                                                         near: r.query["near"] == "1")])
        case ("GET", "/api/videos"):
            return .json(200, [])
        default:
            break
        }
        if r.path.hasPrefix("/api/chats/") { return chat(r) }
        if r.method == "GET", let g = groups(tilePath, r.path) {
            // Map tiles, unzipped here: WebKit doesn't honor Content-Encoding on a custom-scheme reply.
            guard let z = Int(g[0]), let x = Int(g[1]), let y = Int(g[2]), let t = ai.maps.tile(z, x, y) else {
                return .raw(204, Data(), "application/x-protobuf")
            }
            return .raw(200, t, "application/x-protobuf")
        }
        if let g = groups(statePath, r.path) {
            switch (r.method, g[1].isEmpty) {
            case ("POST", false): ai.maps.install(g[0]); return .json(202, ["ok": true])
            case ("DELETE", true): ai.maps.remove(g[0]); return .json(200, ["ok": true])
            default: break
            }
        }
        return .json(404, ["error": "not found"])
    }

    // MARK: Chats (one JSON file each, same shape as the desktop: {title, turns, updated})

    private func chatFile(_ id: String) -> URL? {
        let ok = chatID.firstMatch(in: id, range: NSRange(id.startIndex..., in: id)) != nil
        return ok ? chats.appendingPathComponent(id + ".json") : nil
    }

    private func listChats() -> [[String: Any]] {
        let files = (try? FileManager.default.contentsOfDirectory(at: chats, includingPropertiesForKeys: nil)) ?? []
        var out: [[String: Any]] = []
        for f in files where f.pathExtension == "json" {
            guard let d = try? JSONSerialization.jsonObject(with: Data(contentsOf: f)) as? [String: Any] else { continue }
            out.append(["id": f.deletingPathExtension().lastPathComponent,
                        "title": (d["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Untitled",
                        "updated": d["updated"] as? Double ?? 0])
        }
        return out.sorted { ($0["updated"] as! Double) > ($1["updated"] as! Double) }
    }

    private func chat(_ r: Request) -> Reply {
        guard let f = chatFile(String(r.path.split(separator: "/").last ?? "")) else { return .json(404, ["error": "not found"]) }
        switch r.method {
        case "GET":
            guard let d = try? Data(contentsOf: f) else { return .json(404, ["error": "not found"]) }
            return .raw(200, d, "application/json")
        case "PUT":
            guard let d = try? JSONSerialization.jsonObject(with: r.body) as? [String: Any], let turns = d["turns"] as? [Any] else {
                return .json(400, ["error": "bad chat"])
            }
            let title = String(((d["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Untitled").prefix(120))
            let out: [String: Any] = ["title": title, "turns": turns, "updated": Date().timeIntervalSince1970]
            if let bytes = try? JSONSerialization.data(withJSONObject: out) { save(bytes, to: f) }
            return .json(200, ["ok": true])
        case "DELETE":
            try? FileManager.default.removeItem(at: f)
            return .json(200, ["ok": true])
        default:
            return .json(404, ["error": "not found"])
        }
    }

    // MARK: Helpers

    private func save(_ d: Data, to url: URL) { try? d.write(to: url, options: .atomic) }

    /// The capture groups of a whole-path match ("" for a group that didn't take part), or nil.
    private func groups(_ re: NSRegularExpression, _ s: String) -> [String]? {
        guard let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (1..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } ?? "" }
    }

    static func line(_ obj: Any) -> Data {
        var d = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
        d.append(0x0A)
        return d
    }
}
