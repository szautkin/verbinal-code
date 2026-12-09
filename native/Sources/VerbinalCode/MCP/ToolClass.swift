import Foundation

/// A kind of change an assistant can make — each **Allowed** (applies at once, its `why` logged) or **Ask me** (waits in
/// Pending for the person) in Settings ▸ AI Agent, in Verbinal's two lists: what adds or changes, and what removes,
/// replaces or stops. Verbinal's ChangeKind (canfar-mac VerbinalKit/Agents/ChangeKind.swift), for what Verbinal Code
/// holds; plan: dev_info/verbinal-tools-parity-plan.md, L1.
enum ChangeKind: String, CaseIterable, Codable, Sendable {
    // What adds or changes
    case layout
    case notesMarks
    case editCode
    case newFiles
    case projects
    case settings
    case standingInstruction
    // What removes, replaces or stops
    case removeAssistantMade
    case removeNotesMarks
    case overwriteCode
    case stopWork
    case everythingAtOnce

    /// Removes, replaces or stops something: what cannot simply be added back.
    var isDestructive: Bool {
        switch self {
        case .layout, .notesMarks, .editCode, .newFiles, .projects, .settings, .standingInstruction: false
        case .removeAssistantMade, .removeNotesMarks, .overwriteCode, .stopWork, .everythingAtOnce: true
        }
    }

    /// Whether the person may allow it. What every later assistant is told always waits: text an assistant reads could
    /// make it plant one.
    var isSettable: Bool { self != .standingInstruction }

    /// As in Verbinal: what adds goes ahead; editing code, switching projects and settings ask; what removes asks — but
    /// for what an assistant made.
    var allowedByDefault: Bool {
        switch self {
        case .layout, .notesMarks, .newFiles, .removeAssistantMade: true
        case .editCode, .projects, .settings, .standingInstruction, .removeNotesMarks, .overwriteCode, .stopWork,
             .everythingAtOnce: false
        }
    }

    /// Its name, as the person reads it in Settings and Pending.
    var title: String {
        switch self {
        case .layout: "Layout & islands"
        case .notesMarks: "Notes, marks & legend"
        case .editCode: "Edit code"
        case .newFiles: "New files in the repository"
        case .projects: "Open or switch projects"
        case .settings: "Verbinal Code's settings"
        case .standingInstruction: "What every assistant is told"
        case .removeAssistantMade: "Remove what an assistant made"
        case .removeNotesMarks: "Remove notes, marks, groups, slabs and logs"
        case .overwriteCode: "Overwrite or delete code"
        case .stopWork: "Close the repository"
        case .everythingAtOnce: "Clear or reset everything at once"
        }
    }

    /// One line on what it covers.
    var summary: String {
        switch self {
        case .layout: "Slabs, groups, moving files between islands, plates — the arrangement, never the files."
        case .notesMarks: "Notes on code, sprays and file marks, legend styles and overrides, pinned shapes."
        case .editCode: "Changing source files: edits, saves, renames, moving or extracting a function."
        case .newFiles: "A new file in the repository — as a new file, never over one."
        case .projects: "Opening a repository, or switching to another project."
        case .settings: "The watcher, auto-save, skipped folders, the folder map for huge repositories, where the layout is stored."
        case .standingInstruction: "Guide tools and tool descriptions every later assistant reads. Always waits."
        case .removeAssistantMade: "Anything an assistant made, as the record shows — never yours."
        case .removeNotesMarks: "Your notes, sprays, legend styles and overrides, groups, slabs and session logs."
        case .overwriteCode: "Replacing a whole file's contents."
        case .stopWork: "Closing the open repository (unsaved edits are saved first)."
        case .everythingAtOnce: "Resetting the whole layout, every plate, or the whole legend in one go."
        }
    }

    /// Why a change of this kind waits, as Pending says it.
    var heldBecause: String { isSettable ? "\(title): Ask me" : "\(title): always asks" }
}

/// What a tool does — read, view, a kind of change, or the session itself. Declared once, here, for every tool
/// (`ToolClassTests` fails on a tool without one); `resolve` refines a few by what the call touches. It decides whether
/// a call applies at once, waits for the person, or needs a `why`. Verbinal's VerbClass, for this app.
enum ToolClass: Equatable, Sendable {
    /// Returns data; changes nothing.
    case read
    /// What the person sees — camera, selection, panels, highlights, appearance: applies at once, like a click.
    case view
    /// The assistant's session.
    case session
    /// A change of this kind: applies at once when the person allows the kind, else waits for them.
    case change(ChangeKind)

    /// It changes something, and so takes a `why`.
    var proposesChange: Bool { if case .change = self { true } else { false } }

    var kind: ChangeKind? { if case .change(let k) = self { k } else { nil } }

    /// A stable code for logs: read · view · session · change.<kind>.
    var code: String {
        switch self {
        case .read: "read"
        case .view: "view"
        case .session: "session"
        case .change(let kind): "change.\(kind.rawValue)"
        }
    }

    var title: String {
        switch self {
        case .read: "Read"
        case .view: "View"
        case .session: "Session"
        case .change(let kind): kind.title
        }
    }

    /// Every tool's class, before `resolve` looks at the call.
    nonisolated static func of(_ tool: String) -> ToolClass? { table[tool] }

    /// The class of THIS call: a few tools' kind depends on what they touch — writing a file that is new or one that
    /// exists (an edit, or a capture saved into the repository); removing what an assistant made or what the person made
    /// (`madeByAssistant`, from the made-by record).
    static func resolve(_ tool: String, _ args: [String: Any], fileExists: (String) -> Bool,
                        madeByAssistant: (String) -> Bool) -> ToolClass? {
        guard let base = of(tool) else { return nil }
        func removing(_ key: String?) -> ToolClass {
            guard let key, !key.isEmpty else { return base }
            return madeByAssistant(key) ? .change(.removeAssistantMade) : base
        }
        switch tool {
        case "apply_edit", "capture_scene":   // capture_scene's `path` saves the picture into the repository
            guard let path = args["path"] as? String, !path.isEmpty else { return base }
            return fileExists(path) ? .change(.overwriteCode) : .change(.newFiles)
        case "save_code_flow":      // a new flow file, or one that already exists (the same title saved again)
            let slug = (args["slug"] as? String).map(CodeFlowStore.slug) ?? ""
            return slug.isEmpty ? base : (fileExists(CodeFlowStore.path(slug: slug)) ? .change(.overwriteCode) : .change(.newFiles))
        case "present_code_flow":   // a temporary view is what the person sees; "persist" makes the lens real
            return (args["mode"] as? String) == "persist" ? .change(.layout) : .view
        case "end_code_flow":       // Exit puts the board back (a view); Keep saves the lens as the person's (a change)
            return (args["keep"] as? Bool) == true ? .change(.layout) : .view
        case "delete_note": return removing(args["id"] as? String)
        case "delete_group": return removing((args["id"] as? String).map { AuthoredState.key("group", $0) })
        case "delete_slab": return removing((args["id"] as? String).map { AuthoredState.key("slab", $0) })
        case "clear_spray": return removing((args["path"] as? String).map { "spray:\($0)" })
        case "clear_override": return removing((args["id"] as? String).map { "override:\($0)" })
        case "clear_category_style": return removing((args["category"] as? String).map { "style:\($0)" })
        case "remove_blueprint_node": return removing((args["id"] as? String).map { "bp:\($0)" })
        case "compile_blueprint":   // spec files: new the first time, then rewriting the compiler's own
            return fileExists("spec/ARCHITECTURE.md") ? .change(.overwriteCode) : .change(.newFiles)
        case "register_shape_type":
            if (args["scope"] as? String) == "global" { return .change(.settings) }
            guard let id = (args["definition"] as? [String: Any])?["id"] as? String, BlueprintGraph.isSlug(id) else { return base }
            return fileExists("\(ShapeCatalog.projectFolder)/\(id).json") ? .change(.overwriteCode) : .change(.newFiles)
        default: return base
        }
    }

    nonisolated static let table: [String: ToolClass] = {
        var t: [String: ToolClass] = [:]
        func set(_ c: ToolClass, _ names: [String]) { for n in names { t[n] = c } }
        set(.session, ["start_session"])
        set(.read, [
            "get_session_log", "list_session_logs", "list_proposals", "get_proposal", "list_apps", "search_tools", "man",
            "capture_view",
            "describe_app", "get_current_view", "get_repo_summary", "list_files", "list_functions", "read_file",
            "search_text", "get_structure", "get_node", "find_nodes", "get_dependencies", "find_definitions",
            "find_callers", "list_diagnostics", "capture_scene", "list_notes", "find_cycles", "classify_node",
            "list_paradigms", "list_projects", "get_current_project", "list_groups", "list_slabs", "list_bases",
            "list_skipped", "list_commits", "get_commit", "list_islands", "list_dependency_rules", "check_dependencies", "architecture_recipes",
            "get_blueprint", "list_shape_catalog", "get_build_plan", "get_build_packet", "verify_blueprint", "audit_blueprint_composition",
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
            "set_plate_shape", "focus_plate", "select_group", "set_base_collapsed", "collapse_all_bases", "focus_base", "step_out", "dissect_island", "focus_district",
            "highlight_commit", "clear_commit_highlight", "view_repo_at_commit", "return_to_live", "set_bases",
            "cluster_into_bases", "reanalyze", "set_view_3d", "set_blueprint_detail",
        ])
        set(.change(.layout), [
            "move_plate", "rotate_plate", "promote_directory", "create_group", "create_group_from_selection",
            "move_group", "apply_onion_layout", "scatter_group", "add_to_group", "remove_from_group", "rename_group",
            "create_slab", "update_slab", "set_slab_color", "set_slab_order", "set_slab_geometry", "assign_to_slab",
            "unassign_from_slab", "move_to_island", "send_to_auto_base", "set_island_style", "set_island", "set_slabs_only", "set_dependency_rules",
            "add_blueprint_node", "connect_blueprint_nodes", "update_blueprint_node", "update_blueprint_edge", "update_blueprint", "arrange_blueprint",
            "add_blueprint_container", "update_blueprint_container",   // the blueprint file is committed work, like the layout
            "apply_changes",   // resolved per call: the batch waits unless the person allows EVERY kind in it
        ])
        set(.change(.notesMarks), [
            "add_note", "update_note", "set_spray", "mark_files", "set_category_style", "set_category_color",
            "set_instance_override", "set_function_type_style", "set_construct",
        ])
        set(.change(.editCode), ["save_file", "rename_symbol", "move_function", "extract_function", "edit_lines"])
        set(.change(.overwriteCode), ["apply_edit"])   // resolved per call: a new path is New files
        set(.change(.projects), ["open_project", "load_repo", "init_architecture_project"])
        set(.change(.settings), ["set_watch", "set_autosave", "set_dir_excluded", "layout_storage", "set_folder_map", "set_file_limit", "set_render_detail"])
        set(.change(.stopWork), ["close_repository"])
        set(.change(.removeNotesMarks), ["delete_note", "delete_group", "delete_slab", "clear_spray", "clear_override",
                                         "clear_category_style", "remove_blueprint_node", "remove_blueprint_edge", "remove_blueprint_container"])   // resolved per call: an assistant's own → removeAssistantMade
        set(.change(.newFiles), ["register_shape_type", "register_shape_pack", "compile_blueprint"])   // resolved per call: an existing project shape overwrites; global is the person's setting
        set(.change(.everythingAtOnce), ["reset_layout", "reset_plates", "reset_legend"])
        set(.change(.removeAssistantMade), ["undo_last_change"])   // takes back the assistant's own last change
        set(.read, ["explain_log_entry", "list_ui_targets", "list_events", "list_districts"])
        set(.view, ["navigate_to", "copy_to_clipboard"])
        set(.read, ["list_activity", "get_job_status", "list_guide_tools"])
        set(.change(.standingInstruction), ["add_guide_tool", "update_guide_tool", "delete_guide_tool", "set_tool_description",
                                            "clear_tool_description"])   // what every later assistant reads: always waits
        set(.view, ["pause_activity", "resume_activity", "retry_activity"])
        set(.view, ["present_code_flow", "code_flow_step", "end_code_flow", "play_code_flow"])   // resolved per call: persist / keep are changes
        set(.change(.newFiles), ["save_code_flow"])   // a file in the repository (resolved: an existing slug overwrites)
        set(.read, ["list_code_flows", "get_git_status"])
        set(.view, ["set_git_glow"])   // how the board looks, like set_lighting   // the bar's own buttons: live and reversible
        set(.view, ["point_at_ui", "show_ui_hints", "clear_ui_hints", "select_ui", "open_ui", "close_ui", "open_settings",
                    "close_settings"])   // shows and navigates, as a click would — never presses what acts
        set(.view, ["export_session_log"])   // writes into the app's own container, never the person's work
        set(.change(.removeNotesMarks), ["delete_session_logs"])
        return t
    }()
}

/// What the person allows an assistant to do without asking, kind by kind: **Allowed** applies at once, **Ask me**
/// waits in Pending. Kept in the person's preferences; Restore Defaults clears them. Verbinal's ChangePermissions.
@MainActor
final class ChangePermissions: ObservableObject {
    static let shared = ChangePermissions(defaults: AppDefaults.store)

    private let defaults: UserDefaults
    private static func key(_ kind: ChangeKind) -> String { "verbinal-code.agent.allow.\(kind.rawValue)" }

    init(defaults: UserDefaults) { self.defaults = defaults }

    func allows(_ kind: ChangeKind) -> Bool {
        kind.isSettable && (defaults.object(forKey: Self.key(kind)) as? Bool ?? kind.allowedByDefault)
    }

    func set(_ kind: ChangeKind, allowed: Bool) {
        guard kind.isSettable else { return }
        if allowed == kind.allowedByDefault { defaults.removeObject(forKey: Self.key(kind)) }
        else { defaults.set(allowed, forKey: Self.key(kind)) }
        objectWillChange.send()
    }

    var isDefault: Bool { ChangeKind.allCases.allSatisfy { allows($0) == ($0.isSettable && $0.allowedByDefault) } }

    func restoreDefaults() {
        for kind in ChangeKind.allCases { defaults.removeObject(forKey: Self.key(kind)) }
        objectWillChange.send()
    }

    /// Whether a call of this class applies without the person.
    func appliesAtOnce(_ toolClass: ToolClass) -> Bool {
        switch toolClass {
        case .read, .view, .session: true
        case .change(let kind): allows(kind)
        }
    }
}
