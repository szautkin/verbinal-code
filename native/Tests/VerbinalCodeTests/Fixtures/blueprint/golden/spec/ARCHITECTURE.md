<!-- GENERATED FROM .verbinal-code/architecture.json · sha256:35d8ccf5155f -->
<!-- Edit the blueprint (Verbinal Code, or its MCP tools), then compile_blueprint. A hand edit here is kept: the next compile leaves this file alone. -->

# account-onboarding

Email + username sign-up, access validation, unique account creation, and dashboard routing.

## 5W+1H

- **What:** Email + username sign-up, access validation, unique account creation, and dashboard routing.
- **Who starts it:** Sign-Up Entry (`entry_signup`)
- **Where it lives:** application: `route_dashboard`, `validate_access`; domain: `account_store`; outer: `entry_signup`
- **When:** User Sign-Up & Dashboard Entry — User submits email and username
- **Why it holds:** 2 invariants (below)
- **How it is built:** 4 parts, foundation first: `account_store` → `route_dashboard` → `validate_access` → `entry_signup` ([IMPLEMENTATION_PLAN.md](IMPLEMENTATION_PLAN.md))

## The chain

```mermaid
flowchart LR
    entry_signup[/"△ Sign-Up Entry"\]
    validate_access["▭ Validate & Grant Access"]
    account_store[("⌭ Account Store")]
    route_dashboard{"◇ Load Dashboard Router"}
    entry_signup -->|"SignupRequest"| validate_access
    validate_access -->|"ValidatedIdentity"| account_store
    account_store -.->|"AccountCreationOutcome"| route_dashboard
```

Solid arrows are calls (the caller depends on what it calls); dotted arrows hand a result on; ↺ is a meant loop.

## Parts

| Part | Role | Layer | What it must do | Spec |
|---|---|---|---|---|
| `entry_signup` Sign-Up Entry | △ Entry | outer | User enters their email and username to request access and create an account. | [modules/entry_signup.psl](modules/entry_signup.psl) |
| `validate_access` Validate & Grant Access | ▭ Process | application | Validate the email and username against access policy and decide whether to grant access or not. | [modules/validate_access.psl](modules/validate_access.psl) |
| `account_store` Account Store | ⌭ Store | domain | Create and persist a new account guaranteeing a unique username and email. | [modules/account_store.psl](modules/account_store.psl) |
| `route_dashboard` Load Dashboard Router | ◇ Decision | application | If access is granted and account is created, load the dashboard; otherwise route to the appropriate denial or conflict view. | [modules/route_dashboard.psl](modules/route_dashboard.psl) |

## Invariants

- No account is persisted before validate_access grants access
- Account usernames are globally unique

## Dependency rules

Worked out from the roles and the wires; Verbinal Code checks them once code exists (`check_dependencies`).

- **Forbidden:** tag:bp-entry → tag:bp-store — an entry never depends on a store (its role)
- **Forbidden:** tag:bp-process → tag:bp-entry — a process never depends on an entry (its role)
- **Forbidden:** tag:bp-store → tag:bp-entry — a store never depends on an entry (its role)
- **Allowed:** tag:entry_signup → tag:validate_access — entry_signup calls validate_access (SignupRequest)
- **Allowed:** tag:route_dashboard → tag:account_store — route_dashboard reads what account_store hands on (AccountCreationOutcome)
- **Allowed:** tag:validate_access → tag:account_store — validate_access calls account_store (ValidatedIdentity)
- **Forbidden:** tag:blueprint → tag:blueprint — not on the chain — wire the parts, or change the blueprint
