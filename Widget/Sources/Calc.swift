import Foundation

/// The questions she can answer without asking anyone — arithmetic, unit
/// conversion, and the time somewhere else.
///
/// Nothing here touches the network or a model. That is the point: three of
/// the most common things said to a talking computer are a sum, a conversion
/// and a clock, and routing those through a language model is slower, less
/// reliable and, for the sum, occasionally wrong.
///
/// Every function is pure and returns nil for anything that isn't its
/// question, so an unmatched phrase falls through to the AI untouched.
enum Calc {

    /// The spoken answer, or nil when this isn't one of the three.
    static func answer(for s: String) -> String? {
        clock(s) ?? convert(s) ?? arithmetic(s)
    }

    // MARK: - Clock and calendar

    private static func clock(_ s: String) -> String? {
        if dateAsks.contains(s) {
            let f = DateFormatter()
            f.dateFormat = "EEEE, MMMM d"
            return "It's \(f.string(from: Date()))."
        }
        for prefix in ["what time is it", "what's the time", "what is the time", "time"]
        where s.hasPrefix(prefix) {
            let tail = String(s.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            if tail.isEmpty { return "It's \(hours(TimeZone.current))." }
            // "…in tokyo" is the only continuation that means anything here;
            // "time flies" and the rest belong to the AI.
            guard tail.hasPrefix("in "), let place = zone(for: String(tail.dropFirst(3)))
            else { return nil }
            return "It's \(hours(place.zone)) in \(place.name)."
        }
        return nil
    }

    private static let dateAsks: Set<String> = [
        "what's the date", "what is the date", "what's today's date",
        "what is today's date", "what's the date today", "what day is it",
        "what day is it today", "what's today",
    ]

    /// A place name → its time zone, matched against the identifiers the
    /// system already ships ("Asia/Tokyo" → "tokyo"). No table to maintain:
    /// if the zone database knows the place, so does she. Hands back the
    /// zone's own spelling of the name, so "new york" is spoken back as New
    /// York rather than as typed.
    static func zone(for place: String) -> (name: String, zone: TimeZone)? {
        let wanted = place
            .trimmingCharacters(in: CharacterSet(charactersIn: " .,!?;:'\""))
            .replacingOccurrences(of: " ", with: "_")
            .lowercased()
        guard !wanted.isEmpty else { return nil }
        if wanted == "utc" || wanted == "gmt" {
            return TimeZone(identifier: "UTC").map { ("U.T.C.", $0) }
        }
        for id in TimeZone.knownTimeZoneIdentifiers {
            guard let last = id.split(separator: "/").last, last.lowercased() == wanted,
                  let zone = TimeZone(identifier: id) else { continue }
            return (last.replacingOccurrences(of: "_", with: " "), zone)
        }
        return nil
    }

    private static func hours(_ zone: TimeZone) -> String {
        let f = DateFormatter()
        f.timeStyle = .short
        f.dateStyle = .none
        f.timeZone = zone
        return f.string(from: Date())
    }

    // MARK: - Unit conversion

    static func convert(_ s: String) -> String? {
        var body = s
        for prefix in ["convert ", "what's ", "what is ", "how much is "] where body.hasPrefix(prefix) {
            body = String(body.dropFirst(prefix.count))
            break
        }

        let amountSide: String, unitSide: String
        if body.hasPrefix("how many ") {
            // "how many kilometers in five miles" — the wanted unit leads.
            let tail = String(body.dropFirst("how many ".count))
            guard let r = split(tail) else { return nil }
            unitSide = String(tail[tail.startIndex..<r.lowerBound])
            amountSide = String(tail[r.upperBound...])
        } else {
            // "5 miles in kilometers"
            guard let r = split(body) else { return nil }
            amountSide = String(body[body.startIndex..<r.lowerBound])
            unitSide = String(body[r.upperBound...])
        }

        let parts = amountSide.trimmingCharacters(in: .whitespaces)
            .split(separator: " ", maxSplits: 1).map(String.init)
        guard parts.count == 2, let value = Double(parts[0]),
              let from = unit(parts[1]), let to = unit(unitSide),
              // Measurement will happily "convert" a mass into a distance and
              // answer nonsense; only a same-dimension pair is a question.
              type(of: from) == type(of: to)
        else { return nil }

        let started = Measurement(value: value, unit: from)
        return "\(say(started)) is \(say(started.converted(to: to)))."
    }

    /// Where the two halves of a conversion meet.
    private static func split(_ s: String) -> Range<String.Index>? {
        for word in [" to ", " into ", " in ", " is ", " are ", " equals "] {
            if let r = s.range(of: word, options: .backwards) { return r }
        }
        return nil
    }

    /// A spoken unit name, abbreviation or plural → the unit itself. Plurals
    /// are handled by dropping a trailing "s" on a miss, so only the irregular
    /// ones ("feet", "inches") need their own row.
    private static func unit(_ raw: String) -> Dimension? {
        let key = raw.trimmingCharacters(in: CharacterSet(charactersIn: " .,!?;:'\""))
            .lowercased()
        return units[key] ?? units[String(key.dropLast())]
    }

    /// One table per dimension, merged into one lookup — a `[String: Dimension]`
    /// written directly would need every value spelled out in full, since the
    /// leading dot resolves against the declared type and `Dimension` itself
    /// has no units.
    private static let units: [String: Dimension] = {
        let length: [String: UnitLength] = [
            "mm": .millimeters, "millimeter": .millimeters, "millimetre": .millimeters,
            "cm": .centimeters, "centimeter": .centimeters, "centimetre": .centimeters,
            "m": .meters, "meter": .meters, "metre": .meters,
            "km": .kilometers, "kilometer": .kilometers, "kilometre": .kilometers,
            "inch": .inches, "inches": .inches,
            "foot": .feet, "feet": .feet, "ft": .feet,
            "yard": .yards, "mile": .miles, "mi": .miles,
        ]
        let mass: [String: UnitMass] = [
            "mg": .milligrams, "milligram": .milligrams,
            "g": .grams, "gram": .grams,
            "kg": .kilograms, "kilogram": .kilograms, "kilo": .kilograms,
            "oz": .ounces, "ounce": .ounces,
            "lb": .pounds, "lbs": .pounds, "pound": .pounds,
            "stone": .stones, "tonne": .metricTons, "ton": .shortTons,
        ]
        let temperature: [String: UnitTemperature] = [
            "c": .celsius, "celsius": .celsius, "centigrade": .celsius,
            "f": .fahrenheit, "fahrenheit": .fahrenheit,
            "k": .kelvin, "kelvin": .kelvin,
        ]
        let volume: [String: UnitVolume] = [
            "ml": .milliliters, "milliliter": .milliliters, "millilitre": .milliliters,
            "l": .liters, "liter": .liters, "litre": .liters,
            "cup": .cups, "pint": .pints, "quart": .quarts,
            "gal": .gallons, "gallon": .gallons,
            "tsp": .teaspoons, "teaspoon": .teaspoons,
            "tbsp": .tablespoons, "tablespoon": .tablespoons,
            "fluid ounce": .fluidOunces, "fl oz": .fluidOunces,
        ]
        let speed: [String: UnitSpeed] = [
            "mph": .milesPerHour, "kph": .kilometersPerHour,
            "km/h": .kilometersPerHour, "knot": .knots,
        ]
        var all: [String: Dimension] = [:]
        for table in [length as [String: Dimension], mass, temperature, volume, speed] {
            all.merge(table) { a, _ in a }
        }
        return all
    }()

    private static func say(_ m: Measurement<Dimension>) -> String {
        let f = MeasurementFormatter()
        // Without this the formatter re-localizes to whichever unit it thinks
        // the locale prefers, quietly undoing the conversion just asked for.
        f.unitOptions = .providedUnit
        f.unitStyle = .long
        f.numberFormatter.maximumFractionDigits = 2
        return f.string(from: m)
    }

    // MARK: - Arithmetic

    static func arithmetic(_ s: String) -> String? {
        var body = s
        for prefix in ["what's ", "what is ", "whats ", "calculate ", "compute ",
                       "how much is ", "what does "] where body.hasPrefix(prefix) {
            body = String(body.dropFirst(prefix.count))
            break
        }
        body = body.replacingOccurrences(of: " equal", with: "")

        // "18 percent of 340" — said far more often than it is written, and it
        // is the one shape that would otherwise need parentheses.
        if let r = body.range(of: " of ") {
            let left = body[body.startIndex..<r.lowerBound]
            let right = String(body[r.upperBound...])
            for suffix in [" percent", "%"] where left.hasSuffix(suffix) {
                guard let pct = Double(left.dropLast(suffix.count).trimmingCharacters(in: .whitespaces)),
                      let base = Double(right.trimmingCharacters(in: .whitespaces))
                else { return nil }
                return "That's \(say(base * pct / 100))."
            }
        }

        var expr = body
        for (word, symbol) in operators {
            expr = expr.replacingOccurrences(of: word, with: symbol)
        }
        expr = expr.replacingOccurrences(of: " ", with: "")

        // NSExpression raises an Objective-C exception on a malformed format
        // string, and an ObjC exception is not a Swift error — it cannot be
        // caught, it takes the app down. So nothing reaches it but a grammar
        // this strict: number, operator, number, no parentheses, no functions.
        guard expr.range(of: "^[0-9.]+([+\\-*/][0-9.]+)+$", options: .regularExpression) != nil
        else { return nil }
        // Whole numbers would divide as integers — "10/4" is 2, not 2.5 — so
        // every integer token gets a decimal point before it goes in.
        let decimals = expr.replacingOccurrences(of: "(?<![0-9.])([0-9]+)(?![0-9.])",
                                                 with: "$1.0", options: .regularExpression)
        guard let value = NSExpression(format: decimals)
                .expressionValue(with: nil, context: nil) as? NSNumber,
              value.doubleValue.isFinite
        else { return nil }
        return "That's \(say(value.doubleValue))."
    }

    private static let operators = [
        " plus ": "+", " minus ": "-", " times ": "*", " multiplied by ": "*",
        " divided by ": "/", " over ": "/", " x ": "*",
    ]

    /// Two decimal places at most, and none at all on a whole number — "that's
    /// 4" rather than "that's 4.0".
    private static func say(_ v: Double) -> String {
        let rounded = (v * 100).rounded() / 100
        return rounded == rounded.rounded()
            ? String(Int(rounded))
            : String(format: "%g", rounded)
    }
}
