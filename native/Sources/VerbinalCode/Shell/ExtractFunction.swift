import Foundation

/// Extract selected lines of a PYTHON function into a new sibling function — dataflow-driven, on
/// the PyBindings scanner: names the selection READS that were bound earlier become PARAMETERS
/// (skipping ones the selection rebinds before reading — self-contained); names it BINDS that are
/// read after the selection become RETURNS. `self` in the inputs makes the extraction a method
/// (first param, `self.name(...)` call). Refusals are honest: a selection containing return/yield
/// would change control flow, so it declines rather than guessing.
enum ExtractFunction {
    struct Plan: Equatable {
        let newName: String
        let params: [String]     // self first when present
        let returns: [String]
        let newFileText: String
        let newDefLine: Int      // 1-based, in the rewritten file
    }
    enum Failure: Error, Equatable {
        case invalidName(String), emptySelection, containsReturn
        var message: String {
            switch self {
            case .invalidName(let s): return "“\(s)” is not a valid function name"
            case .emptySelection:     return "select one or more body lines inside a single function"
            case .containsReturn:     return "the selection contains return/yield — extracting it would change control flow"
            }
        }
    }

    static func plan(newName: String, fileText: String,
                     fn: (name: String, startLine: Int, endLine: Int),
                     selection: ClosedRange<Int>) -> Result<Plan, Failure> {
        guard RenameSymbol.isValidIdentifier(newName) else { return .failure(.invalidName(newName)) }
        guard selection.lowerBound > fn.startLine, selection.upperBound <= fn.endLine else {
            return .failure(.emptySelection)
        }
        let allLines = fileText.components(separatedBy: "\n")
        func line(_ n: Int) -> String { n >= 1 && n <= allLines.count ? allLines[n - 1] : "" }
        let selLines = (selection.lowerBound...selection.upperBound).map(line)
        let meaningful = selLines.filter {
            let t = $0.trimmingCharacters(in: .whitespaces)
            return !t.isEmpty && !t.hasPrefix("#")
        }
        guard !meaningful.isEmpty else { return .failure(.emptySelection) }
        for l in meaningful {
            let t = l.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("return") || t.hasPrefix("yield") { return .failure(.containsReturn) }
        }

        // ── Dataflow ──
        let fnBody = (fn.startLine...fn.endLine).map(line).joined(separator: "\n")
        var boundBefore = Set(PyBindings.parameterNames(inFunction: fnBody))
        if selection.lowerBound > fn.startLine + 1 {
            for n in (fn.startLine + 1)...(selection.lowerBound - 1) {
                boundBefore.formUnion(PyBindings.bindingTargets(ofLine: line(n)))
            }
        }
        var firstRead: [String: Int] = [:], firstBind: [String: Int] = [:]
        for (offset, l) in selLines.enumerated() {
            for r in PyBindings.readNames(ofLine: l) where firstRead[r] == nil { firstRead[r] = offset }
            for b in PyBindings.bindingTargets(ofLine: l) where firstBind[b] == nil { firstBind[b] = offset }
        }
        var inputs: [String] = []
        for (name, readAt) in firstRead.sorted(by: { $0.value != $1.value ? $0.value < $1.value : $0.key < $1.key }) {
            guard boundBefore.contains(name) else { continue }           // globals/builtins resolve themselves
            if let bindAt = firstBind[name], bindAt < readAt { continue } // rebound first → self-contained
            inputs.append(name)
        }
        var readAfter = Set<String>()
        if selection.upperBound < fn.endLine {
            for n in (selection.upperBound + 1)...fn.endLine {
                readAfter.formUnion(PyBindings.readNames(ofLine: line(n)))
            }
        }
        let returns = firstBind.keys.filter { readAfter.contains($0) }
            .sorted { firstBind[$0]! != firstBind[$1]! ? firstBind[$0]! < firstBind[$1]! : $0 < $1 }

        // ── Construction ──
        let defLineText = line(fn.startLine)
        let enclosingIndent = String(defLineText.prefix { $0 == " " || $0 == "\t" })
        let bodyIndent = enclosingIndent + IndentEngine.indentUnit(for: fileText)
        let commonStrip = meaningful.map { $0.prefix { $0 == " " || $0 == "\t" }.count }.min() ?? 0
        let isMethod = inputs.contains("self")
        let callArgs = inputs.filter { $0 != "self" }
        let defParams = (isMethod ? ["self"] : []) + callArgs

        var newFn: [String] = ["\(enclosingIndent)def \(newName)(\(defParams.joined(separator: ", "))):"]
        for l in selLines {
            if l.trimmingCharacters(in: .whitespaces).isEmpty { newFn.append(""); continue }
            let strip = min(commonStrip, l.prefix { $0 == " " || $0 == "\t" }.count)
            newFn.append(bodyIndent + String(l.dropFirst(strip)))
        }
        if !returns.isEmpty { newFn.append("\(bodyIndent)return \(returns.joined(separator: ", "))") }
        newFn.append("")   // one blank line between the new function and its old home

        let callIndent = meaningful.first.map { String($0.prefix { $0 == " " || $0 == "\t" }) } ?? bodyIndent
        let invocation = (isMethod ? "self." : "") + "\(newName)(\(callArgs.joined(separator: ", ")))"
        let callLine = callIndent + (returns.isEmpty ? invocation
                                                     : "\(returns.joined(separator: ", ")) = \(invocation)")

        var out = allLines
        out.replaceSubrange((selection.lowerBound - 1)...(selection.upperBound - 1), with: [callLine])
        out.insert(contentsOf: newFn, at: fn.startLine - 1)
        return .success(Plan(newName: newName, params: defParams, returns: returns,
                             newFileText: out.joined(separator: "\n"), newDefLine: fn.startLine))
    }
}
