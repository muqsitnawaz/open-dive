import Foundation

// Compact text command syntax, one command per line, streamed by the model and
// parsed as each line arrives. Modeled on what the Skydive client parses
// (docs/REVERSE-SKYDIVE-BINARY.md): picture coordinates, not normalized and not
// JSON tool calls. Cheaper to decode and executable before the reply finishes.
//
//   [@FENCE] VERB ARGS
//
//   move X,Y [SPEED]            absolute picture pixels, or +DX,-DY relative
//   click X,Y [right] [xN]
//   drag X1,Y1 X2,Y2 [MS]
//   scroll X,Y DX,DY
//   type "TEXT"
//   key cmd+shift+t
//   press #REF                  AX element ref from odax, no coordinates
//   press ROLE "LABEL"          AX targeted query, then semantic press
//   confirm MS X,Y | confirm.cancel
//   circle CX,CY,R [COLOR]      overlay ink, picture pixels
//   line X1,Y1,X2,Y2 [COLOR]
//   label X,Y : TEXT
//   clear
//   wait MS
//   stop
//
// @FENCE is the frame generation the model looked at. The client rejects a
// command whose fence is older than the current display layout, or older than
// the frame age budget, so stale coordinates never reach the input layer.

struct Point { var x: Double; var y: Double; var relative = false }

enum Command {
    case move(Point, speed: Double?)
    case click(Point, right: Bool, count: Int)
    case drag(Point, Point, ms: Int)
    case scroll(Point, dx: Double, dy: Double)
    case type(String)
    case key(String)
    case pressRef(Int)
    case pressQuery(role: String, label: String)
    case confirm(ms: Int, Point)
    case confirmCancel
    case circle(Point, r: Double, color: String?)
    case line(Point, Point, color: String?)
    case label(Point, String)
    case clear
    case wait(Int)
    case stop

    /// Commands that act on the target app. Overlay, wait, and stop do not.
    var isInput: Bool {
        switch self {
        case .move, .click, .drag, .scroll, .type, .key, .pressRef, .pressQuery, .confirm: return true
        default: return false
        }
    }

    var points: [Point] {
        switch self {
        case let .move(p, _), let .click(p, _, _), let .scroll(p, _, _), let .confirm(_, p), let .circle(p, _, _), let .label(p, _): return [p]
        case let .drag(a, b, _), let .line(a, b, _): return [a, b]
        default: return []
        }
    }
}

struct ParsedLine { let fence: Int?; let command: Command }

/// Test fixtures write `@LATEST`, `@LATEST-N`, or `@LATEST+N` for "the newest frame"
/// and fill in the real generation at replay time.
func expandLatest(_ line: String, generation: Int) -> String {
    guard let r = line.range(of: #"@LATEST([-+]\d+)?"#, options: .regularExpression) else { return line }
    var out = line
    out.replaceSubrange(r, with: "@\(generation + (Int(line[r].dropFirst(7)) ?? 0))")
    return out
}

enum ParseError: Error, CustomStringConvertible {
    case empty, unknownVerb(String), bad(String)
    var description: String {
        switch self {
        case .empty: return "empty line"
        case let .unknownVerb(v): return "unknown verb \(v)"
        case let .bad(m): return m
        }
    }
}

private func num(_ s: Substring) -> Double? { Double(s) }

private func parsePoint(_ s: String) throws -> Point {
    let parts = s.split(separator: ",")
    guard parts.count == 2 else { throw ParseError.bad("expected X,Y, got \(s)") }
    let rel = parts[0].hasPrefix("+") || parts[0].hasPrefix("-")
    guard let x = num(parts[0]), let y = num(parts[1]) else { throw ParseError.bad("bad number in \(s)") }
    return Point(x: x, y: y, relative: rel)
}

private func parseNumbers(_ s: String, _ n: Int) throws -> [Double] {
    let v = s.split(separator: ",").compactMap(num)
    guard v.count == n else { throw ParseError.bad("expected \(n) numbers in \(s)") }
    return v
}

private func quoted(_ s: String) throws -> String {
    guard s.count >= 2, s.first == "\"", s.last == "\"" else { throw ParseError.bad("expected quoted text") }
    return String(s.dropFirst().dropLast())
}

func parseCommand(_ raw: String) throws -> ParsedLine {
    var line = raw.trimmingCharacters(in: .whitespaces)
    guard !line.isEmpty else { throw ParseError.empty }
    var fence: Int?
    if line.hasPrefix("@") {
        let head = line.prefix { $0 != " " }
        guard let f = Int(head.dropFirst()) else { throw ParseError.bad("bad fence \(head)") }
        fence = f
        line = String(line.dropFirst(head.count)).trimmingCharacters(in: .whitespaces)
    }
    let verb = String(line.prefix { $0 != " " })
    let rest = String(line.dropFirst(verb.count)).trimmingCharacters(in: .whitespaces)
    let a = rest.split(separator: " ").map(String.init)
    let cmd: Command
    switch verb {
    case "move":
        guard a.count >= 1 else { throw ParseError.bad("move X,Y [SPEED]") }
        cmd = .move(try parsePoint(a[0]), speed: a.count > 1 ? Double(a[1]) : nil)
    case "click":
        guard a.count >= 1 else { throw ParseError.bad("click X,Y [right] [xN]") }
        let count = a.first { $0.hasPrefix("x") }.flatMap { Int($0.dropFirst()) } ?? 1
        cmd = .click(try parsePoint(a[0]), right: a.contains("right"), count: count)
    case "drag":
        guard a.count >= 2 else { throw ParseError.bad("drag X1,Y1 X2,Y2 [MS]") }
        cmd = .drag(try parsePoint(a[0]), try parsePoint(a[1]), ms: a.count > 2 ? Int(a[2]) ?? 150 : 150)
    case "scroll":
        guard a.count == 2 else { throw ParseError.bad("scroll X,Y DX,DY") }
        let d = try parseNumbers(a[1], 2)
        cmd = .scroll(try parsePoint(a[0]), dx: d[0], dy: d[1])
    case "type":
        cmd = .type(try quoted(rest))
    case "key":
        guard a.count == 1 else { throw ParseError.bad("key CHORD") }
        cmd = .key(a[0])
    case "press":
        if rest.hasPrefix("#"), let ref = Int(rest.dropFirst()) {
            cmd = .pressRef(ref)
        } else if let q = rest.firstIndex(of: "\"") {
            cmd = .pressQuery(role: rest[..<q].trimmingCharacters(in: .whitespaces), label: try quoted(String(rest[q...])))
        } else {
            throw ParseError.bad("press #REF or press ROLE \"LABEL\"")
        }
    case "confirm":
        guard a.count == 2, let ms = Int(a[0]) else { throw ParseError.bad("confirm MS X,Y") }
        cmd = .confirm(ms: ms, try parsePoint(a[1]))
    case "confirm.cancel":
        cmd = .confirmCancel
    case "circle":
        guard a.count >= 1 else { throw ParseError.bad("circle CX,CY,R [COLOR]") }
        let v = try parseNumbers(a[0], 3)
        cmd = .circle(Point(x: v[0], y: v[1]), r: v[2], color: a.count > 1 ? a[1] : nil)
    case "line":
        guard a.count >= 1 else { throw ParseError.bad("line X1,Y1,X2,Y2 [COLOR]") }
        let v = try parseNumbers(a[0], 4)
        cmd = .line(Point(x: v[0], y: v[1]), Point(x: v[2], y: v[3]), color: a.count > 1 ? a[1] : nil)
    case "label":
        guard let colon = rest.range(of: " : ") else { throw ParseError.bad("label X,Y : TEXT") }
        cmd = .label(try parsePoint(String(rest[..<colon.lowerBound])), String(rest[colon.upperBound...]))
    case "clear": cmd = .clear
    case "wait":
        guard let ms = Int(rest) else { throw ParseError.bad("wait MS") }
        cmd = .wait(ms)
    case "stop": cmd = .stop
    default: throw ParseError.unknownVerb(verb)
    }
    return ParsedLine(fence: fence, command: cmd)
}

/// Frame fence: every emitted frame gets a generation number, and a display
/// layout change starts a new layout epoch. Commands carry the generation they
/// were planned against.
final class FrameFence {
    private(set) var generation = 0
    private(set) var layoutEpochStart = 0
    private var frameTimes: [Int: UInt64] = [:]
    var pictureWidth = 0, pictureHeight = 0
    var maxAgeMs = 500.0

    func emit(at t: UInt64, width: Int, height: Int) -> Int {
        generation += 1
        if width != pictureWidth || height != pictureHeight {
            pictureWidth = width; pictureHeight = height
            layoutEpochStart = generation
        }
        frameTimes[generation] = t
        frameTimes.removeValue(forKey: generation - 600)
        return generation
    }

    enum Verdict { case accept(ageMs: Double?), reject(String) }

    func check(_ p: ParsedLine, now: UInt64) -> Verdict {
        for pt in p.command.points where !pt.relative {
            if pt.x < 0 || pt.y < 0 || pt.x >= Double(pictureWidth) || pt.y >= Double(pictureHeight) {
                return .reject("point \(Int(pt.x)),\(Int(pt.y)) outside picture \(pictureWidth)x\(pictureHeight)")
            }
        }
        guard let f = p.fence else {
            return p.command.isInput && !p.command.points.isEmpty ? .reject("coordinate command without @fence") : .accept(ageMs: nil)
        }
        if f > generation { return .reject("fence \(f) is from the future, current \(generation)") }
        if f < layoutEpochStart { return .reject("fence \(f) predates layout change at \(layoutEpochStart)") }
        guard let t = frameTimes[f] else { return .reject("fence \(f) expired") }
        let age = Double(now - t) / 1e6
        if p.command.isInput && age > maxAgeMs { return .reject(String(format: "fence %d is %.0fms old, budget %.0fms", f, age, maxAgeMs)) }
        return .accept(ageMs: age)
    }
}
