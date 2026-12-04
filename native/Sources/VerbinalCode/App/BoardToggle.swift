import SwiftUI
import AppKit

/// The single source of truth for the board's on/off VIEW toggles. They were wired THREE times — the
/// toolbar's View menu (SwiftUI), the menu-bar View menu (AppKit ClosureMenuItem), and the board
/// context menu — with labels that had already drifted ("Spatial Plates (Separate Modules)" vs "Spatial
/// Plates" vs "Plates"). One table, three thin adapters: the label/getter/setter live here once.
@MainActor
struct BoardToggle: Identifiable {
    let id: String
    let label: String                    // full label (toolbar + menu-bar View menus)
    let short: String                    // terse label (the space-constrained board context menu)
    let get: (AppModel) -> Bool
    let set: (AppModel, Bool) -> Void

    /// SwiftUI two-way binding on the model (the toolbar Toggle rows).
    func binding(_ m: AppModel) -> Binding<Bool> { Binding(get: { get(m) }, set: { set(m, $0) }) }
    /// A SwiftUI toggle row for the toolbar's View submenus.
    func toggleRow(_ m: AppModel) -> some View { Toggle(label, isOn: binding(m)) }
    /// A checked AppKit menu item that flips the value (menu bar + context menu).
    func menuItem(_ m: AppModel, short useShort: Bool = false) -> ClosureMenuItem {
        ClosureMenuItem(useShort ? short : label, checked: get(m)) { set(m, !get(m)) }
    }

    // The shared board-layout toggles — labels defined ONCE (no more per-surface drift).
    static let islands = BoardToggle(id: "islands", label: "Isolated Islands (Archipelago)", short: "Islands",
                                     get: { $0.basesMode }, set: { $0.setBasesMode($1) })
    static let plates = BoardToggle(id: "plates", label: "Spatial Plates", short: "Plates",
                                    get: { $0.platesEnabled }, set: { $0.setPlatesEnabled($1) })
    static let galaxy = BoardToggle(id: "galaxy", label: "Volatility Galaxy", short: "Galaxy",
                                    get: { $0.galaxyMode }, set: { $0.setGalaxyMode($1) })
    static let threeD = BoardToggle(id: "threeD", label: "3D View", short: "3D",
                                    get: { $0.is3D }, set: { $0.setThreeD($1) })
    static let paradigmHue = BoardToggle(id: "paradigm", label: "Paradigm Hue", short: "Paradigm",
                                         get: { $0.paradigmHue }, set: { $0.setParadigmHue($1) })
    static let people = BoardToggle(id: "people", label: "Little Developers ✨", short: "Developers",
                                    get: { $0.showPeople }, set: { $0.setShowPeople($1) })
    static let names = BoardToggle(id: "names", label: "Names on the Board", short: "Names",
                                   get: { $0.showBoardNames }, set: { $0.setShowBoardNames($1) })
    static let waterNames = BoardToggle(id: "waterNames", label: "Island Names Lettered on the Water", short: "Water lettering",
                                        get: { $0.waterNames }, set: { $0.setWaterNames($1) })
    static let watch = BoardToggle(id: "watch", label: "Watch Repo for Changes", short: "Watch",
                                   get: { $0.watchEnabled }, set: { $0.setWatchEnabled($1) })
}
