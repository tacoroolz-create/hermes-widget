import Foundation

/// The forecast, through Open-Meteo — free, keyless, no account.
///
/// Two requests: a city name becomes a coordinate, the coordinate becomes a
/// temperature. The city is asked for rather than sensed, which is the whole
/// reason this works on a fresh install — Core Location would mean an
/// entitlement and a permission dialog for a question she can answer from a
/// word the user already said out loud. The first *"weather in Portland"*
/// remembers Portland, and every bare *"what's the weather"* after that means
/// there.
enum Weather {

    /// The remembered city, set by asking for a city by name. Empty until then.
    static var city: String {
        get { UserDefaults.standard.string(forKey: "weather.city") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "weather.city") }
    }

    struct Place { let name: String; let latitude: Double; let longitude: Double }

    /// A spoken forecast for `named`, or for the remembered city when that is
    /// empty. nil when the place isn't found or the network is down.
    ///
    /// ponytail: the saved city is geocoded on every ask. It is one small GET
    /// against a free API — cache the coordinate next to the name if it ever
    /// feels slow.
    static func report(for named: String, completion: @escaping (String?) -> Void) {
        let wanted = named.isEmpty ? city : named
        guard !wanted.isEmpty else { return completion(nil) }
        find(wanted) { place in
            guard let place else { return completion(nil) }
            // Only a place that actually resolved is worth remembering, and
            // only one the user named — the bare ask must not overwrite it.
            if !named.isEmpty { city = named }
            forecast(place, completion: completion)
        }
    }

    /// City name → coordinate, through Open-Meteo's geocoding endpoint.
    static func find(_ name: String, completion: @escaping (Place?) -> Void) {
        let enc = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? name
        Net.get("https://geocoding-api.open-meteo.com/v1/search?name=\(enc)&count=1&language=en&format=json",
                parse: parsePlace, completion: completion)
    }

    private static func forecast(_ place: Place, completion: @escaping (String?) -> Void) {
        // Fahrenheit for the places that use it, Celsius everywhere else —
        // the same call the rest of the system makes, so no setting for it.
        let unit = Locale.current.measurementSystem == .us ? "fahrenheit" : "celsius"
        let address = "https://api.open-meteo.com/v1/forecast"
            + "?latitude=\(place.latitude)&longitude=\(place.longitude)"
            + "&current=temperature_2m,apparent_temperature,weather_code"
            + "&daily=temperature_2m_max,temperature_2m_min"
            + "&timezone=auto&forecast_days=1&temperature_unit=\(unit)"
        Net.get(address, parse: { parseReport($0, place: place.name) }, completion: completion)
    }

    // MARK: - Parsing

    static func parsePlace(_ data: Data) -> Place? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              // No match answers 200 with the "results" key simply absent.
              let first = (obj["results"] as? [[String: Any]])?.first,
              let name = first["name"] as? String,
              let lat = first["latitude"] as? Double,
              let lon = first["longitude"] as? Double
        else { return nil }
        return Place(name: name, latitude: lat, longitude: lon)
    }

    /// "Portland: 54 degrees and overcast, feels like 49. High 61, low 48."
    static func parseReport(_ data: Data, place: String) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let current = obj["current"] as? [String: Any],
              let now = current["temperature_2m"] as? Double
        else { return nil }

        var line = "\(place): \(round(now)) degrees"
        if let code = current["weather_code"] as? Int, let sky = skies[code] {
            line += " and \(sky)"
        }
        // Only worth saying when the wind or the damp has moved it somewhere
        // the number doesn't admit to.
        if let feels = current["apparent_temperature"] as? Double, abs(feels - now) >= 3 {
            line += ", feels like \(round(feels))"
        }
        line += "."

        let daily = obj["daily"] as? [String: Any]
        if let high = (daily?["temperature_2m_max"] as? [Double])?.first,
           let low = (daily?["temperature_2m_min"] as? [Double])?.first {
            line += " High \(round(high)), low \(round(low))."
        }
        return line
    }

    private static func round(_ t: Double) -> Int { Int(t.rounded()) }

    /// WMO weather codes, which is what Open-Meteo answers with. Grouped by
    /// what a person would say rather than by the code's own precision —
    /// "slight rain" and "moderate rain" are both rain out loud.
    private static let skies: [Int: String] = [
        0: "clear", 1: "mostly clear", 2: "partly cloudy", 3: "overcast",
        45: "foggy", 48: "freezing fog",
        51: "drizzling", 53: "drizzling", 55: "drizzling heavily",
        56: "freezing drizzle", 57: "freezing drizzle",
        61: "raining lightly", 63: "raining", 65: "raining hard",
        66: "freezing rain", 67: "freezing rain",
        71: "snowing lightly", 73: "snowing", 75: "snowing hard",
        77: "snow grains",
        80: "showers", 81: "showers", 82: "heavy showers",
        85: "snow showers", 86: "heavy snow showers",
        95: "thunderstorms", 96: "thunderstorms with hail", 99: "thunderstorms with hail",
    ]
}
