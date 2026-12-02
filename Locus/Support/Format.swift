import CoreLocation
import Foundation

enum Format {
    static func distance(_ meters: CLLocationDistance) -> String {
        meters >= 1000 ? String(format: "%.1f km", meters / 1000) : String(format: "%.0f m", meters)
    }

    static func duration(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds > 0 else { return "—" }
        let minutes = Int((seconds / 60).rounded())
        if minutes < 1 { return "< 1 min" }
        if minutes < 60 { return "\(minutes) min" }
        return "\(minutes / 60) h \(minutes % 60) min"
    }

    static func coordinate(_ c: CLLocationCoordinate2D) -> String {
        String(format: "%.5f, %.5f", c.latitude, c.longitude)
    }

    /// Accepts "17.385, 78.4867", "17.385 78.4867" or "17.385;78.4867".
    static func parseCoordinate(_ text: String) -> CLLocationCoordinate2D? {
        let parts = text
            .split(whereSeparator: { $0 == "," || $0 == " " || $0 == ";" })
            .map(String.init)
        guard parts.count == 2,
              let lat = Double(parts[0]),
              let lon = Double(parts[1]),
              (-90.0...90.0).contains(lat),
              (-180.0...180.0).contains(lon) else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    static func address(_ p: CLPlacemark) -> String? {
        var parts: [String] = []
        if let name = p.name { parts.append(name) }
        if let locality = p.locality, !parts.contains(locality) { parts.append(locality) }
        if parts.count < 2, let country = p.country { parts.append(country) }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}
