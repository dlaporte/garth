import Foundation

/// Exact arithmetic, unit conversion and date maths for the model, which is unreliable at all three on its own.
enum Calc {
    struct Failure: Error, CustomStringConvertible { let description: String }

    // MARK: arithmetic

    static func evaluate(_ text: String) throws -> Double {
        var s = text.lowercased()
        for (a, b) in [("×", "*"), ("÷", "/"), ("−", "-"), ("–", "-"), ("**", "^"), ("% of", "/100*"), (" mod ", " m "), ("$", ""), ("=", "")] {
            s = s.replacingOccurrences(of: a, with: b)
        }
        s = dropGroupingCommas(s)
        s = s.replacingOccurrences(of: "(?<=[\\d)])\\s*x\\s*(?=[\\d(])", with: "*", options: .regularExpression)
        var p = Parser(chars: Array(s))
        let v = try p.expression()
        p.skip()
        guard p.i == p.chars.count else { throw Failure(description: "unexpected '\(String(p.chars[p.i...]).prefix(12))'") }
        guard v.isFinite else { throw Failure(description: "the result is not a finite number") }
        return v
    }

    /// "2,340" -> "2340", but not inside a function call, where a comma separates arguments: max(3,250) stays as it is.
    static func dropGroupingCommas(_ s: String) -> String {
        let c = Array(s)
        var out = "", calls: [Bool] = []            // for each open parenthesis: does it belong to a function call?
        for i in c.indices {
            switch c[i] {
            case "(": calls.append(c[..<i].last(where: { $0 != " " })?.isLetter ?? false)
            case ")": _ = calls.popLast()
            case "," where calls.last != true:
                let next = c[(i + 1)...].prefix(4)       // a digit before, exactly three digits after
                if i > 0, c[i - 1].isNumber, next.count >= 3, next.prefix(3).allSatisfy(\.isNumber), !(next.count == 4 && next.last!.isNumber) { continue }
            default: break
            }
            out.append(c[i])
        }
        return out
    }

    static func format(_ v: Double) -> String {
        if v == v.rounded(), abs(v) < 1e15 { return String(format: "%.0f", v) }
        var s = String(format: "%.10g", v)
        if s.contains("e-"), abs(v) >= 1e-12 { s = String(format: "%.15f", v) }      // 0.000001, not 1e-06
        if s.contains("."), !s.contains("e") { while s.hasSuffix("0") { s.removeLast() } }
        return s
    }

    private struct Parser {
        let chars: [Character]
        var i = 0
        mutating func skip() { while i < chars.count, chars[i] == " " { i += 1 } }
        mutating func eat(_ c: Character) -> Bool { skip(); if i < chars.count, chars[i] == c { i += 1; return true }; return false }

        mutating func expression() throws -> Double {
            var v = try term()
            while true {
                if eat("+") { v += try term() } else if eat("-") { v -= try term() } else { return v }
            }
        }
        mutating func term() throws -> Double {
            var v = try unary()
            while true {
                if eat("*") { v *= try unary() }
                else if eat("/") { let d = try unary(); guard d != 0 else { throw Failure(description: "division by zero") }; v /= d }
                else if eat("m") { let d = try unary(); guard d != 0 else { throw Failure(description: "division by zero") }; v = v.truncatingRemainder(dividingBy: d) }
                else { return v }
            }
        }
        /// A sign binds looser than a power, so -3^2 is -9.
        mutating func unary() throws -> Double {
            if eat("-") { return -(try unary()) }
            if eat("+") { return try unary() }
            return try power()
        }
        mutating func power() throws -> Double {
            var v = try atom()
            while eat("%") { v /= 100 }
            while eat("!") { guard v >= 0, v == v.rounded(), v <= 170 else { throw Failure(description: "factorial needs a whole number from 0 to 170") }; v = (1...max(1, Int(v))).reduce(1.0) { $0 * Double($1) } }
            return eat("^") ? pow(v, try unary()) : v
        }
        mutating func atom() throws -> Double {
            skip()
            guard i < chars.count else { throw Failure(description: "the expression ends early") }
            if eat("(") { let v = try expression(); guard eat(")") else { throw Failure(description: "missing )") }; return v }
            if chars[i].isNumber || chars[i] == "." {
                let start = i
                while i < chars.count, chars[i].isNumber || chars[i] == "." { i += 1 }
                if i < chars.count, chars[i] == "e", i + 1 < chars.count, chars[i + 1].isNumber || chars[i + 1] == "-" {
                    i += 2; while i < chars.count, chars[i].isNumber { i += 1 }
                }
                guard let v = Double(String(chars[start..<i])) else { throw Failure(description: "bad number") }
                return v
            }
            let start = i
            while i < chars.count, chars[i].isLetter { i += 1 }
            let name = String(chars[start..<i])
            switch name {
            case "pi": return .pi
            case "e": return M_E
            case "": throw Failure(description: "unexpected '\(chars[i])'")
            default: break
            }
            guard eat("(") else { throw Failure(description: "unknown name '\(name)'") }
            var args = [try expression()]
            while eat(",") { args.append(try expression()) }
            guard eat(")") else { throw Failure(description: "missing )") }
            let x = args[0]
            switch name {
            case "sqrt": return sqrt(x)
            case "abs": return abs(x)
            case "round": return args.count > 1 ? (x * pow(10, args[1])).rounded() / pow(10, args[1]) : x.rounded()
            case "floor": return floor(x)
            case "ceil": return ceil(x)
            case "ln": return log(x)
            case "log": return args.count > 1 ? log(x) / log(args[1]) : log10(x)
            case "exp": return exp(x)
            case "sin": return sin(x)
            case "cos": return cos(x)
            case "tan": return tan(x)
            case "min": return args.min()!
            case "max": return args.max()!
            case "pow": guard args.count > 1 else { throw Failure(description: "pow needs two values") }; return pow(x, args[1])
            default: throw Failure(description: "unknown function '\(name)'")
            }
        }
    }

    // MARK: units

    private static let units: [(names: [String], unit: Dimension)] = [
        (["m", "meter", "meters", "metre", "metres"], UnitLength.meters), (["km", "kilometer", "kilometers", "kilometre", "kilometres"], UnitLength.kilometers),
        (["cm", "centimeter", "centimeters"], UnitLength.centimeters), (["mm", "millimeter", "millimeters"], UnitLength.millimeters),
        (["mi", "mile", "miles"], UnitLength.miles), (["ft", "foot", "feet"], UnitLength.feet), (["in", "inch", "inches"], UnitLength.inches),
        (["yd", "yard", "yards"], UnitLength.yards), (["nmi", "nautical mile", "nautical miles"], UnitLength.nauticalMiles),
        (["kg", "kilogram", "kilograms", "kilo", "kilos"], UnitMass.kilograms), (["g", "gram", "grams"], UnitMass.grams),
        (["lb", "lbs", "pound", "pounds"], UnitMass.pounds), (["oz", "ounce", "ounces"], UnitMass.ounces), (["st", "stone", "stones"], UnitMass.stones),
        (["c", "°c", "celsius", "centigrade"], UnitTemperature.celsius), (["f", "°f", "fahrenheit"], UnitTemperature.fahrenheit), (["k", "kelvin"], UnitTemperature.kelvin),
        (["l", "liter", "liters", "litre", "litres"], UnitVolume.liters), (["ml", "milliliter", "milliliters"], UnitVolume.milliliters),
        (["gal", "gallon", "gallons"], UnitVolume.gallons), (["qt", "quart", "quarts"], UnitVolume.quarts), (["pt", "pint", "pints"], UnitVolume.pints),
        (["cup", "cups"], UnitVolume.cups), (["fl oz", "floz", "fluid ounce", "fluid ounces"], UnitVolume.fluidOunces),
        (["tbsp", "tablespoon", "tablespoons"], UnitVolume.tablespoons), (["tsp", "teaspoon", "teaspoons"], UnitVolume.teaspoons),
        (["mph", "miles per hour"], UnitSpeed.milesPerHour), (["kph", "km/h", "kmh", "kilometers per hour"], UnitSpeed.kilometersPerHour),
        (["m/s", "meters per second"], UnitSpeed.metersPerSecond), (["knot", "knots", "kn"], UnitSpeed.knots),
        (["sq ft", "sqft", "square feet", "ft2"], UnitArea.squareFeet), (["sq m", "sqm", "square meters", "m2"], UnitArea.squareMeters),
        (["acre", "acres"], UnitArea.acres), (["hectare", "hectares", "ha"], UnitArea.hectares),
        (["s", "sec", "second", "seconds"], UnitDuration.seconds), (["min", "minute", "minutes"], UnitDuration.minutes), (["h", "hr", "hour", "hours"], UnitDuration.hours),
        (["kb", "kilobyte", "kilobytes"], UnitInformationStorage.kilobytes), (["mb", "megabyte", "megabytes"], UnitInformationStorage.megabytes),
        (["gb", "gigabyte", "gigabytes"], UnitInformationStorage.gigabytes), (["tb", "terabyte", "terabytes"], UnitInformationStorage.terabytes),
        (["kcal", "calorie", "calories", "cal"], UnitEnergy.kilocalories), (["kj", "kilojoule", "kilojoules"], UnitEnergy.kilojoules),
        (["kwh", "kilowatt hour", "kilowatt hours"], UnitEnergy.kilowattHours),
    ]

    private static func unit(_ name: String) -> Dimension? {
        let n = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return units.first { $0.names.contains(n) }?.unit
    }

    static func convert(value: String, from: String, to: String) throws -> String {
        let v = try evaluate(value)
        guard let a = unit(from) else { throw Failure(description: "unknown unit '\(from)'") }
        guard let b = unit(to) else { throw Failure(description: "unknown unit '\(to)'") }
        guard type(of: a) == type(of: b) else { throw Failure(description: "'\(from)' and '\(to)' measure different things") }
        let base = a.converter.baseUnitValue(fromValue: v)
        let out = b.converter.value(fromBaseUnitValue: base)
        return "\(format(v)) \(from) = \(format(out)) \(to)"
    }

    // MARK: dates

    static func day(_ s: String?) -> Date? {
        guard let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        if ["today", "now"].contains(s.lowercased()) { return Calendar.current.startOfDay(for: Date()) }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = .current
        for fmt in ["yyyy-MM-dd", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd'T'HH:mm:ss", "MMMM d, yyyy", "MMM d, yyyy", "M/d/yyyy"] {
            f.dateFormat = fmt
            if let d = f.date(from: s) { return Calendar.current.startOfDay(for: d) }
        }
        return nil
    }

    static func dateMath(start: String?, end: String?, addDays: String?, today: Date = Date()) throws -> String {
        let cal = Calendar.current
        let f = DateFormatter(); f.dateFormat = "EEEE, MMMM d, yyyy"
        let from: Date
        if let s = start, !s.isEmpty { guard let d = day(s) else { throw Failure(description: "could not read the start date '\(s)'") }; from = d }
        else { from = cal.startOfDay(for: today) }
        if let a = addDays, !a.isEmpty {
            guard let n = Int(a), let d = cal.date(byAdding: .day, value: n, to: from) else { throw Failure(description: "add_days must be a whole number") }
            return "\(abs(n)) days \(n < 0 ? "before" : "after") \(f.string(from: from)) is \(f.string(from: d))."
        }
        guard let e = end, !e.isEmpty else { throw Failure(description: "give either end or add_days") }
        guard let to = day(e) else { throw Failure(description: "could not read the end date '\(e)'") }
        let n = cal.dateComponents([.day], from: from, to: to).day ?? 0
        let c = cal.dateComponents([.year, .month, .day], from: min(from, to), to: max(from, to))
        return "From \(f.string(from: from)) to \(f.string(from: to)) is \(n) days (\(abs(n) / 7) weeks and \(abs(n) % 7) days; \(c.year ?? 0) years, \(c.month ?? 0) months, \(c.day ?? 0) days)."
    }
}
