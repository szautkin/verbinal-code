// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import SwiftUI

/// An island's place as numbers you can type (C6): x, y (height), z and its turn. Typing a value is the same call
/// `set_island` makes — precision the drag can't give, and recognition rather than recall: the numbers are on screen.
struct IslandTransformFields: View {
    @ObservedObject var model: AppModel
    let key: String

    var body: some View {
        let g = model.islandGeometry()[key]
        // Fits the island card's inside (246 pt): fixed 48-pt fields made the row 267 pt and ran past its rim. The fields
        // share what the labels leave.
        HStack(spacing: 5) {
            field("x", g.map { Double($0.center.x) }) { model.setIslandPosition(key, x: Float($0)) }
            field("y", Double(model.islandLift(key))) { model.setIslandPosition(key, y: Float($0)) }
            field("z", g.map { Double($0.center.z) }) { model.setIslandPosition(key, z: Float($0)) }
            field("turn", Double(model.islandTurn(key).x)) { model.setIslandTurn(key, yaw: Float($0)) }
        }
        .controlSize(.small)
        .help("Where this island is: x and z on the ground, y its height, turn in degrees — type a number and press ↵")
    }

    private func field(_ label: String, _ value: Double?, set: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 2) {
            Text(label).font(.cadCaption).foregroundStyle(.secondary).fixedSize()
            NumberField(value: value, onCommit: set)
                .frame(minWidth: 36, maxWidth: 56)
                .accessibilityLabel("\(label) of \(model.islandDisplayName(key))")
        }
    }
}

/// A number you type and commit with ↵ (or by leaving the field). Shows one decimal; a bad entry puts the value back.
struct NumberField: View {
    let value: Double?
    let onCommit: (Double) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $text)
            .textFieldStyle(.roundedBorder).monospacedDigit().multilineTextAlignment(.trailing)
            .focused($focused)
            .onAppear { text = Self.format(value) }
            .onChange(of: value) { _, v in if !focused { text = Self.format(v) } }
            .onSubmit { commit() }
            .onChange(of: focused) { _, f in if !f { commit() } }
    }

    private func commit() {
        guard let v = Double(text.replacingOccurrences(of: ",", with: ".")), v.isFinite else { text = Self.format(value); return }
        if v != value { onCommit(v) }
    }

    static func format(_ v: Double?) -> String { v.map { String(format: "%.1f", $0) } ?? "" }
}
