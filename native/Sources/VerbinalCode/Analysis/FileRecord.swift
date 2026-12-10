// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation

/// One file's analysis: everything the analyzer derives from its source. Kept between opens by `AnalysisStore`, keyed
/// by the file's stamp, so a reopen — or a save that touched one file — derives nothing again for the rest
/// (optimization plan B1).
struct FileRecord: Sendable, Equatable {
    var functions: [FunctionSymbol] = []
    var imports: [ImportSpec] = []
    var refs: [ExternalRef] = []
    /// Parallel to `functions`: every name its (masked) body calls — word runs of ≥ 3 scalars before `(`
    /// (`CallGraph.rawCalledNames`). The call graph intersects them with the repo's function names, so it needs no
    /// source either.
    var calls: [[String]] = []

    var isEmpty: Bool { functions.isEmpty && imports.isEmpty }

    /// Derive a file's record from its source — the per-file work both analyzer paths share (extract, mask, classify,
    /// collect calls), so what is kept is exactly what a fresh analysis would make.
    static func analyze(path: String, content: String) -> FileRecord {
        var r = FileRecord()
        r.functions = FunctionExtractor.extract(path: path, content: content)
        r.imports = ImportExtractor.extract(path: path, content: content)
        guard !r.functions.isEmpty else { return r }
        let masked = FunctionExtractor.maskedLines(content.components(separatedBy: "\n"), path: path)
        r.calls.reserveCapacity(r.functions.count)
        for s in r.functions {
            let lo = max(0, s.startLine - 1), hi = min(masked.count, s.endLine)
            if lo < hi { r.refs.append(contentsOf: ExternalClassifier.classify(s, bodyLines: Array(masked[lo..<hi]))) }
            r.calls.append(CallGraph.body(of: s, in: masked).map(CallGraph.rawCalledNames) ?? [])
        }
        return r
    }
}

/// What a record was derived by: a bump re-derives just the files it covers (a new C/C++ reader re-reads C/C++ only).
enum AnalysisVersion {
    /// The whole analysis (record format, masking, the shared extractors). Followed the retired whole-repo snapshot's analyzer version 10.
    static let base: Int64 = 11
    /// Per-language revisions on top: bump one when only that language's extraction changes.
    private static let languageRevision: [String: Int64] = [:]
    static func of(_ path: String) -> Int64 {
        let ext = path.split(separator: "/").last.flatMap { name in name.lastIndex(of: ".").map { String(name[name.index(after: $0)...]) } }?.lowercased() ?? ""
        return base * 1_000 + (languageRevision[ext] ?? 0)
    }
}

// MARK: - binary form (what the store keeps)

extension FileRecord {
    private static let format: UInt8 = 1

    /// Compact: one string table per file (names, called names, modules), then varints indexing it.
    func encoded() -> Data {
        var w = ByteWriter()
        var table: [String: Int] = [:], strings: [String] = []
        func id(_ s: String) -> Int {
            if let i = table[s] { return i }
            table[s] = strings.count; strings.append(s); return strings.count - 1
        }
        let fnIDs = functions.map { (name: id($0.name), kind: id($0.kind.rawValue)) }
        let callIDs = calls.map { $0.map(id) }
        let importIDs = imports.map { id($0.module) }
        let fnIndex = Dictionary(functions.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { a, _ in a })
        let refRows = refs.compactMap { r in fnIndex[r.functionID].map { (fn: $0, channel: id(r.channel.rawValue), out: r.outbound) } }
        w.byte(Self.format)
        w.varint(strings.count); for s in strings { w.string(s) }
        w.varint(functions.count)
        for (k, f) in functions.enumerated() {
            w.varint(fnIDs[k].name); w.varint(fnIDs[k].kind)
            w.varint(f.startLine); w.varint(f.endLine)
            w.byte((f.isAsync ? 1 : 0) | (f.isExported ? 2 : 0)); w.varint(f.occurrence)
            let c = k < callIDs.count ? callIDs[k] : []
            w.varint(c.count); for i in c { w.varint(i) }
        }
        w.varint(imports.count)
        for (k, i) in imports.enumerated() { w.varint(importIDs[k]); w.byte(i.isExternal ? 1 : 0) }
        w.varint(refRows.count)
        for r in refRows { w.varint(r.fn); w.varint(r.channel); w.byte(r.out ? 1 : 0) }
        return w.data
    }

    /// nil for anything this build did not write (another format, a truncated row): the file is simply re-derived.
    static func decode(_ data: Data, path: String) -> FileRecord? {
        var r = ByteReader(data)
        guard r.byte() == format, let ns = r.varint() else { return nil }
        var strings: [String] = []; strings.reserveCapacity(ns)
        for _ in 0..<ns { guard let s = r.string() else { return nil }; strings.append(s) }
        func str(_ i: Int?) -> String? { i.flatMap { $0 < strings.count ? strings[$0] : nil } }
        var out = FileRecord()
        guard let nf = r.varint() else { return nil }
        out.functions.reserveCapacity(nf); out.calls.reserveCapacity(nf)
        for _ in 0..<nf {
            guard let name = str(r.varint()), let kind = str(r.varint()).flatMap(FunctionKind.init(rawValue:)),
                  let start = r.varint(), let end = r.varint(), let flags = r.byte(), let occ = r.varint(),
                  let nc = r.varint() else { return nil }
            var called: [String] = []; called.reserveCapacity(nc)
            for _ in 0..<nc { guard let c = str(r.varint()) else { return nil }; called.append(c) }
            var f = FunctionSymbol(name: name, filePath: path, startLine: start, endLine: end, kind: kind,
                                   isAsync: flags & 1 != 0, isExported: flags & 2 != 0)
            f.occurrence = occ
            out.functions.append(f); out.calls.append(called)
        }
        guard let ni = r.varint() else { return nil }
        for _ in 0..<ni {
            guard let m = str(r.varint()), let ext = r.byte() else { return nil }
            out.imports.append(ImportSpec(module: m, isExternal: ext != 0))
        }
        guard let nr = r.varint() else { return nil }
        for _ in 0..<nr {
            guard let fn = r.varint(), fn < out.functions.count,
                  let ch = str(r.varint()).flatMap(ExternalChannel.init(rawValue:)), let o = r.byte() else { return nil }
            out.refs.append(ExternalRef(functionID: out.functions[fn].id, channel: ch, outbound: o != 0))
        }
        return out
    }
}

private struct ByteWriter {
    var data = Data()
    mutating func byte(_ b: UInt8) { data.append(b) }
    mutating func varint(_ v: Int) {
        var x = UInt64(max(0, v))
        while x >= 0x80 { data.append(UInt8(x & 0x7F) | 0x80); x >>= 7 }
        data.append(UInt8(x))
    }
    mutating func string(_ s: String) { let u = Array(s.utf8); varint(u.count); data.append(contentsOf: u) }
}

private struct ByteReader {
    let bytes: [UInt8]; var i = 0
    init(_ d: Data) { bytes = [UInt8](d) }
    mutating func byte() -> UInt8? { guard i < bytes.count else { return nil }; defer { i += 1 }; return bytes[i] }
    mutating func varint() -> Int? {
        var x: UInt64 = 0, shift: UInt64 = 0
        while i < bytes.count, shift < 64 {
            let b = bytes[i]; i += 1
            x |= UInt64(b & 0x7F) << shift
            if b & 0x80 == 0 { return Int(truncatingIfNeeded: x) }
            shift += 7
        }
        return nil
    }
    mutating func string() -> String? {
        guard let n = varint(), i + n <= bytes.count else { return nil }
        defer { i += n }
        return String(decoding: bytes[i..<(i + n)], as: UTF8.self)
    }
}
