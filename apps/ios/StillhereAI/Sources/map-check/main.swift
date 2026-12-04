// Tests the phone's offline maps on a Mac: downloads a state, reads a tile, searches places, builds chat map context.
//
//   swift run -c release map-check <empty data folder> [state code, default DC] [lon lat]

import Foundation
import StillhereAI

let args = CommandLine.arguments
guard args.count >= 2 else { print("usage: map-check <data folder> [state] [lon lat]"); exit(2) }
let data = URL(fileURLWithPath: args[1])
let code = args.count > 2 ? args[2] : "DC"
let lon = args.count > 4 ? Double(args[3])! : -77.0365, lat = args.count > 4 ? Double(args[4])! : 38.8977
let source = try! String(contentsOf: URL(fileURLWithPath: "../../desktop/MAPS_URL"), encoding: .utf8)
let maps = MapStore(root: data.appendingPathComponent("maps"), source: source)

if maps.installed()[code] == nil {
    var t = Date()
    maps.install(code)
    while true {
        let j = maps.jobsJSON()[code] as? [String: Any]
        if Date().timeIntervalSince(t) > 2 { print("  ", j ?? [:]); t = Date() }
        if j?["state"] as? String != "downloading" { print("download:", j ?? [:]); break }
        Thread.sleep(forTimeInterval: 0.2)
    }
}
print("installed:", maps.installed())

// The tile under the point at zoom 14, like MapLibre would ask for.
let z = 14, n = Double(1 << z)
let x = Int((lon + 180) / 360 * n), y = Int((1 - log(tan(lat * .pi / 180) + 1 / cos(lat * .pi / 180)) / .pi) / 2 * n)
var t = Date()
if let tile = maps.tile(z, x, y) {
    print("tile \(z)/\(x)/\(y): \(tile.count) bytes, first byte 0x\(String(tile.first!, radix: 16)) (0x1a = protobuf layer), \(String(format: "%.1f", Date().timeIntervalSince(t) * 1000)) ms")
} else { print("tile \(z)/\(x)/\(y): none") }
print("tile 0/0/0:", maps.tile(0, 0, 0)?.count ?? -1, "bytes")

for (q, near) in [("hospital", true), ("pharmacies", true), ("Lincoln Memorial", false), ("main street", false)] {
    t = Date()
    let r = maps.search(q, lon: lon, lat: lat, near: near)
    print("\nsearch \"\(q)\" near=\(near) in \(String(format: "%.2f", Date().timeIntervalSince(t)))s")
    for p in r.prefix(4) { print("  \(p["name"]!) — \(p["label"]!), \(p["town"]!)") }
}

// Chat context with a saved location and one pin.
try! JSONSerialization.data(withJSONObject: ["lng": lon, "lat": lat]).write(to: data.appendingPathComponent("location.json"))
try! JSONSerialization.data(withJSONObject: [["id": "p1", "label": "Rally point", "kind": "meeting", "note": "north steps", "lng": lon + 0.01, "lat": lat + 0.01]])
    .write(to: data.appendingPathComponent("pins.json"))
let svc = ChatService(engine: Engine(), library: nil, maps: maps, pins: data.appendingPathComponent("pins.json"), me: data.appendingPathComponent("location.json"))
print("\nmap context for \"Where's the nearest hospital?\":")
print(svc.mapContext("Where's the nearest hospital?"))
print("\nmap context for \"How do I purify water?\" (should be empty):")
print(svc.mapContext("How do I purify water?").isEmpty ? "(empty)" : "NOT EMPTY")

// The phone's live GPS (Location.swift): a current fix, an old one while waiting, and location turned off.
let now = Int(Date().timeIntervalSince1970)
for (what, obj) in [("GPS on", ["lng": lon, "lat": lat, "accuracy": 8, "at": now - 5, "gps": "on"] as [String: Any]),
                    ("GPS waiting, fix 25 minutes old", ["lng": lon, "lat": lat, "accuracy": 8, "at": now - 1500, "gps": "waiting"]),
                    ("GPS waiting, never had a fix", ["gps": "waiting"]),
                    ("location turned off", ["gps": "denied"])] {
    try! JSONSerialization.data(withJSONObject: obj).write(to: data.appendingPathComponent("location.json"))
    let lines = svc.mapContext("Where's the nearest hospital?").components(separatedBy: "\n")
    print("\n\(what):")
    for l in lines where l.hasPrefix("[M1]") || !l.hasPrefix("[M") { print("  " + l) }
}
