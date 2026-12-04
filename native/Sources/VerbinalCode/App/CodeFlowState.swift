// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation

/// A guided walk through how the code works (CF-03/04): numbered steps, each naming what to look at, what moves
/// between whom, and where to read the code. Shown inside a temporary view (`ViewLens`), so following it never
/// changes the person's saved layout. Codable as the shape `present_code_flow` takes and a saved flow is stored in.
/// A JSON value, as a tool's arguments arrive (C8: a flow carries tool calls). `any` gives it back as Foundation
/// values, the way JSONSerialization would — numbers as NSNumber, so a tool reading Int or Double reads it alike.
enum JSONValue: Codable, Equatable, Sendable {
    case string(String), number(Double), bool(Bool), array([JSONValue]), object([String: JSONValue]), null

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .number(let n): try c.encode(n)
        case .bool(let b): try c.encode(b)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        case .null: try c.encodeNil()
        }
    }
    var any: Any {
        switch self {
        case .string(let s): return s
        case .number(let n): return NSNumber(value: n)
        case .bool(let b): return b
        case .array(let a): return a.map(\.any)
        case .object(let o): return o.mapValues(\.any)
        case .null: return NSNull()
        }
    }
}

struct CodeFlowSpec: Codable, Equatable, Sendable {
    /// One tool call a flow makes — the same {tool, args} as a step of `apply_changes` (C8).
    struct Change: Codable, Equatable, Sendable {
        var tool: String
        var args: [String: JSONValue]?
    }
    struct LensSlab: Codable, Equatable, Sendable {
        var name: String
        var under: FolderList?         // one folder or several (QA3-07)
        var query: String?
        var color: String?
        var shape: String?
    }
    struct Lens: Codable, Equatable, Sendable {
        var viewMode: String?          // "file" | "function"
        var links: String?             // "flowOnly" hides the board's links so the flow's own read alone
        var slabs: [LensSlab]?
        var gitGlow: Bool?             // show what is changing in git (e.g. "what my branch touches") — Exit restores the person's setting
        var spotlight: Bool?           // false: don't fade what a step is not about (on by default)
        var slabsOnly: Bool?           // true: only the slabs on the board while the view is up (Exit restores)
        var changes: [Change]?         // C8: any layout tool calls, applied in the view (place, tag, rules…)
    }
    struct Hop: Codable, Equatable, Sendable {
        var from: String
        var to: String
        var label: String?             // what travels, e.g. "SyntaxTree"
        var color: String?             // #RRGGBB
    }
    struct OpenCode: Codable, Equatable, Sendable {
        var path: String
        var line: Int?
    }
    struct Step: Codable, Equatable, Sendable {
        var title: String
        var caption: String?
        var focus: String?             // a node to frame: file:/fn:/dir:/slab:<name>/base:<dir>
        var highlight: [String]?
        var openCode: OpenCode?
        var flow: [Hop]?
        var changes: [Change]?         // C8: this step's own changes — on top of every step before it, so ◀ goes back exactly
        var camera: StepCamera?        // C1: where this step is seen from; omitted, the direction the walk-through opened with
    }
    /// A step's view direction in degrees, as `camera_orbit` takes them: azimuth round the vertical, elevation above
    /// the ground.
    struct StepCamera: Codable, Equatable, Sendable {
        var azimuth: Double
        var elevation: Double
    }
    var title: String
    var lens: Lens?
    var steps: [Step]
}

/// The walk-through as it is being shown: the spec and which step is up.
struct CodeFlowState: Equatable {
    var spec: CodeFlowSpec
    var index: Int = 0
    var playing = false
    /// The files the step on screen is about — what the board keeps lit while the rest fades (B3); nil = no spotlight.
    var spotlight: Set<String>?
    /// The work as the flow's view began, before any step's changes (C8): each step is shown from here.
    var base: AuthoredState?
    /// Where the walk-through was first seen from (C1): a step with no camera of its own is seen from here, so it
    /// looks the same however it is reached (QA3-05: step 1 kept step 6's angle when you came back to it).
    var direction: StepView.Direction?
    /// The step's camera waits for the board it shows (X-4: framed at once, step 1 aimed at the board as it was
    /// before the view's changes were built — 30 units from its subject).
    var frameWhenBuilt = false
    /// What the step on screen is seen from, and how much of it the camera sees from there (C2).
    var view: View?

    struct View: Equatable {
        var direction: StepView.Direction
        var report: StepView.Report
        var own: Bool   // the step's own camera: kept as the author set it, only reported on
    }

    var step: CodeFlowSpec.Step? { spec.steps.indices.contains(index) ? spec.steps[index] : nil }
    var canGoBack: Bool { index > 0 }
    var canGoOn: Bool { index + 1 < spec.steps.count }
}

// MARK: - checking a flow before it shows (A5)

/// A flow says what it means or is refused whole (Pragmatic: crash early; NN/g #9: say what is wrong and how to fix it).
/// Plain `Codable` DROPS keys it doesn't know, so `links: "flowonly"` or a field from a newer build did nothing and the
/// tool still said "showing". The valid keys come from the model itself (`fullSample`, every field filled): one list.
extension CodeFlowSpec {
    static let links = ["flowOnly", "all"], viewModes = ["file", "function"]

    /// Every field set — the source of the keys a flow may use, level by level. (`CodeFlowSpecCheckTests` keeps it full.)
    static let fullSample = CodeFlowSpec(
        title: "t",
        lens: Lens(viewMode: "file", links: "all", slabs: [LensSlab(name: "n", under: FolderList(["u"]), query: "q", color: "#000000", shape: "rect")], gitGlow: true,
                   spotlight: true, slabsOnly: true, changes: [Change(tool: "t", args: ["k": .null])]),
        steps: [Step(title: "s", caption: "c", focus: "f", highlight: ["h"], openCode: OpenCode(path: "p", line: 1),
                     flow: [Hop(from: "a", to: "b", label: "l", color: "#000000")], changes: [Change(tool: "t", args: ["k": .null])],
                     camera: StepCamera(azimuth: 0, elevation: 30))])

    /// Names a person or an assistant might reach for, and the key that does it.
    static let didYouMean = ["hideUnmatched": "slabsOnly", "highlights": "highlight", "hops": "flow", "code": "openCode",
                             "focusOn": "focus", "linkMode": "links", "mode": "viewMode"]

    /// What is wrong with `json` as a flow, every problem at once; empty when it is fine.
    static func problems(in json: [String: Any]) -> [String] {
        let spec: CodeFlowSpec
        do {
            spec = try JSONDecoder().decode(CodeFlowSpec.self, from: JSONSerialization.data(withJSONObject: json))
        } catch let DecodingError.keyNotFound(key, ctx) {
            return ["missing `\(Self.path(ctx.codingPath + [key]))`"]
        } catch let DecodingError.typeMismatch(type, ctx) {
            return ["`\(Self.path(ctx.codingPath))` should be \(type)"]
        } catch {
            return ["not a code flow: \(error.localizedDescription)"]
        }
        var out: [String] = []
        // Unknown keys: what the input has that the model, encoded back, does not.
        let known = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(Self.fullSample))) as? [String: Any] ?? [:]
        Self.unknownKeys(json, known: known, at: "", into: &out)
        // Values the type can't check.
        if let l = spec.lens {
            if let v = l.links, !links.contains(v) { out.append("lens.links is “\(v)” — use \(links.joined(separator: " or "))") }
            if let v = l.viewMode, !viewModes.contains(v) { out.append("lens.viewMode is “\(v)” — use \(viewModes.joined(separator: " or "))") }
            for (i, s) in (l.slabs ?? []).enumerated() {
                if let v = s.shape, PlateShape(rawValue: v) == nil {
                    out.append("lens.slabs[\(i)].shape is “\(v)” — use \(PlateShape.allCases.map(\.rawValue).joined(separator: ", "))")
                }
                if let c = s.color, !Self.isHex(c) { out.append("lens.slabs[\(i)].color is “\(c)” — use #RRGGBB") }
            }
        }
        for (i, s) in spec.steps.enumerated() {
            if let line = s.openCode?.line, line < 1 { out.append("steps[\(i)].openCode.line is \(line) — lines start at 1") }
            if let c = s.camera {
                if !(StepCamera.elevations ~= c.elevation) {
                    out.append("steps[\(i)].camera.elevation is \(c.elevation) — degrees above the ground, \(Int(StepCamera.elevations.lowerBound))…\(Int(StepCamera.elevations.upperBound))")
                }
                if !c.azimuth.isFinite { out.append("steps[\(i)].camera.azimuth is not a number") }
            }
            for (j, h) in (s.flow ?? []).enumerated() where h.color.map(Self.isHex) == false {
                out.append("steps[\(i)].flow[\(j)].color is “\(h.color ?? "")” — use #RRGGBB")
            }
        }
        return out
    }

    static func isHex(_ s: String) -> Bool { s.count == 7 && s.hasPrefix("#") && BoardLayout.parseHexColor(s) != nil }

    private static func unknownKeys(_ value: Any, known: Any, at path: String, into out: inout [String]) {
        if let obj = value as? [String: Any], let k = known as? [String: Any] {
            for key in obj.keys.sorted() {
                if key == "args", path.hasSuffix("]") { continue }   // a change's arguments are its tool's to check (C8)
                let here = path.isEmpty ? key : "\(path).\(key)"
                guard let sub = k[key] else {
                    if obj[key] is NSNull { continue }   // an explicit null is "not given"
                    var msg = "unknown key `\(here)` — valid \(path.isEmpty ? "at the top" : "in \(path)"): \(k.keys.sorted().joined(separator: ", "))"
                    if let hint = didYouMean[key], k[hint] != nil { msg += " (did you mean `\(hint)`?)" }
                    out.append(msg); continue
                }
                unknownKeys(obj[key]!, known: sub, at: here, into: &out)
            }
        } else if let arr = value as? [Any], let k = (known as? [Any])?.first {
            for (i, v) in arr.enumerated() { unknownKeys(v, known: k, at: "\(path)[\(i)]", into: &out) }
        }
    }

    private static func path(_ keys: [CodingKey]) -> String {
        keys.reduce("") { s, k in k.intValue.map { "\(s)[\($0)]" } ?? (s.isEmpty ? k.stringValue : "\(s).\(k.stringValue)") }
    }
}

extension AppModel {
    /// A walk-through on screen asked that only its own hops be drawn (`lens.links: flowOnly`).
    var flowOnlyLinks: Bool { codeFlow?.spec.lens?.links == "flowOnly" }
}

extension CodeFlowSpec.StepCamera {
    static let elevations: ClosedRange<Double> = 5...89
    var direction: StepView.Direction {
        StepView.Direction(azimuth: Float(azimuth) * .pi / 180, elevation: Float(elevation) * .pi / 180)
    }
}

extension AppModel {
    /// Whether the step on screen folds away what hangs off the islands it isn't about (C3): a spotlight is up. The one
    /// test for the renderer's packages, their names, and what the step's camera counts as in the way.
    var foldsOtherIslands: Bool { codeFlow?.spotlight != nil && codeFlow?.spec.lens?.spotlight != false }
}
