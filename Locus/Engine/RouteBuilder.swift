import CoreLocation
import Foundation
import MapKit

enum RouteBuilder {
    static func roadRoute(
        from start: CLLocationCoordinate2D,
        to end: CLLocationCoordinate2D,
        mode: TravelMode
    ) async throws -> [CLLocationCoordinate2D] {
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: start))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: end))
        request.transportType = mode.mkTransportType
        request.requestsAlternateRoutes = false

        let directions = MKDirections(request: request)
        let response = try await directions.calculate()
        guard let route = response.routes.first else {
            throw NSError(domain: "Locus", code: 1, userInfo: [NSLocalizedDescriptionKey: "No route found"])
        }
        return sample(polyline: route.polyline, every: 12)
    }

    /// What `smartRoute` ended up doing.
    enum RouteKind {
        case roads              // a normal road route
        case joinedNearestRoad  // an end wasn't routable; joined the nearest road, short walk to/from it
        case straightLine       // no road within ~2 km: straight line
    }

    struct SmartRoute {
        var points: [CLLocationCoordinate2D]
        var kind: RouteKind
    }

    /// Road route that copes with ends that aren't on the road network (inside a campus,
    /// a field, by water): searches outward in rings for the nearest point Apple Maps can
    /// route to, follows the roads, and walks the last short bit straight to the exact spot.
    /// Only goes fully straight if there's no road within about 2 km.
    static func smartRoute(
        from start: CLLocationCoordinate2D,
        to end: CLLocationCoordinate2D,
        mode: TravelMode
    ) async -> SmartRoute {
        if let road = try? await roadRoute(from: start, to: end, mode: mode) {
            return SmartRoute(points: stitch(start, road, end), kind: .roads)
        }
        // 1) Destination off the network: find the nearest routable point around it.
        for radius in snapRadii {
            if let road = await bestRoute(from: [start], to: ring(around: end, radius: radius), mode: mode) {
                return SmartRoute(points: stitch(start, road, end), kind: .joinedNearestRoad)
            }
        }
        // 2) Start off the network.
        for radius in snapRadii {
            if let road = await bestRoute(from: ring(around: start, radius: radius), to: [end], mode: mode) {
                return SmartRoute(points: stitch(start, road, end), kind: .joinedNearestRoad)
            }
        }
        return SmartRoute(points: sample(coordinates: [start, end], every: 10), kind: .straightLine)
    }

    /// Kept small so a search stays well inside Apple's directions rate limit.
    private static let snapRadii: [CLLocationDistance] = [150, 400, 900, 2000]

    private static func ring(around c: CLLocationCoordinate2D, radius: CLLocationDistance) -> [CLLocationCoordinate2D] {
        let count = 6
        let twist = radius.truncatingRemainder(dividingBy: 60)   // stagger rings
        return (0..<count).map { i in
            let bearing = (Double(i) * 360 / Double(count) + twist) * .pi / 180
            let dLat = radius * cos(bearing) / 111_320
            let dLon = radius * sin(bearing) / (111_320 * max(0.2, cos(c.latitude * .pi / 180)))
            return CLLocationCoordinate2D(latitude: c.latitude + dLat, longitude: c.longitude + dLon)
        }
    }

    /// Tries every start × end pair at once and keeps the shortest road route found.
    private static func bestRoute(
        from starts: [CLLocationCoordinate2D],
        to ends: [CLLocationCoordinate2D],
        mode: TravelMode
    ) async -> [CLLocationCoordinate2D]? {
        await withTaskGroup(of: [CLLocationCoordinate2D]?.self) { group in
            for a in starts {
                for b in ends {
                    group.addTask { try? await roadRoute(from: a, to: b, mode: mode) }
                }
            }
            var best: [CLLocationCoordinate2D]?
            var bestLength = CLLocationDistance.greatestFiniteMagnitude
            for await result in group {
                guard let result, result.count > 1 else { continue }
                let length = pathLength(result)
                if length < bestLength {
                    best = result
                    bestLength = length
                }
            }
            return best
        }
    }

    /// Road route plus short straight connectors from the exact start / to the exact end.
    private static func stitch(
        _ start: CLLocationCoordinate2D,
        _ road: [CLLocationCoordinate2D],
        _ end: CLLocationCoordinate2D
    ) -> [CLLocationCoordinate2D] {
        guard let first = road.first, let last = road.last else { return sample(coordinates: [start, end], every: 10) }
        var points: [CLLocationCoordinate2D] = []
        if distance(start, first) > 3 {
            points += sample(coordinates: [start, first], every: 10).dropLast()
        }
        points += road
        if distance(last, end) > 3 {
            points += sample(coordinates: [last, end], every: 10).dropFirst()
        }
        return points
    }

    private static func pathLength(_ path: [CLLocationCoordinate2D]) -> CLLocationDistance {
        zip(path, path.dropFirst()).reduce(0) { $0 + distance($1.0, $1.1) }
    }

    private static func distance(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> CLLocationDistance {
        CLLocation(latitude: a.latitude, longitude: a.longitude)
            .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
    }

    static func sample(polyline: MKPolyline, every meters: CLLocationDistance) -> [CLLocationCoordinate2D] {
        var coords = [CLLocationCoordinate2D](repeating: .init(), count: polyline.pointCount)
        polyline.getCoordinates(&coords, range: NSRange(location: 0, length: polyline.pointCount))
        return sample(coordinates: coords, every: meters)
    }

    static func sample(coordinates: [CLLocationCoordinate2D], every meters: CLLocationDistance) -> [CLLocationCoordinate2D] {
        guard coordinates.count > 1 else { return coordinates }
        var sampled = [coordinates[0]]
        for (a, b) in zip(coordinates, coordinates.dropFirst()) {
            let dist = CLLocation(latitude: a.latitude, longitude: a.longitude)
                .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
            let steps = max(1, Int(ceil(dist / meters)))
            for i in 1...steps {
                let t = Double(i) / Double(steps)
                sampled.append(CLLocationCoordinate2D(
                    latitude: a.latitude + (b.latitude - a.latitude) * t,
                    longitude: a.longitude + (b.longitude - a.longitude) * t
                ))
            }
        }
        return sampled
    }
}

enum GPXCodec {
    static func parse(_ url: URL) throws -> [CLLocationCoordinate2D] {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let text = String(decoding: data, as: UTF8.self)
        var coords: [CLLocationCoordinate2D] = []
        let pattern = #"lat="([^"]+)"[^>]*lon="([^"]+)""#
        let regex = try NSRegularExpression(pattern: pattern)
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        regex.enumerateMatches(in: text, range: range) { match, _, _ in
            guard let match,
                  let latR = Range(match.range(at: 1), in: text),
                  let lonR = Range(match.range(at: 2), in: text),
                  let lat = Double(text[latR]),
                  let lon = Double(text[lonR]) else { return }
            coords.append(CLLocationCoordinate2D(latitude: lat, longitude: lon))
        }
        // Also support lon before lat
        if coords.isEmpty {
            let alt = #"lon="([^"]+)"[^>]*lat="([^"]+)""#
            let altRegex = try NSRegularExpression(pattern: alt)
            altRegex.enumerateMatches(in: text, range: range) { match, _, _ in
                guard let match,
                      let lonR = Range(match.range(at: 1), in: text),
                      let latR = Range(match.range(at: 2), in: text),
                      let lon = Double(text[lonR]),
                      let lat = Double(text[latR]) else { return }
                coords.append(CLLocationCoordinate2D(latitude: lat, longitude: lon))
            }
        }
        guard !coords.isEmpty else {
            throw NSError(domain: "Locus", code: 2, userInfo: [NSLocalizedDescriptionKey: "No track points found in GPX"])
        }
        return coords
    }

    static func export(_ coordinates: [CLLocationCoordinate2D], name: String = "Waypoint Route") -> String {
        var body = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="Waypoint" xmlns="http://www.topografix.com/GPX/1/1">
          <trk>
            <name>\(name)</name>
            <trkseg>

        """
        for c in coordinates {
            body += String(format: "      <trkpt lat=\"%.6f\" lon=\"%.6f\"></trkpt>\n", c.latitude, c.longitude)
        }
        body += """
            </trkseg>
          </trk>
        </gpx>
        """
        return body
    }
}
