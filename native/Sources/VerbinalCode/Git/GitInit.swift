// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import Foundation

/// A new architecture project (spec page 05 §1): a folder with its blueprint, its first specs and a git repository, so
/// every revision of the architecture is diffable and reversible from the first minute. Sandbox-correct (Phase 0.1):
/// the installed git, never the /usr/bin shim; and never an invented author — git commits with the person's own
/// identity (`user.useConfigOnly`), and when it has none to see the files stay staged and the answer says so.
enum GitInit {
    struct Result: Equatable {
        let root: String
        let gitInitialized: Bool
        let committed: Bool
        let warning: String?
    }
    enum Failure: Error, CustomStringConvertible {
        case notEmpty(String), cannotWrite(String)
        var description: String {
            switch self {
            case .notEmpty(let p): return "“\(p)” already has files in it — a new project starts in a new or empty folder"
            case .cannotWrite(let why): return "couldn't create the project: \(why)"
            }
        }
    }

    static let gitignore = ".DS_Store\n*.swp\n.build/\nnode_modules/\n"

    static func createProject(at dir: String, name: String, summary: String, starter: BlueprintGraph? = nil,
                              catalog: ShapeCatalog = .builtInOnly, git: (any GitRunning)? = SystemGitRunner.isAvailable ? SystemGitRunner.shared : nil) throws -> Result {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: dir, isDirectory: &isDir) {
            let entries = ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).filter { $0 != ".DS_Store" }
            guard isDir.boolValue, entries.isEmpty else { throw Failure.notEmpty(dir) }
        }
        do { try fm.createDirectory(atPath: dir, withIntermediateDirectories: true) }
        catch { throw Failure.cannotWrite(error.localizedDescription) }

        var graph = starter ?? BlueprintGraph(project: BlueprintProjectMeta(name: name))
        graph.project.name = name
        if !summary.isEmpty { graph.project.summary = summary }
        do {
            try RepoPaths.write(Data(gitignore.utf8), to: ".gitignore", root: dir)
            try RepoPaths.write(Data(), to: ShapeCatalog.projectFolder + "/.gitkeep", root: dir)
            try BlueprintStore.save(graph, root: dir)
        } catch { throw Failure.cannotWrite(error.localizedDescription) }
        // The layout file, committable from the first minute (where the person puts the parts is shared, R2) — with the
        // compiled specs skipped from the board: they are the plan's projection, not code (the person can show them).
        var layout = SceneOverlay.default
        layout.excludedDirs = [SpecFiles.folder]
        guard RepoOverlayStore().save(layout, root: dir) else { throw Failure.cannotWrite("the layout file couldn't be written") }
        // The first specs, so spec/ is there (stamped as the compiler's) from the start.
        let c = BlueprintCompileContext(graph, catalog: catalog)
        _ = SpecFiles.write(PSLCompiler.compile(c).merging(PlanCompiler.compile(c)) { a, _ in a }, root: dir)

        guard let git else {
            return Result(root: dir, gitInitialized: false, committed: false,
                          warning: "git isn't available here (the Xcode Command Line Tools install it) — the project is a plain folder; run git init when you can")
        }
        guard git.run(["-C", dir, "init", "-q", "-b", "main"]) != nil, git.run(["-C", dir, "add", "-A"]) != nil else {
            return Result(root: dir, gitInitialized: false, committed: false, warning: "git couldn't start a repository here — the project is a plain folder")
        }
        let message = "chore: start the architecture of \(name)"
        let committed = git.run(["-C", dir, "-c", "user.useConfigOnly=true", "commit", "-q", "-m", message]) != nil
        return Result(root: dir, gitInitialized: true, committed: committed,
                      warning: committed ? nil : "the files are staged, not committed — git has no name and email for you here; commit when ready")
    }
}

/// The starter chain (spec page 06 §3.1): the sign-up sketch, as a whole blueprint — the example a first-time person
/// can load to see every part of Blueprint Mode working. The same chain as the tests' fixture (a test keeps them equal).
enum BlueprintExamples {
    static var signup: BlueprintGraph {
        (try? JSONDecoder().decode(BlueprintGraph.self, from: Data(signupJSON.utf8)))?.canonical
            ?? BlueprintGraph(project: BlueprintProjectMeta(name: "account-onboarding"))
    }

    static let signupJSON = #"""
    {
      "schemaVersion": 1,
      "project": {"name": "account-onboarding",
        "summary": "Email + username sign-up, access validation, unique account creation, and dashboard routing.",
        "globalInvariants": ["No account is persisted before validate_access grants access", "Account usernames are globally unique"]},
      "nodes": [
        {"id": "entry_signup", "shapeID": "entry", "name": "Sign-Up Entry",
         "intent": "User enters their email and username to request access and create an account.",
         "contracts": {
           "inputs": [{"name": "email", "type": "Text", "constraints": ["non_empty", "email"]},
                      {"name": "username", "type": "Text", "constraints": ["non_empty", "min_len:3", "max_len:32"]}],
           "outputs": [{"name": "request", "type": "SignupRequest"}],
           "requires": ["email is present", "username is present"],
           "ensures": ["email is trimmed and lowercased", "username is trimmed and non-empty"],
           "throwsErrors": [{"name": "InputError", "when": "email or username syntax is invalid", "handling": "Display inline form validation message"}]}},
        {"id": "validate_access", "shapeID": "process", "name": "Validate & Grant Access",
         "intent": "Validate the email and username against access policy and decide whether to grant access or not.",
         "contracts": {
           "outputs": [{"name": "email", "type": "Text"}, {"name": "username", "type": "Text"}, {"name": "grantedAt", "type": "Timestamp"}],
           "requires": ["request.email and request.username are syntactically normalized"],
           "ensures": ["returns Granted(ValidatedIdentity) OR Denied(reason) explicitly"],
           "invariants": ["Never grants access to blocked domains or malformed identities"],
           "throwsErrors": [{"name": "AccessDeniedError", "when": "policy denies access for this email/username", "handling": "Reject request and explain denial reason"}]},
         "exports": {"interface": "AccessValidator", "operation": "validate"}},
        {"id": "account_store", "shapeID": "store", "name": "Account Store",
         "intent": "Create and persist a new account guaranteeing a unique username and email.",
         "contracts": {
           "entityFields": [{"name": "id", "type": "UUID", "constraints": ["primary_key"]},
                            {"name": "username", "type": "Text", "constraints": ["unique", "non_empty"]},
                            {"name": "email", "type": "Text", "constraints": ["unique", "non_empty"]},
                            {"name": "createdAt", "type": "Timestamp", "constraints": ["non_empty"]}],
           "outputs": [{"name": "accountId", "type": "UUID?"}, {"name": "status", "type": "Text", "constraints": ["one_of:created,duplicate"]}],
           "requires": ["identity has passed validate_access policy"],
           "ensures": ["Persisted Account has a unique username and unique email"],
           "invariants": ["No two accounts may share the same case-insensitive username or email"],
           "throwsErrors": [{"name": "DuplicateAccountError", "when": "username or email already exists in store", "handling": "Prompt user to choose a different unique username or sign in"}]},
         "exports": {"interface": "AccountRepository", "operation": "createAccount"}},
        {"id": "route_dashboard", "shapeID": "decision", "name": "Load Dashboard Router",
         "intent": "If access is granted and account is created, load the dashboard; otherwise route to the appropriate denial or conflict view.",
         "contracts": {
           "ensures": ["Granted + created account routes to Dashboard; denied/error routes to ErrorState"],
           "states": ["GrantedDashboard", "AccessDeniedView", "DuplicateAccountPrompt"]},
         "exports": {"interface": "DashboardRouter", "operation": "route"}}
      ],
      "edges": [
        {"id": "e_signup_to_validate", "from": "entry_signup", "to": "validate_access", "fromPort": "payload", "toPort": "input",
         "label": "SignupRequest", "payloadType": "SignupRequest", "errorPolicy": "Surface field-level InputError back to signup form"},
        {"id": "e_validate_to_store", "from": "validate_access", "to": "account_store", "fromPort": "result", "toPort": "command",
         "label": "ValidatedIdentity", "payloadType": "ValidatedIdentity", "errorPolicy": "Return AccessDeniedError; do not proceed to account creation"},
        {"id": "e_store_to_decision", "from": "account_store", "to": "route_dashboard", "fromPort": "record", "toPort": "condition",
         "label": "AccountCreationOutcome", "payloadType": "AccountCreationOutcome", "errorPolicy": "Return DuplicateAccountError when username or email already exists"}
      ],
      "flows": [{"id": "user_signup", "name": "User Sign-Up & Dashboard Entry", "trigger": "User submits email and username", "entry": "entry_signup"}]
    }
    """#
}
