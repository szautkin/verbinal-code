import Foundation

/// A kind of change an assistant can make — each **Allowed** (applies at once, its `why` logged) or **Ask me** (waits in
/// Pending for the person) in Settings ▸ AI Agent. Verbinal's ChangeKind, for what Verbinal Code holds; plan:
/// dev_info/agent-transparency-plan.md, B.
enum ChangeKind: String, CaseIterable, Codable, Sendable {
    /// Slabs, groups, moving files between islands, plates, hidden folders — the authored layout (never the files).
    case layout
    /// Notes, sprays and file marks, legend styles, pinned shapes.
    case notesMarks
    /// Writing source files: edits, saves, renames, moving and extracting functions.
    case editCode
    /// Opening, switching and closing repositories; the watcher and auto-save.
    case projects

    var title: String {
        switch self {
        case .layout: "Layout & islands"
        case .notesMarks: "Notes, marks & legend"
        case .editCode: "Edit code"
        case .projects: "Projects & settings"
        }
    }

    var summary: String {
        switch self {
        case .layout: "Slabs, groups, moving files between islands, plates, hidden folders — never the files themselves."
        case .notesMarks: "Notes on code, sprays and file marks, legend styles, pinned shapes."
        case .editCode: "Writing source files on disk: edits, saves, renames, moving or extracting a function."
        case .projects: "Opening, switching or closing a repository; the watcher and auto-save."
        }
    }

    /// Additive and undoable by hand: allowed. Writing code or switching what is open: asks.
    var allowedByDefault: Bool {
        switch self {
        case .layout, .notesMarks: true
        case .editCode, .projects: false
        }
    }
}

/// What a tool does — read, view, a kind of change, destructive, or the session itself. Declared once, here, for every
/// tool (`ToolClassTests` fails on a tool without one). It decides whether a call applies at once, waits for the person,
/// or needs a `why`. Verbinal's VerbClass, for this app.
enum ToolClass: Equatable, Sendable {
    /// Returns data; changes nothing.
    case read
    /// What the person sees — camera, selection, panels, highlights, appearance: applies at once, like a click.
    case view
    /// The assistant's session.
    case session
    /// A change of this kind: applies at once when the person allows the kind, else waits for them.
    case change(ChangeKind)
    /// Removes or resets what someone made: always waits for the person, who confirms twice.
    case destructive

    /// It changes something, and so takes a `why`.
    var proposesChange: Bool {
        switch self {
        case .change, .destructive: true
        case .read, .view, .session: false
        }
    }

    var title: String {
        switch self {
        case .read: "Read"
        case .view: "View"
        case .session: "Session"
        case .change(let kind): kind.title
        case .destructive: "Removes or resets"
        }
    }

    /// Every tool's class.
    nonisolated static func of(_ tool: String) -> ToolClass? { table[tool] }

    nonisolated static let table: [String: ToolClass] = {
        var t: [String: ToolClass] = [:]
        func set(_ c: ToolClass, _ names: [String]) { for n in names { t[n] = c } }
        set(.session, ["start_session"])
        set(.read, [
            "get_session_log", "list_session_logs", "list_proposals", "get_proposal", "list_apps", "search_tools", "man", "capture_view",
            "describe_app", "get_current_view", "get_repo_summary", "list_files", "list_functions", "read_file",
            "search_text", "get_structure", "get_node", "find_nodes", "get_dependencies", "find_definitions",
            "find_callers", "list_diagnostics", "capture_scene", "list_notes", "find_cycles", "classify_node",
            "list_paradigms", "list_projects", "get_current_project", "list_groups", "list_slabs", "list_bases",
            "list_skipped", "list_commits", "get_commit",
        ])
        set(.view, [
            "withdraw_proposal",
            "enter_island", "close_folder", "highlight_cycles", "set_paradigm_hue", "select_node", "camera_orbit",
            "reveal_node", "camera_back", "camera_pan", "camera_zoom", "camera_reset", "camera_set_projection",
            "camera_frame", "frame_selection", "select_function", "select_file", "clear_selection", "deselect_node",
            "select_nodes", "open_file", "reveal_diagnostic", "set_inspector_visible", "set_bundles_only",
            "set_view_mode", "set_panel_tab", "show_info", "hide_info", "set_link_visibility", "set_tier_visibility",
            "set_move_mode", "set_rotate_mode", "set_edit_mode", "set_people", "set_plates", "set_galaxy",
            "set_noise_display", "set_background", "set_material", "set_lighting", "set_light_param", "reset_lights",
            "set_plate_shape", "focus_plate", "select_group", "set_base_collapsed", "collapse_all_bases", "focus_base",
            "highlight_commit", "clear_commit_highlight", "view_repo_at_commit", "return_to_live", "set_bases",
            "cluster_into_bases", "reanalyze", "set_view_3d",
        ])
        set(.change(.layout), [
            "move_plate", "rotate_plate", "promote_directory", "create_group", "create_group_from_selection",
            "move_group", "apply_onion_layout", "scatter_group", "add_to_group", "remove_from_group", "rename_group",
            "create_slab", "update_slab", "set_slab_color", "set_slab_order", "set_slab_geometry", "assign_to_slab",
            "unassign_from_slab", "move_to_island", "send_to_auto_base", "set_dir_excluded", "set_island_style",
            "layout_storage",
        ])
        set(.change(.notesMarks), [
            "add_note", "update_note", "set_spray", "mark_files", "clear_spray", "set_category_style",
            "clear_category_style", "set_category_color", "set_instance_override", "set_function_type_style",
            "clear_override", "set_construct",
        ])
        set(.change(.editCode), ["apply_edit", "save_file", "rename_symbol", "move_function", "extract_function", "edit_lines"])
        set(.change(.projects), ["open_project", "load_repo", "close_repository", "set_watch", "set_autosave"])
        set(.destructive, ["delete_note", "delete_group", "delete_slab", "reset_layout", "reset_plates", "reset_legend"])
        return t
    }()
}

/// What the person allows an assistant to do without asking, kind by kind: **Allowed** applies at once, **Ask me**
/// waits in Pending. Destructive changes always ask. Kept in the person's preferences; Restore Defaults clears them.
@MainActor
final class ChangePermissions: ObservableObject {
    static let shared = ChangePermissions(defaults: .standard)

    private let defaults: UserDefaults
    private static func key(_ kind: ChangeKind) -> String { "verbinal-code.agent.allow.\(kind.rawValue)" }

    init(defaults: UserDefaults) { self.defaults = defaults }

    func allows(_ kind: ChangeKind) -> Bool {
        defaults.object(forKey: Self.key(kind)) as? Bool ?? kind.allowedByDefault
    }

    func set(_ kind: ChangeKind, allowed: Bool) {
        if allowed == kind.allowedByDefault { defaults.removeObject(forKey: Self.key(kind)) }
        else { defaults.set(allowed, forKey: Self.key(kind)) }
        objectWillChange.send()
    }

    var isDefault: Bool { ChangeKind.allCases.allSatisfy { allows($0) == $0.allowedByDefault } }

    func restoreDefaults() {
        for kind in ChangeKind.allCases { defaults.removeObject(forKey: Self.key(kind)) }
        objectWillChange.send()
    }

    /// Whether a call of this class applies without the person.
    func appliesAtOnce(_ toolClass: ToolClass) -> Bool {
        switch toolClass {
        case .read, .view, .session: true
        case .change(let kind): allows(kind)
        case .destructive: false
        }
    }
}
