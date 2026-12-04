// Map context for the chat (port of apps/desktop/server/mapctx.py): the person's saved location, their pins, and
// nearby places from the downloaded state maps, as numbered map items [M1], [M2]... the model cites like excerpts.
// Only added when the question is about places, so ordinary questions keep their short prompt.
// Distances are straight lines from My location; the maps can't do road routing.

import Foundation

enum MapContext {
    /// What a question can ask to find, and the search-index labels that count as that kind of place.
    static let kinds: [(String, String, [String])] = [
        ("hospital", #"hospital|emergency room|\ber\b|trauma cent"#, ["Hospital"]),
        ("clinic or doctor", #"clinic|doctor|urgent care|physician|medical care|medical help"#, ["Clinic", "Doctors"]),
        ("pharmacy", #"pharmac|drug ?store|prescription|medication|medicine|insulin"#, ["Pharmacy"]),
        ("gas station", #"\bgas\b|fuel|gasoline|diesel|petrol"#, ["Gas station"]),
        ("grocery store", #"grocer|supermarket|buy food|get food|food store|groceries"#, ["Supermarket"]),
        ("police", #"police|sheriff|law enforcement"#, ["Police"]),
        ("ranger station", #"ranger"#, ["Ranger station"]),
        ("fire station", #"fire station|fire department|firefighter"#, ["Fire station"]),
        ("campground", #"campground|camp ?site|place to camp|camping"#, ["Campground"]),
        ("shelter", #"shelter|cabin|hut"#, ["Shelter"]),
        ("drinking water", #"water|spring"#, ["Spring", "Drinking water", "Watering place"]),
        ("lake, river or stream", #"lake|river|stream|creek|reservoir"#, ["Lake", "Reservoir", "River", "Stream"]),
        ("hardware store", #"hardware|lumber|tools"#, ["Hardware"]),
        ("trailhead", #"trailhead|\btrails?\b|hike|hiking"#, ["Trailhead"]),
        ("town", #"\btown|\bcity\b|village|settlement|civilization"#, ["City", "Town", "Village"]),
    ]
    // A question is about places when it says so outright (nearest, how far, near me...), or when a looser word
    // (where, find, near...) comes with a kind of place from `kinds`. "Where should I put a generator?" is not a map
    // question; "where can I get water?" is. Same rule as mapctx.py.
    static let placeIntent = #"\b(nearest|nearby|closest|near (me|here|us)|close by|around (here|me)|directions? to|how far|evacuat\w*|meet(ing)? (point|spot|place)|rally point|my location|in my area|where am i|on (the|my) map)\b"#
    static let placeLoose = #"\b(near|close to|around|where|find|route|directions?|distance|miles?|km|kilomet\w*|walk to|drive to|get to|go to|head to|local|location|map)\b"#
    static let pinWords = #"\b(pins?|pinned|saved (spot|place|point)s?|marked|my (cache|stash|meeting|spot)s?|meeting (point|spot|place)|rally point)\b"#
    static let pinKindNames = ["meeting": "meeting point", "water": "water", "shelter": "shelter", "supplies": "supplies / cache",
                               "medical": "medical", "danger": "danger", "other": "other"]
    static let settlement = ["City", "Town", "Village", "Hamlet"]
    static let maxPins = 25

    static func found(_ pattern: String, _ s: String, ci: Bool = false) -> Bool {
        s.firstGroups(pattern, options: ci ? .caseInsensitive : []) != nil
    }

    /// Great-circle distance in km between (lon, lat) pairs.
    static func km(_ a: (Double, Double), _ b: (Double, Double)) -> Double {
        let r = Double.pi / 180, p1 = a.1 * r, p2 = b.1 * r, dp = p2 - p1, dl = (b.0 - a.0) * r
        let h = pow(sin(dp / 2), 2) + cos(p1) * cos(p2) * pow(sin(dl / 2), 2)
        return 2 * 6371.0088 * asin(sqrt(h))
    }

    static func compass(_ a: (Double, Double), _ b: (Double, Double)) -> String {
        let r = Double.pi / 180, p1 = a.1 * r, p2 = b.1 * r, dl = (b.0 - a.0) * r
        let deg = (atan2(sin(dl) * cos(p2), cos(p1) * sin(p2) - sin(p1) * cos(p2) * cos(dl)) / r + 360).truncatingRemainder(dividingBy: 360)
        let names = ["N", "NNE", "NE", "ENE", "E", "ESE", "SE", "SSE", "S", "SSW", "SW", "WSW", "W", "WNW", "NW", "NNW"]
        return names[Int((deg / 22.5).rounded()) % 16]
    }

    /// "1.6 miles NW of your location (straight line)", or "" without a location.
    static func away(_ me: (Double, Double)?, _ lon: Double, _ lat: Double) -> String {
        guard let me else { return "" }
        let d = km(me, (lon, lat))
        if d < 0.03 { return "at your location" }
        let mi = d / 1.609344
        let dist = mi < 0.1 ? "\(Int((mi * 5280 / 10).rounded()) * 10) feet" : mi < 10 ? String(format: "%.1f miles", mi) : "\(Int(mi.rounded())) miles"
        return "\(dist) \(compass(me, (lon, lat))) of your location (straight line)"
    }

    /// "12 minutes", "3 hours", "2 days".
    static func minutes(_ seconds: Double) -> String {
        let m = Int((seconds / 60).rounded())
        if m < 90 { return m == 1 ? "1 minute" : "\(max(m, 1)) minutes" }
        let h = Int((seconds / 3600).rounded())
        return h < 36 ? "\(h) hours" : "\(Int((seconds / 86400).rounded())) days"
    }

    static func readJSON(_ url: URL) -> Any? {
        (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0, options: .fragmentsAllowed) }
    }

    private static func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }

    /// (items for the page, text block for the model). Both empty when the question isn't about places.
    static func build(_ question: String, maps: MapStore, pins pinsURL: URL, me meURL: URL) -> ([[String: Any]], String) {
        let q = question.lowercased()
        var pins = ((readJSON(pinsURL) as? [Any]) ?? []).compactMap { $0 as? [String: Any] }.filter { num($0["lng"]) != nil && num($0["lat"]) != nil }
        let meObj = readJSON(meURL) as? [String: Any]
        let me: (Double, Double)? = num(meObj?["lng"]).flatMap { lng in num(meObj?["lat"]).map { (lng, $0) } }
        // On the phone My location is the live GPS (Location.swift adds "gps", "at", "accuracy"); on a computer it's set by hand.
        let gps = meObj?["gps"] as? String
        let age = num(meObj?["at"]).map { Date().timeIntervalSince1970 - $0 }
        let labelHit = pins.contains { p in
            ((p["label"] as? String) ?? "").lowercased().matches(#"\w+"#).contains { w in
                w.count >= 4 && found(#"\b"# + NSRegularExpression.escapedPattern(for: w) + #"\b"#, q)
            }
        }
        let intent = found(placeIntent, q, ci: true) || (found(placeLoose, q, ci: true) && kinds.contains { found($0.1, q) })
        guard intent || labelHit || found(pinWords, q, ci: true) else { return ([], "") }
        let installed = maps.installedCodes
        var items: [[String: Any]] = [], lines: [String] = [], notes: [String] = []
        func add(_ kind: String, _ name: String, _ sub: String, _ lon: Double, _ lat: Double, _ text: String, pin: String? = nil) {
            var item: [String: Any] = ["m": items.count + 1, "kind": kind, "name": name, "sub": sub, "lng": lon, "lat": lat, "text": text]
            if let pin { item["pin"] = pin }
            items.append(item)
            lines.append("[M\(items.count)] \(text)")
        }
        let f5 = { (x: Double) in String(format: "%.5f", x) }
        if let me {
            let town = maps.nearest(lon: me.0, lat: me.1, labels: settlement, limit: 1, radiusKm: 40)
            let near = town.first.map { ", near \($0["name"] as! String)" } ?? ""
            var how = "the spot the user saved as theirs"
            if let gps {
                let acc = num(meObj?["accuracy"]).map { ", accurate to about \(Int($0)) m" } ?? ""
                how = gps == "on" ? "from the phone's GPS\(acc)\(age.map { $0 > 120 ? ", \(Self.minutes($0)) old" : "" } ?? "")"
                    : "the phone's last GPS fix, \(age.map { Self.minutes($0) } ?? "some time") old; there is no current fix"
                if gps != "on" { notes.append("Distances are from the last GPS fix, which may be out of date. Say so briefly in the answer.") }
            }
            add("me", "My location", "\(f5(me.1)), \(f5(me.0))", me.0, me.1,
                "My location (\(how)): \(f5(me.1)), \(f5(me.0))\(near).")
        } else if gps == "denied" {
            notes.append("Location is turned off for Stillhere, so distances and \"nearest\" can't be worked out. If they ask for the nearest place or a distance, tell them to turn it on in Settings > Privacy & Security > Location Services > Stillhere.")
        } else if gps != nil {
            notes.append("The phone's GPS has no fix yet, so distances and \"nearest\" can't be worked out. If they ask for the nearest place or a distance, say the GPS is still finding their position and that being outdoors with a clear view of the sky helps.")
        } else {
            notes.append("The user has not set \"My location\" on the map, so distances and \"nearest\" can't be worked out. If they ask for the nearest place or a distance, tell them to set their location on the Map tab first (the \"Set location\" button).")
        }
        // Pins: nearest first when a location is set. Labels and notes are the user's own words.
        if let me { pins.sort { km(me, (num($0["lng"])!, num($0["lat"])!)) < km(me, (num($1["lng"])!, num($1["lat"])!)) } }
        let shown = Array(pins.prefix(maxPins))
        func pinLabel(_ p: [String: Any]) -> String {
            let l = ((p["label"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return l.isEmpty ? "Untitled pin" : l
        }
        for p in shown {
            let lon = num(p["lng"])!, lat = num(p["lat"])!
            let label = pinLabel(p), kind = pinKindNames[(p["kind"] as? String) ?? ""] ?? "other"
            let a = away(me, lon, lat), place = a.isEmpty ? "at \(f5(lat)), \(f5(lon))" : a
            let note = ((p["note"] as? String) ?? "").replacing(#"\s+"#, with: " ").trimmingCharacters(in: .whitespaces)
            let sub = [pinKindNames[(p["kind"] as? String) ?? ""] ?? "pin", place].filter { !$0.isEmpty }.joined(separator: ", ")
            add("pin", label, sub, lon, lat, "Saved pin \"\(label)\" (type: \(kind)), \(place)." + (note.isEmpty ? "" : " The user's note on it: \"\(note.prefix(300))\""),
                pin: "\(p["id"] ?? "")")
        }
        if pins.count > maxPins { notes.append("The user has \(pins.count) pins; only the \(maxPins) closest are listed.") }
        if pins.isEmpty, found(pinWords, q, ci: true) { notes.append("The user has no saved pins.") }
        // Nearby places of the kinds the question asks about, from the downloaded maps.
        if intent {
            if installed.isEmpty {
                notes.append("No maps are downloaded, so nearby places can't be looked up. The user can download their state in the Map tab (Map regions).")
            } else if let me {
                for (name, pattern, labels) in kinds where found(pattern, q) {
                    let near = maps.nearest(lon: me.0, lat: me.1, labels: labels, limit: 4)
                    if near.isEmpty { notes.append("No \(name) was found within about 100 miles of the user's location on their downloaded maps."); continue }
                    for r in near {
                        let rname = r["name"] as! String, rtown = r["town"] as! String, rlabel = r["label"] as! String
                        let lon = r["lon"] as! Double, lat = r["lat"] as! Double
                        var town = !rtown.isEmpty && rtown != rname ? ", \(rtown)" : ""
                        if let mine = shown.first(where: { km((num($0["lng"])!, num($0["lat"])!), (lon, lat)) < 0.2 }) {
                            town += " (the user's pin \"\(pinLabel(mine))\" is here)"
                        }
                        let a = away(me, lon, lat)
                        add("place", rname, [rlabel, rtown, a].filter { !$0.isEmpty }.joined(separator: ", "), lon, lat, "\(rlabel): \(rname)\(town), \(a).")
                    }
                }
            }
            notes.append("Downloaded state maps: \(installed.isEmpty ? "none" : installed.joined(separator: ", ")). Places outside them are not on the map.")
        }
        if lines.isEmpty && notes.isEmpty { return ([], "") }
        return (items, (lines + notes).joined(separator: "\n"))
    }
}
