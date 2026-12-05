# 04 — Worked End-to-End Example: User Sign-Up Chain

> Previous: [03 — Data Model & PSL Compiler](./03-data-model-and-psl-compiler.md) · Back to [Plan Index](./README.md) · Next: [05 — MCP Tools & Git Workflow](./05-mcp-tools-and-git-workflow.md)

To ground every abstraction in reality (Pragmatic Programmer: *concrete tracer bullet*), this chapter walks your exact hand-drawn Sign-Up sketch end to end:

```text
  [ △ entry_signup ] ──▶ [ ▭ validate_access ] ──▶ [ ⌭ account_store ] ──▶ [ ◇ route_dashboard ]
  "user enters their      "we validate and          "create an account       "load dashboard"
   email and username"     grant access or not"      with unique name"        (or show denial)
```

---

## 1. Canonical Input: `.verbinal-code/architecture.json`

This is the **single source of truth** produced either by dragging shapes in Verbinal Code’s 3D Blueprint Canvas or by an AI agent calling the MCP tools in Chapter 05:

```json
{
  "edges": [
    {
      "errorPolicy": "Surface field-level InputError back to signup form",
      "from": "entry_signup",
      "fromPort": "payload",
      "id": "e_signup_to_validate",
      "label": "SignupRequest",
      "payloadType": "SignupRequest",
      "to": "validate_access",
      "toPort": "input"
    },
    {
      "errorPolicy": "Return AccessDeniedError; do not proceed to account creation",
      "from": "validate_access",
      "fromPort": "result",
      "id": "e_validate_to_store",
      "label": "ValidatedIdentity",
      "payloadType": "ValidatedIdentity",
      "to": "account_store",
      "toPort": "command"
    },
    {
      "errorPolicy": "Return DuplicateAccountError when username or email already exists",
      "from": "account_store",
      "fromPort": "record",
      "id": "e_store_to_decision",
      "label": "AccountCreationOutcome",
      "payloadType": "AccountCreationOutcome",
      "to": "route_dashboard",
      "toPort": "condition"
    }
  ],
  "flows": [
    {
      "id": "user_signup",
      "name": "User Sign-Up & Dashboard Entry",
      "trigger": "User submits email and username"
    }
  ],
  "nodes": [
    {
      "boundPaths": [],
      "contracts": {
        "ensures": ["email is trimmed and lowercased", "username is trimmed and non-empty"],
        "inputs": [
          { "constraints": ["non_empty", "email"], "name": "email", "type": "Text" },
          { "constraints": ["non_empty", "min_len:3", "max_len:32"], "name": "username", "type": "Text" }
        ],
        "outputs": [
          { "constraints": [], "name": "request", "type": "SignupRequest" }
        ],
        "requires": ["email is present", "username is present"],
        "throwsErrors": [
          { "handling": "Display inline form validation message", "name": "InputError", "when": "email or username syntax is invalid" }
        ]
      },
      "id": "entry_signup",
      "intent": "User enters their email and username to request access and create an account.",
      "name": "Sign-Up Entry",
      "position": { "x": -30, "y": 12, "z": 0 },
      "shapeID": "entry",
      "status": "planned"
    },
    {
      "boundPaths": [],
      "contracts": {
        "ensures": ["returns Granted(ValidatedIdentity) OR Denied(reason) explicitly"],
        "invariants": ["Never grants access to blocked domains or malformed identities"],
        "requires": ["request.email and request.username are syntactically normalized"],
        "throwsErrors": [
          { "handling": "Reject request and explain denial reason", "name": "AccessDeniedError", "when": "policy denies access for this email/username" }
        ]
      },
      "id": "validate_access",
      "intent": "Validate the email and username against access policy and decide whether to grant access or not.",
      "name": "Validate & Grant Access",
      "position": { "x": -10, "y": 12, "z": 0 },
      "shapeID": "process",
      "status": "planned"
    },
    {
      "boundPaths": [],
      "contracts": {
        "ensures": ["Persisted Account has a unique username and unique email"],
        "entityFields": [
          { "constraints": ["primary_key"], "name": "id", "type": "UUID" },
          { "constraints": ["unique", "non_empty"], "name": "username", "type": "Text" },
          { "constraints": ["unique", "non_empty"], "name": "email", "type": "Text" },
          { "constraints": ["non_empty"], "name": "createdAt", "type": "Timestamp" }
        ],
        "invariants": ["No two accounts may share the same case-insensitive username or email"],
        "requires": ["identity has passed validate_access policy"],
        "throwsErrors": [
          { "handling": "Prompt user to choose a different unique username or sign in", "name": "DuplicateAccountError", "when": "username or email already exists in store" }
        ]
      },
      "id": "account_store",
      "intent": "Create and persist a new account guaranteeing a unique username and email.",
      "name": "Account Store",
      "position": { "x": 10, "y": 0, "z": 0 },
      "shapeID": "store",
      "status": "planned"
    },
    {
      "boundPaths": [],
      "contracts": {
        "ensures": ["Granted + created account routes to Dashboard; denied/error routes to ErrorState"],
        "states": ["GrantedDashboard", "AccessDeniedView", "DuplicateAccountPrompt"]
      },
      "id": "route_dashboard",
      "intent": "If access is granted and account is created, load the dashboard; otherwise route to the appropriate denial or conflict view.",
      "name": "Load Dashboard Router",
      "position": { "x": 30, "y": 12, "z": 0 },
      "shapeID": "decision",
      "status": "planned"
    }
  ],
  "project": {
    "globalInvariants": [
      "No account is persisted before validate_access grants access",
      "Account usernames are globally unique"
    ],
    "name": "account-onboarding",
    "summary": "Email + username sign-up, access validation, unique account creation, and dashboard routing."
  },
  "schemaVersion": 1
}
```

---

## 2. Compiled Output A: `spec/flows/user-signup.psl`

```psl
-- GENERATED FROM .verbinal-code/architecture.json — DO NOT HAND-EDIT
-- Edit nodes/edges in Verbinal Code Blueprint Mode or via MCP, then compile_blueprint.

FLOW user_signup
  TRIGGER: User submits email and username

  STEPS:
    1. entry_signup     -- [△ entry]    User enters email and username -> SignupRequest
    2. validate_access  -- [▭ process]  Validate policy & grant access or deny -> ValidatedIdentity
    3. account_store    -- [⌭ store]    Create account with unique username & email -> AccountCreationOutcome
    4. route_dashboard  -- [◇ decision] Route Granted -> Load Dashboard | Denied/Error -> Feedback View

  ERROR AT step 1: InputError -> Display inline form validation message
  ERROR AT step 2: AccessDeniedError -> Reject request and explain denial reason
  ERROR AT step 3: DuplicateAccountError -> Prompt user to choose a different unique username or sign in

  INVARIANT: No account is persisted before validate_access grants access
  INVARIANT: Account usernames are globally unique
END FLOW
```

---

## 3. Compiled Output B: `spec/interfaces/contracts.psl`

```psl
-- GENERATED FROM .verbinal-code/architecture.json — DO NOT HAND-EDIT

MODULE contracts
  LAYER: shared
  EXPORTS: SignupRequest, ValidatedIdentity, AccountCreationOutcome,
           AccessValidator, AccountRepository, DashboardRouter
---

RECORD SignupRequest:
  email    : Text
  username : Text
END RECORD

INTERFACE AccessValidator
  FUNCTION validate(request: SignupRequest) -> ValidatedIdentity
    SUMMARY: Validate email and username and grant or deny access.
    REQUIRES: request.email and request.username are syntactically normalized
    ENSURES: returns Granted(ValidatedIdentity) OR Denied(reason) explicitly
    THROWS: AccessDeniedError WHEN policy denies access for this email/username
END INTERFACE

INTERFACE AccountRepository
  FUNCTION createAccount(identity: ValidatedIdentity) -> AccountCreationOutcome
    SUMMARY: Create and persist an account with a unique username and email.
    REQUIRES: identity has passed validate_access policy
    ENSURES: Persisted Account has a unique username and unique email
    THROWS: DuplicateAccountError WHEN username or email already exists in store
END INTERFACE
```

---

## 4. Compiled Output C: Sample Module Spec (`spec/modules/03-account-store.psl`)

```psl
-- GENERATED FROM .verbinal-code/architecture.json — DO NOT HAND-EDIT
-- SHAPE: ⌭ store (Cylinder) | LAYER: domain

MODULE account_store
  LAYER: domain
  USES: contracts.ValidatedIdentity, contracts.AccountCreationOutcome
  EXPORTS: Account, createAccount
  IMPLEMENTS: contracts.AccountRepository
---

ENTITY Account
  PRIMARY KEY: id
  id        : UUID       [primary_key]
  username  : Text       [unique, non_empty]
  email     : Text       [unique, non_empty]
  createdAt : Timestamp  [non_empty]
  INDEX: username, email
  INVARIANT: No two accounts may share the same case-insensitive username or email
END ENTITY

EXCEPTION DuplicateAccountError
  MESSAGE: "An account with this username or email already exists."
END EXCEPTION

REPOSITORY AccountStore
  ENTITY: Account

  QUERY createAccount(identity: ValidatedIdentity) -> AccountCreationOutcome
    SUMMARY: Create and persist a new account guaranteeing a unique username and email.
    REQUIRES: identity has passed validate_access policy
    ENSURES: Persisted Account has a unique username and unique email
    THROWS: DuplicateAccountError WHEN username or email already exists in store
  END QUERY
END REPOSITORY
```

---

## 5. Compiled Output D: MCP `BuildPacket` Served to External AI Agents

When an external AI coding agent later connects via MCP and calls `get_build_packet(nodeId: "account_store")`, Verbinal Code returns one crisp, self-contained JSON payload:

```json
{
  "nodeId": "account_store",
  "order": 3,
  "of": 4,
  "shape": {
    "id": "store",
    "displayName": "Store",
    "pslConstructs": ["ENTITY", "REPOSITORY", "CONFIG", "INVARIANT"]
  },
  "roleSystemPrompt": "ROLE: Persistence & Identity Store Node (PSL: ENTITY, REPOSITORY, CONFIG, INVARIANT)... [full mandate from Chapter 02]",
  "userIntent": "Create and persist a new account guaranteeing a unique username and email.",
  "globalInvariants": [
    "No account is persisted before validate_access grants access",
    "Account usernames are globally unique"
  ],
  "pslSpecPath": "spec/modules/03-account-store.psl",
  "pslSpec": "...full compiled PSL text...",
  "upstreamContracts": [
    { "from": "validate_access", "interface": "AccountRepository.createAccount(identity: ValidatedIdentity)" }
  ],
  "downstreamContracts": [
    { "to": "route_dashboard", "payload": "AccountCreationOutcome" }
  ],
  "dependencyRules": [
    "ALLOWED incoming from: validate_access",
    "FORBIDDEN outgoing to: entry_signup, route_dashboard, any view/outer module"
  ],
  "acceptanceTests": [
    "Creates an Account with unique username and email and returns AccountCreationOutcome",
    "Throws DuplicateAccountError when username already exists (case-insensitive)",
    "Throws DuplicateAccountError when email already exists (case-insensitive)",
    "Contains zero imports of UI or HTTP boundary modules"
  ]
}
```
