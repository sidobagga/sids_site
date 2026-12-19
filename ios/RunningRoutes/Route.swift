import Foundation

struct Point: Codable, Equatable {
    let lat: Double
    let lon: Double
    var ele: Double?

    func distance(to b: Point) -> Double {
        let rad = Double.pi / 180
        let h = pow(sin((b.lat-lat)*rad/2), 2) + cos(lat*rad)*cos(b.lat*rad)*pow(sin((b.lon-lon)*rad/2), 2)
        return 12742017.6 * asin(sqrt(min(1, h)))
    }
}

struct Leg: Codable {
    var points: [Point]
    var snap: Bool
}

struct Route: Codable {
    var name = "My route"
    var start: Point?
    var legs: [Leg] = []
    var handles: [Point] { [start].compactMap { $0 } + legs.compactMap { $0.points.last } }
    var points: [Point] { [start].compactMap { $0 } + legs.flatMap { $0.points.dropFirst() } }

    init() {}
    init(track: [Point], name: String) {
        self.name = name
        start = track.first
        var last = 0, distance = 0.0
        for i in track.indices.dropFirst() {
            distance += track[i-1].distance(to: track[i])
            if distance >= 1609.344 || i == track.count-1 {
                legs.append(Leg(points: Array(track[last...i]), snap: true))
                last = i
                distance = 0
            }
        }
    }
}

struct Stats {
    var distance = 0.0
    var gain: Double?
    var profile: [(Double, Double)] = []

    init(_ points: [Point]) {
        for (i,p) in points.enumerated() {
            if i > 0 { distance += points[i-1].distance(to: p) }
            if let e = p.ele { profile.append((distance,e)) }
        }
        guard profile.count > 1, let first = profile.first, let last = profile.last else { return }
        var samples: [Double] = [], k = 0
        for d in stride(from: first.0, through: last.0, by: 20) {
            while k < profile.count-2 && profile[k+1].0 < d { k += 1 }
            let a = profile[k], b = profile[k+1]
            let t = b.0 > a.0 ? min(1,max(0,(d-a.0)/(b.0-a.0))) : 0
            samples.append(a.1 + t*(b.1-a.1))
        }
        samples.append(last.1)
        var ref: Double?, up = 0.0
        for i in samples.indices {
            let window = samples[max(0,i-1)...min(samples.count-1,i+1)]
            let e = window.reduce(0,+)/Double(window.count)
            if let r = ref, abs(e-r) < 0.5 { continue }
            up += max(0,e-(ref ?? e))
            ref = e
        }
        gain = up
    }
}

enum RouteError: String, LocalizedError {
    case invalid = "Choose a GPX containing a continuous track or route with at least two valid points."
    case split = "This file contains multiple tracks or segments. Import one continuous segment at a time."
    case routing = "Couldn’t route this leg. Try a nearby point or switch to Straight line."
    case large = "Choose a GPX smaller than 25 MB."
    var errorDescription: String? { rawValue }
}

final class GPX: NSObject, XMLParserDelegate {
    var points: [Point] = [], name = ""
    private var stack: [String] = [], value = "", point: Point?, groups = 0
    func read(_ data: Data) throws -> Route {
        guard data.count <= 25_000_000 else { throw RouteError.large }
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = self
        guard parser.parse(), points.count >= 2 else { throw RouteError.invalid }
        guard groups == 1 else { throw RouteError.split }
        return Route(track: points, name: name.isEmpty ? "Imported run" : name)
    }
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String:String]) {
        stack.append(elementName)
        value = ""
        if ["trkseg","rte"].contains(elementName) { groups += 1 }
        if ["trkpt","rtept"].contains(elementName) {
            guard let lat = Double(a["lat"] ?? ""), let lon = Double(a["lon"] ?? ""), abs(lat)<=90, abs(lon)<=180 else { parser.abortParsing(); return }
            point = Point(lat:lat,lon:lon)
        }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { value += string }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        _ = stack.popLast()
        let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if elementName == "name", ["trk","rte","metadata"].contains(stack.last ?? ""), !v.isEmpty { name = v }
        if elementName == "ele", let e = Double(v), e.isFinite { point?.ele = e }
        if ["trkpt","rtept"].contains(elementName), let p = point { points.append(p); point = nil }
    }
    static func export(_ route: Route) -> Data {
        let title = route.name.replacingOccurrences(of:"&",with:"&amp;").replacingOccurrences(of:"<",with:"&lt;").replacingOccurrences(of:">",with:"&gt;")
        let nodes = route.points.map { p in
            let e = p.ele.map { "<ele>\($0)</ele>" } ?? ""
            return "<trkpt lat=\"\(p.lat)\" lon=\"\(p.lon)\">\(e)</trkpt>"
        }.joined(separator:"\n")
        return Data("<gpx version=\"1.1\" creator=\"Running Route Analysis\" xmlns=\"http://www.topografix.com/GPX/1/1\"><trk><name>\(title)</name><trkseg>\(nodes)</trkseg></trk></gpx>".utf8)
    }
}
