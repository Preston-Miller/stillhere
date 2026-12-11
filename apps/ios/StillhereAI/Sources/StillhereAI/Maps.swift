// Offline maps on the phone: a port of apps/desktop/server/maps.py. Each installed state is one PMTiles file
// (vector tiles) plus a place-search SQLite index, downloaded from the same public R2 bucket as the desktop.
// Tiles are looked up across all installed states; border tiles are identical in both neighbors.

import CryptoKit
import Foundation
import SQLite3

/// gzip member -> its contents. Tiles and PMTiles directories are gzip; WebKit won't unzip a custom-scheme reply.
func gunzip(_ d: Data) -> Data? {
    let b = [UInt8](d)
    guard b.count > 18, b[0] == 0x1f, b[1] == 0x8b, b[2] == 8 else { return nil }
    let flags = b[3]
    var p = 10
    if flags & 4 != 0 { guard p + 2 <= b.count else { return nil }; p += 2 + (Int(b[p]) | Int(b[p + 1]) << 8) }   // extra field
    if flags & 8 != 0 { while p < b.count, b[p] != 0 { p += 1 }; p += 1 }      // file name
    if flags & 16 != 0 { while p < b.count, b[p] != 0 { p += 1 }; p += 1 }     // comment
    if flags & 2 != 0 { p += 2 }                                                // header checksum
    guard p < b.count - 8 else { return nil }
    // Foundation's .zlib is raw DEFLATE, which is what sits between the gzip header and its 8-byte trailer.
    return try? (Data(b[p..<(b.count - 8)]) as NSData).decompressed(using: .zlib) as Data
}

// MARK: - PMTiles v3 reader

final class PMTiles: @unchecked Sendable {
    let url: URL
    let minzoom, maxzoom: Int
    let bounds: [Double]
    let tileGzip: Bool
    private let fd: Int32
    private let rootOff, rootLen, leafOff, dataOff: UInt64
    private let internalGzip: Bool
    private struct Dir { var ids: [UInt64] = [], runs: [UInt64] = [], lens: [UInt64] = [], offs: [UInt64] = [] }
    private struct Key: Hashable { let off, len: UInt64 }
    private var dirs: [Key: Dir] = [:]
    private let lock = NSLock()

    init(_ url: URL) throws {
        self.url = url
        let file = open(url.path, O_RDONLY)
        guard file >= 0 else { throw AIError("Can't open \(url.lastPathComponent)") }
        var h = Data(count: 127)
        let n = h.withUnsafeMutableBytes { pread(file, $0.baseAddress, 127, 0) }
        guard n == 127, h.prefix(7) == Data("PMTiles".utf8), h[7] == 3 else { close(file); throw AIError("\(url.lastPathComponent) is not a PMTiles v3 file") }
        fd = file
        func u64(_ o: Int) -> UInt64 { UInt64(littleEndian: h.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: o, as: UInt64.self) }) }
        func i32(_ o: Int) -> Double { Double(Int32(littleEndian: h.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: o, as: Int32.self) })) / 1e7 }
        rootOff = u64(8); rootLen = u64(16); leafOff = u64(40); dataOff = u64(56)
        let ic = h[97], tc = h[98]
        guard [1, 2].contains(ic), [1, 2].contains(tc) else { close(file); throw AIError("Only uncompressed or gzip PMTiles are supported") }
        internalGzip = ic == 2; tileGzip = tc == 2
        minzoom = Int(h[100]); maxzoom = Int(h[101])
        bounds = [i32(102), i32(106), i32(110), i32(114)]
    }

    deinit { close(fd) }

    private func read(_ off: UInt64, _ len: UInt64) -> Data {
        var d = Data(count: Int(len))
        let n = d.withUnsafeMutableBytes { pread(fd, $0.baseAddress, Int(len), off_t(off)) }
        return n == Int(len) ? d : Data()
    }

    private func dir(_ off: UInt64, _ len: UInt64) -> Dir? {
        let key = Key(off: off, len: len)
        if let d = lock.withLock({ dirs[key] }) { return d }
        var data = read(off, len)
        if internalGzip { guard let u = gunzip(data) else { return nil }; data = u }
        let raw = [UInt8](data)
        var p = 0
        func varint() -> UInt64 {
            var r: UInt64 = 0, shift: UInt64 = 0
            while p < raw.count {
                let b = raw[p]; p += 1
                r |= UInt64(b & 0x7f) << shift
                if b < 0x80 { break }
                shift += 7
            }
            return r
        }
        let n = Int(varint())
        var d = Dir(), last: UInt64 = 0
        for _ in 0..<n { last += varint(); d.ids.append(last) }
        for _ in 0..<n { d.runs.append(varint()) }
        for _ in 0..<n { d.lens.append(varint()) }
        for i in 0..<n {
            let v = varint()
            d.offs.append(v == 0 && i > 0 ? d.offs[i - 1] + d.lens[i - 1] : v &- 1)
        }
        lock.withLock {
            if dirs.count > 256 { dirs.removeAll() }   // crude bound on cached leaf directories
            dirs[key] = d
        }
        return d
    }

    /// Hilbert-curve tile id used by PMTiles v3.
    static func tileID(_ z: Int, _ x0: Int, _ y0: Int) -> UInt64 {
        var x = UInt64(x0), y = UInt64(y0)
        let acc = ((UInt64(1) << (2 * UInt64(z))) - 1) / 3, n = UInt64(1) << UInt64(z)
        var d: UInt64 = 0, s = n >> 1
        while s > 0 {
            let rx: UInt64 = x & s != 0 ? 1 : 0, ry: UInt64 = y & s != 0 ? 1 : 0
            d += s * s * ((3 * rx) ^ ry)
            if ry == 0 {
                if rx == 1 { x = n - 1 - x; y = n - 1 - y }
                swap(&x, &y)
            }
            s >>= 1
        }
        return acc + d
    }

    /// The tile's bytes as stored (gzip if `tileGzip`), or nil.
    func tile(_ z: Int, _ x: Int, _ y: Int) -> Data? {
        guard minzoom <= z, z <= maxzoom, x >= 0, y >= 0, x < 1 << z, y < 1 << z else { return nil }
        let tid = Self.tileID(z, x, y)
        var off = rootOff, len = rootLen
        for _ in 0..<4 {   // root + up to 3 levels of leaf directories
            guard let d = dir(off, len) else { return nil }
            var lo = 0, hi = d.ids.count - 1, i = -1
            while lo <= hi {
                let mid = (lo + hi) / 2
                if d.ids[mid] <= tid { i = mid; lo = mid + 1 } else { hi = mid - 1 }
            }
            if i < 0 { return nil }
            if d.runs[i] == 0 { off = leafOff + d.offs[i]; len = d.lens[i]; continue }
            return tid < d.ids[i] + d.runs[i] ? read(dataOff + d.offs[i], d.lens[i]) : nil
        }
        return nil
    }
}

// MARK: - Installed states, search, downloads

/// Long features that show up as several search entries; their duplicates merge over larger distances.
private let linear: [String: String] = {
    var m: [String: String] = [:]
    for k in ["River", "Stream", "Water", "Lake", "Reservoir", "Canal", "Ditch"] { m[k] = "water" }
    for k in ["Street", "Road", "Highway", "Trail", "Pedestrian", "Track", "Footway", "Cycleway", "Service"] { m[k] = "road" }
    return m
}()

/// Straight-line distance in km, the quick flat-earth version the desktop search uses.
private func flatKm(_ x: Double, _ y: Double, _ x2: Double, _ y2: Double) -> Double {
    hypot((x2 - x) * cos((y + y2) / 2 * .pi / 180), y2 - y) * 111.2
}

public final class MapStore: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    public static let sessionID = "com.stillhereoffline.ios.maps"
    public let root: URL
    public let source: String   // base URL of the state files (apps/desktop/MAPS_URL)
    /// Set by the app delegate when iOS wakes the app to finish background map downloads.
    public var backgroundCompletion: (() -> Void)?

    private struct Part: Codable { let file, sha256, dest: String; let bytes: Int64 }
    /// Everything a download task needs to carry on by itself, kept in its taskDescription (survives relaunch).
    private struct Plan: Codable { let code: String; let parts: [Part]; let index: Int; let base, total: Int64 }
    private struct Job { var state: String; var done, total: Int64; var error: String? }

    private let lock = NSLock()
    private var archives: [String: PMTiles] = [:]
    private var jobs: [String: Job] = [:]
    private var resume: [String: Data] = [:]   // resume data, by file name
    private var cached: (at: Date, catalog: [String: Any])?
    private var session: URLSession!

    public init(root: URL, source: String) {
        self.root = root
        self.source = source.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        super.init()
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true   // can be downloaded again
        var r = root
        try? r.setResourceValues(values)
        reload()
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionID)
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        // Downloads left running when the app last quit carry on; show them as in progress.
        session.getAllTasks { tasks in
            for t in tasks where t.state == .running {
                guard let p = Self.plan(t) else { continue }
                self.lock.withLock { self.jobs[p.code] = Job(state: "downloading", done: p.base + t.countOfBytesReceived, total: p.total) }
            }
        }
    }

    func reload() {
        var found: [String: PMTiles] = [:]
        let files = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        for f in files.sorted(by: { $0.path < $1.path }) where f.pathExtension == "pmtiles" {
            if let a = try? PMTiles(f) { found[f.deletingPathExtension().lastPathComponent] = a }
        }
        lock.withLock { archives = found }
    }

    private func searchFile(_ code: String) -> URL { root.appendingPathComponent("\(code).search.sqlite") }

    /// Decompressed vector tile, or nil where no installed state has one.
    public func tile(_ z: Int, _ x: Int, _ y: Int) -> Data? {
        for a in lock.withLock({ Array(archives.values) }) {
            if let t = a.tile(z, x, y), !t.isEmpty { return a.tileGzip ? gunzip(t) : t }
        }
        return nil
    }

    public func installed() -> [String: Any] {
        var out: [String: Any] = [:]
        for (code, a) in lock.withLock({ archives }) {
            let size = (try? FileManager.default.attributesOfItem(atPath: a.url.path)[.size] as? NSNumber)?.int64Value ?? 0
            out[code] = ["bytes": size, "bounds": a.bounds, "maxzoom": a.maxzoom,
                         "search": FileManager.default.fileExists(atPath: searchFile(code).path)]
        }
        return out
    }

    public var installedCodes: [String] { lock.withLock { archives.keys.sorted() } }

    public func jobsJSON() -> [String: Any] {
        lock.withLock {
            jobs.mapValues { j in ["state": j.state, "done": j.done, "total": j.total, "error": j.error as Any? ?? NSNull()] as [String: Any] }
        }
    }

    // MARK: Place search (index built by tools/maps/make_search.py)

    private static func stems(_ q: String) -> [String] {
        Array(q.lowercased().matches(#"\w+"#).prefix(6)).map { t in
            t.count > 5 && t.hasSuffix("ies") ? String(t.dropLast(3))
                : t.count > 3 && t.hasSuffix("s") && !t.hasSuffix("ss") ? String(t.dropLast()) : t
        }
    }

    /// near=true: lon/lat is the person's saved location, and results are the closest matches to it.
    public func search(_ q: String, lon: Double?, lat: Double?, limit: Int = 8, near: Bool = false) -> [[String: Any]] {
        // Plurals: "hospitals" -> "hospital"*, "pharmacies" -> "pharmac"*. The stem is a prefix of both forms.
        let toks = Self.stems(q)
        if toks.isEmpty { return [] }
        let match = toks.map { "\"\($0)\"*" }.joined(separator: " ")
        let ql = Array(q.lowercased().matches(#"\w+"#).prefix(6)).joined(separator: " ")
        struct Row { let name, label, town: String; let x, y, w: Double; let code: String }
        var rows: [Row] = []
        for code in installedCodes {
            let p = searchFile(code)
            guard FileManager.default.fileExists(atPath: p.path) else { continue }
            let cols = "f.id,f.name,f.label,f.town,f.lon,f.lat,f.weight"
            // Three pulls, merged: best overall, exact name matches anywhere, and anything near the map center.
            // A common name like "Main Street" has thousands of entries, so "best overall" alone misses the local one.
            var pulls: [(String, [Any])] = [
                ("SELECT \(cols) FROM fts JOIN f ON f.id=fts.rowid WHERE fts MATCH ? ORDER BY f.weight DESC LIMIT 1000", [match]),
                ("SELECT \(cols) FROM f WHERE name=? COLLATE NOCASE LIMIT 2000", [q.trimmingCharacters(in: .whitespaces)]),
            ]
            if let lon, let lat {
                pulls.append(("SELECT \(cols) FROM fts JOIN f ON f.id=fts.rowid WHERE fts MATCH ? AND f.lat BETWEEN ? AND ? AND f.lon BETWEEN ? AND ? LIMIT 3000",
                              [match, lat - 0.6, lat + 0.6, lon - 0.8, lon + 0.8]))
                if near {   // rural areas: the nearest hospital can be 100+ km away
                    pulls.append(("SELECT \(cols) FROM fts JOIN f ON f.id=fts.rowid WHERE fts MATCH ? AND f.lat BETWEEN ? AND ? AND f.lon BETWEEN ? AND ? LIMIT 5000",
                                  [match, lat - 2, lat + 2, lon - 2.6, lon + 2.6]))
                }
            }
            var seen = Set<Int64>()
            SQLiteRO.open(p) { db in
                for (sql, args) in pulls {
                    SQLiteRO.query(db, sql, args) { s in
                        let id = sqlite3_column_int64(s, 0)
                        guard seen.insert(id).inserted else { return }
                        rows.append(Row(name: SQLiteRO.text(s, 1), label: SQLiteRO.text(s, 2), town: SQLiteRO.text(s, 3),
                                        x: sqlite3_column_double(s, 4), y: sqlite3_column_double(s, 5), w: sqlite3_column_double(s, 6), code: code))
                    }
                }
            }
        }
        var scored: [(Double, Row)] = []
        for r in rows {
            let n = r.name.lowercased().matches(#"\w+"#).joined(separator: " ")
            let labelWords = r.label.lowercased().split(separator: " ")
            let kind = toks.allSatisfy { q in labelWords.contains { $0.hasPrefix(q) } }   // "hospital", "gas station": that kind of place
            var s: Double
            if near, let lon, let lat {
                // "near me": closest first. A place of that kind counts its real distance; a name match alone (a hospital's
                // museum, a pet hospital) counts as about 3x farther, and a partial match much farther still.
                let words = n.split(separator: " ").map(String.init)   // whole words, so "hot springs" doesn't match "Hotel"
                let named = toks.allSatisfy { q in words.contains { [q, q + "s", q + "es", q + "ies"].contains($0) } }
                let d = flatKm(lon, lat, r.x, r.y)
                s = -(kind ? d : named ? 3 * d + 3 : 10 * d + 300)
            } else {
                s = r.w + (n == ql ? 40 : n.hasPrefix(ql) ? 5 : 0) + (kind ? 25 : 0)
                if let lon, let lat { s -= 12 * log10(1 + flatKm(lon, lat, r.x, r.y)) }   // nearby first
            }
            scored.append((s, r))
        }
        scored.sort { $0.0 > $1.0 }
        var out: [[String: Any]] = []
        for (_, r) in scored {
            // The same thing seen twice: one spot tagged two ways, or a long river/road crossing several tiles.
            let cls = linear[r.label]
            let dup = out.contains { o in
                guard (o["name"] as! String).lowercased() == r.name.lowercased() else { return false }
                let d = flatKm(o["lon"] as! Double, o["lat"] as! Double, r.x, r.y), ocls = o["cls"] as? String
                return d < 2 || (cls == "water" && ocls == "water" && d < 30) || (cls == "road" && ocls == "road" && o["town"] as! String == r.town && d < 15)
            }
            if dup { continue }
            out.append(["name": r.name, "label": r.label, "town": r.town, "state": r.code,
                        "lon": (r.x * 1e6).rounded() / 1e6, "lat": (r.y * 1e6).rounded() / 1e6, "cls": cls as Any? ?? NSNull()])
            if out.count >= limit { break }
        }
        return out
    }

    /// Closest places with one of these labels (e.g. ["Hospital"]), straight-line, within radiusKm. For the chat.
    public func nearest(lon: Double, lat: Double, labels: [String], limit: Int = 4, radiusKm: Double = 160) -> [[String: Any]] {
        let dlat = radiusKm / 111.2, dlon = dlat / max(0.2, cos(lat * .pi / 180))
        let marks = labels.map { _ in "?" }.joined(separator: ",")
        struct Row { let name, label, town: String; let x, y: Double; let code: String }
        var rows: [Row] = []
        for code in installedCodes {
            let p = searchFile(code)
            guard FileManager.default.fileExists(atPath: p.path) else { continue }
            SQLiteRO.open(p) { db in
                SQLiteRO.query(db, "SELECT name,label,town,lon,lat FROM f WHERE label IN (\(marks)) AND lat BETWEEN ? AND ? AND lon BETWEEN ? AND ?",
                               labels + [lat - dlat, lat + dlat, lon - dlon, lon + dlon]) { s in
                    rows.append(Row(name: SQLiteRO.text(s, 0), label: SQLiteRO.text(s, 1), town: SQLiteRO.text(s, 2),
                                    x: sqlite3_column_double(s, 3), y: sqlite3_column_double(s, 4), code: code))
                }
            }
        }
        var out: [[String: Any]] = []
        for (d, r) in rows.map({ (flatKm(lon, lat, $0.x, $0.y), $0) }).sorted(by: { $0.0 < $1.0 }) {
            if d > radiusKm { break }
            if out.contains(where: { ($0["name"] as! String).lowercased() == r.name.lowercased() && d - ($0["km"] as! Double) < 2 }) { continue }   // one place tagged twice
            out.append(["name": r.name, "label": r.label, "town": r.town, "state": r.code,
                        "lon": (r.x * 1e6).rounded() / 1e6, "lat": (r.y * 1e6).rounded() / 1e6, "km": d])
            if out.count >= limit { break }
        }
        return out
    }

    // MARK: Catalog and downloads

    /// The list of states the bucket offers. Blocks (called from the router's background queue); cached 10 minutes.
    public func catalog() throws -> [String: Any] {
        if let c = lock.withLock({ cached }), Date().timeIntervalSince(c.at) < 600 { return c.catalog }
        guard let url = URL(string: source + "/catalog.json") else { throw AIError("Bad map source") }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        req.setValue("Stillhere/1.0 (offline maps)", forHTTPHeaderField: "User-Agent")
        let sem = DispatchSemaphore(value: 0)
        var result: Result<[String: Any], Error> = .failure(AIError("no answer"))
        URLSession.shared.dataTask(with: req) { d, r, e in
            if let e { result = .failure(e) }
            else if (r as? HTTPURLResponse)?.statusCode != 200 { result = .failure(AIError("HTTP \((r as? HTTPURLResponse)?.statusCode ?? 0)")) }
            else if let d, let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] { result = .success(obj) }
            else { result = .failure(AIError("bad catalog")) }
            sem.signal()
        }.resume()
        sem.wait()
        let c = try result.get()
        lock.withLock { cached = (Date(), c) }
        return c
    }

    public func install(_ code: String) {
        let code = code.uppercased()
        let ok = lock.withLock { () -> Bool in
            if jobs[code]?.state == "downloading" { return false }
            jobs[code] = Job(state: "downloading", done: 0, total: 0)
            return true
        }
        guard ok else { return }
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            do {
                let states = (try catalog()["states"] as? [[String: Any]]) ?? []
                guard let e = states.first(where: { $0["code"] as? String == code }) else { throw AIError("not in catalog") }
                func part(_ d: [String: Any], _ dest: String) -> Part {
                    Part(file: d["file"] as! String, sha256: d["sha256"] as! String, dest: dest, bytes: (d["bytes"] as! NSNumber).int64Value)
                }
                // Search index first, so the map never appears without it.
                var parts: [Part] = []
                if let s = e["search"] as? [String: Any] { parts.append(part(s, "\(code).search.sqlite")) }
                parts.append(part(e, "\(code).pmtiles"))
                let total = parts.reduce(0) { $0 + $1.bytes }
                lock.withLock { jobs[code]?.total = total }
                start(Plan(code: code, parts: parts, index: 0, base: 0, total: total))
            } catch {
                fail(code, "Couldn't reach the map download server. Check your internet connection. (\(error.localizedDescription))")
            }
        }
    }

    private func start(_ plan: Plan) {
        let part = plan.parts[plan.index]
        guard let url = URL(string: source + "/" + part.file) else { return fail(plan.code, "Bad map source") }
        let task: URLSessionDownloadTask
        if let data = lock.withLock({ resume.removeValue(forKey: part.file) }) {
            task = session.downloadTask(withResumeData: data)
        } else {
            var req = URLRequest(url: url)
            req.setValue("Stillhere/1.0 (offline maps)", forHTTPHeaderField: "User-Agent")   // Cloudflare may refuse unknown agents
            task = session.downloadTask(with: req)
        }
        task.taskDescription = String(data: try! JSONEncoder().encode(plan), encoding: .utf8)
        lock.withLock { jobs[plan.code] = Job(state: "downloading", done: plan.base, total: plan.total) }
        task.resume()
    }

    private func fail(_ code: String, _ message: String) {
        lock.withLock { jobs[code] = Job(state: "error", done: jobs[code]?.done ?? 0, total: jobs[code]?.total ?? 0, error: message) }
    }

    private static func plan(_ t: URLSessionTask) -> Plan? {
        t.taskDescription.flatMap { $0.data(using: .utf8) }.flatMap { try? JSONDecoder().decode(Plan.self, from: $0) }
    }

    public func remove(_ code: String) {
        let code = code.uppercased()
        guard code.count == 2, code.allSatisfy(\.isLetter) else { return }
        session.getAllTasks { tasks in tasks.filter { Self.plan($0)?.code == code }.forEach { $0.cancel() } }
        lock.withLock { archives[code] = nil; jobs[code] = nil }
        try? FileManager.default.removeItem(at: root.appendingPathComponent("\(code).pmtiles"))
        try? FileManager.default.removeItem(at: searchFile(code))
        reload()
    }

    private static func sha256(_ file: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? h.close() }
        var hasher = SHA256()
        while let chunk = try? h.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: URLSessionDownloadDelegate

    public func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite _: Int64) {
        guard let p = Self.plan(downloadTask) else { return }
        lock.withLock { jobs[p.code]?.done = p.base + totalBytesWritten }
    }

    public func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let p = Self.plan(downloadTask) else { return }
        let part = p.parts[p.index]
        // Resumed downloads can finish under 206; the checksum below is what counts.
        guard (200..<300).contains((downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0) else {
            return fail(p.code, "The map server answered with an error. Try again later.")
        }
        guard Self.sha256(location) == part.sha256 else { return fail(p.code, "The download was corrupted. Tap Retry.") }
        let dest = root.appendingPathComponent(part.dest)
        try? FileManager.default.removeItem(at: dest)
        do { try FileManager.default.moveItem(at: location, to: dest) } catch {
            return fail(p.code, "Couldn't save the map. Is the phone out of space?")
        }
        if p.index + 1 < p.parts.count {
            start(Plan(code: p.code, parts: p.parts, index: p.index + 1, base: p.base + part.bytes, total: p.total))
        } else {
            reload()
            lock.withLock { jobs[p.code] = Job(state: "installed", done: p.total, total: p.total) }
        }
    }

    public func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError err: Error?) {
        guard let err = err as NSError?, let p = Self.plan(task) else { return }
        if let data = err.userInfo[NSURLSessionDownloadTaskResumeData] as? Data {
            lock.withLock { resume[p.parts[p.index].file] = data }
        }
        if err.code != NSURLErrorCancelled { fail(p.code, "The download stopped. Check your internet connection and tap Retry.") }
    }

    public func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DispatchQueue.main.async { self.backgroundCompletion?(); self.backgroundCompletion = nil }
    }
}

// MARK: - Small read-only SQLite helper

enum SQLiteRO {
    static func open(_ file: URL, _ body: (OpaquePointer?) -> Void) {
        var db: OpaquePointer?
        guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { sqlite3_close(db); return }
        defer { sqlite3_close(db) }
        body(db)
    }

    /// Runs `sql` with String / Double arguments; a bad query (an old index without a table) is skipped, like the desktop.
    static func query(_ db: OpaquePointer?, _ sql: String, _ args: [Any], _ each: (OpaquePointer?) -> Void) {
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(s) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, a) in args.enumerated() {
            if let d = a as? Double { sqlite3_bind_double(s, Int32(i + 1), d) }
            else { sqlite3_bind_text(s, Int32(i + 1), "\(a)", -1, transient) }
        }
        while sqlite3_step(s) == SQLITE_ROW { each(s) }
    }

    static func text(_ s: OpaquePointer?, _ i: Int32) -> String {
        sqlite3_column_text(s, i).map { String(cString: $0) } ?? ""
    }
}
