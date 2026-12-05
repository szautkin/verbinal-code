<!-- GENERATED FROM .verbinal-code/architecture.json · sha256:7fee4cb0c93b -->
<!-- Edit the blueprint (Verbinal Code, or its MCP tools), then compile_blueprint. A hand edit here is kept: the next compile leaves this file alone. -->

# Implementation plan — account-onboarding

Build in this order: each part after the parts it may depend on. Every part has a build packet (`get_build_packet`) with its role's full discipline, its contract and its acceptance checks.

## 0. Contracts — `spec/interfaces/contracts.psl`

The records and interfaces every part builds against: `AccountCreationOutcome`, `SignupRequest`, `ValidatedIdentity`, `AccountRepository`, `DashboardRouter`, `AccessValidator`.

## 1. `account_store` — Account Store (⌭ Store)

- **Spec:** `spec/modules/account_store.psl`
- **Role:** The data and its identity: an entity with its keys and invariants, behind a narrow repository.
- **Build:** Create and persist a new account guaranteeing a unique username and email.
- **Offers:** `AccountRepository.createAccount(identity: ValidatedIdentity) -> AccountCreationOutcome`
- **Code goes in:** — (bind it: `update_blueprint_node(boundPaths:)`)

**Done when:**
- [ ] Checks its precondition: identity has passed validate_access policy
- [ ] Ensures: Persisted Account has a unique username and unique email
- [ ] Raises DuplicateAccountError when username or email already exists in store
- [ ] Keeps: No two accounts may share the same case-insensitive username or email
- [ ] Refuses a second record with the same username
- [ ] Refuses a second record with the same email
- [ ] Imports nothing from entry_signup, route_dashboard, validate_access

## 2. `route_dashboard` — Load Dashboard Router (◇ Decision)

- **Spec:** `spec/modules/route_dashboard.psl`
- **Role:** Branching and routing: every outcome goes down a named branch — no silent fall-through.
- **Build:** If access is granted and account is created, load the dashboard; otherwise route to the appropriate denial or conflict view.
- **Offers:** `DashboardRouter.route(outcome: AccountCreationOutcome) -> RouteDashboardOutcome`
- **Code goes in:** — (bind it: `update_blueprint_node(boundPaths:)`)

**Done when:**
- [ ] Ensures: Granted + created account routes to Dashboard; denied/error routes to ErrorState
- [ ] Every input reaches exactly one outcome: GrantedDashboard, AccessDeniedView, DuplicateAccountPrompt
- [ ] Imports nothing from entry_signup, validate_access

## 3. `validate_access` — Validate & Grant Access (▭ Process)

- **Spec:** `spec/modules/validate_access.psl`
- **Role:** Business rules, validation and policy: pure where it can be, every outcome a typed result.
- **Build:** Validate the email and username against access policy and decide whether to grant access or not.
- **Offers:** `AccessValidator.validate(request: SignupRequest) -> ValidatedIdentity`
- **Uses:** `AccountRepository`
- **Code goes in:** — (bind it: `update_blueprint_node(boundPaths:)`)

**Done when:**
- [ ] Checks its precondition: request.email and request.username are syntactically normalized
- [ ] Ensures: returns Granted(ValidatedIdentity) OR Denied(reason) explicitly
- [ ] Raises AccessDeniedError when policy denies access for this email/username
- [ ] Keeps: Never grants access to blocked domains or malformed identities
- [ ] Imports nothing from entry_signup, route_dashboard

## 4. `entry_signup` — Sign-Up Entry (△ Entry)

- **Spec:** `spec/modules/entry_signup.psl`
- **Role:** Where input enters the system: a form, a route, a command or an event — parsed into a typed record.
- **Build:** User enters their email and username to request access and create an account.
- **Uses:** `AccessValidator`
- **Code goes in:** — (bind it: `update_blueprint_node(boundPaths:)`)

**Done when:**
- [ ] Checks its precondition: email is present
- [ ] Checks its precondition: username is present
- [ ] Ensures: email is trimmed and lowercased
- [ ] Ensures: username is trimmed and non-empty
- [ ] Raises InputError when email or username syntax is invalid
- [ ] Imports nothing from account_store, route_dashboard

