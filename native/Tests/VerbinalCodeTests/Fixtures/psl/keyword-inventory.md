# PSL Keyword Inventory

> Complete reference of ~130 keywords organized by phase.
> Status: **Existing** = carried from original pseudocode, **New** = introduced by PSL, **Formalized** = existed informally.

---

## Phase 1: Module System & Type Algebra (~17 keywords)

### Module Boundary

| Keyword | Syntax | Purpose | Status |
|---------|--------|---------|--------|
| `MODULE` | `MODULE name` | Declare module identity | New |
| `LAYER` | `LAYER: tier` | Assign architectural tier | New |
| `USES` | `USES: module.symbol, ...` | Declare external dependencies | New |
| `EXPORTS` | `EXPORTS: symbol, ...` | Declare public API | New |
| `IMPLEMENTS` | `IMPLEMENTS: InterfaceName` | Declare interface conformance | New |

### Type Definitions

| Keyword | Syntax | Purpose | Status |
|---------|--------|---------|--------|
| `TYPE` | `TYPE Name = definition` | Type alias or union | Existing |
| `RECORD` | `RECORD Name:` ... `END RECORD` | Product type (struct) | Existing |
| `ENUM` | `ENUM Name = A \| B \| C` | Closed set of symbolic values | New |
| `\| VARIANT` | `\| VariantName { fields }` | Discriminated union variant | New |
| `TABLE` | `TABLE Name:` ... `END TABLE` | Constant lookup table | Existing |
| `CONSTANT` | `CONSTANT name = value` | Named constant value | Formalized |

### Type Modifiers & Collections

| Keyword | Syntax | Purpose | Status |
|---------|--------|---------|--------|
| `?` | `Type?` | Optional (= `Type or NULL`) | New |
| `or` | `Text or NULL` | Union of types | Existing |
| `List of` | `List of Type` | Ordered collection | Existing |
| `Map<K, V>` | `Map<Text, Number>` | Key-value mapping | Existing |
| `Set of` | `Set of Type` | Unique collection | New |
| `<T>` | `<T>`, `<K, V>` | Generic type parameters | New |

---

## Phase 2: Functions, Contracts & Control Flow (~28 keywords)

### Function Structure

| Keyword | Syntax | Purpose | Status |
|---------|--------|---------|--------|
| `FUNCTION` | `FUNCTION name(params) -> Type` | Declare behavior unit | Formalized |
| `END FUNCTION` | | Close function block | Existing |
| `SUMMARY` | `SUMMARY: text` | One-line description | New |
| `DETAIL` | `DETAIL:` ... `END DETAIL` | Implementation block | New |
| `REQUIRES` | `REQUIRES: condition` | Precondition | New |
| `ENSURES` | `ENSURES: condition` | Postcondition | New |
| `THROWS` | `THROWS: ErrorType WHEN condition` | Named error condition | New |
| `EXAMPLES` | `EXAMPLES:` ... | Input/output test pairs | New |

### Assignment & Invocation

| Keyword | Syntax | Purpose | Status |
|---------|--------|---------|--------|
| `SET` | `SET var TO expr` | Assignment | Existing |
| `APPEND` | `APPEND item TO list` | Collection addition | Existing |
| `CALL` | `CALL func(args)` | Function invocation | Existing |
| `AWAIT` | `AWAIT expr` | Async wait | Existing |
| `RETURN` | `RETURN value` | Function exit | Existing |

### Branching

| Keyword | Syntax | Purpose | Status |
|---------|--------|---------|--------|
| `IF` | `IF cond THEN` | Conditional branch | Existing |
| `ELSE IF` | `ELSE IF cond THEN` | Alternative branch | Existing |
| `ELSE` | `ELSE` | Default branch | Existing |
| `END IF` | | Close branching block | Existing |
| `MATCH` | `MATCH value WITH` | Pattern matching on unions | New |
| `\| variant ->` | `\| RANGE -> body` | Match arm | New |
| `END MATCH` | | Close match block | New |

### Iteration

| Keyword | Syntax | Purpose | Status |
|---------|--------|---------|--------|
| `FOR EACH` | `FOR EACH item IN collection DO` | Iterate over collection | Existing |
| `END FOR` | | Close loop | Existing |
| `WHILE` | `WHILE cond DO` | Conditional loop | Existing |
| `END WHILE` | | Close while loop | Existing |

### Error Handling

| Keyword | Syntax | Purpose | Status |
|---------|--------|---------|--------|
| `TRY` | `TRY` | Begin protected block | Existing |
| `CATCH` | `CATCH ErrorType` | Catch named error | Formalized |
| `FINALLY` | `FINALLY` | Always-run cleanup | Existing |
| `END TRY` | | Close error handling | Existing |

---

## Phase 3: Pattern Templates (~3 keywords)

| Keyword | Syntax | Purpose | Status |
|---------|--------|---------|--------|
| `PATTERN` | `PATTERN name<Params>(...) -> Type` | Parameterized reusable logic | New |
| `END PATTERN` | | Close pattern block | New |
| `APPLIES` | `APPLIES pattern WITH param = value` | Instantiate a pattern | New |

---

## Phase 4: Reactive Component Model (~19 keywords)

### Component Structure

| Keyword | Syntax | Purpose | Status |
|---------|--------|---------|--------|
| `COMPONENT` | `COMPONENT Name(Props)` | Declare UI component | Formalized |
| `END COMPONENT` | | Close component | New |
| `PROPS` | `PROPS:` block | Declare component inputs | Formalized |
| `STATE` | `STATE var : Type = default` | Reactive state variable | Existing |
| `CONTEXT` | `CONTEXT { vars } FROM Provider` | Inject shared context | New |

### Computation & Effects

| Keyword | Syntax | Purpose | Status |
|---------|--------|---------|--------|
| `DERIVED` | `DERIVED var FROM [deps]:` | Memoized computation | New |
| `EFFECT` | `EFFECT ON [deps] DO:` | Side effect on dependency change | New |
| `CLEANUP` | `CLEANUP:` (inside EFFECT) | Teardown logic | New |
| `LIFECYCLE MOUNT` | `LIFECYCLE MOUNT:` | Run once on mount | New |

### Event Handling

| Keyword | Syntax | Purpose | Status |
|---------|--------|---------|--------|
| `HANDLER` | `HANDLER handleX(params):` | Named event handler | New |
| `END HANDLER` | | Close handler | New |
| `EMIT` | `EMIT callback(data)` | Invoke parent callback | Existing |

### Rendering

| Keyword | Syntax | Purpose | Status |
|---------|--------|---------|--------|
| `RENDER` | `RENDER:` | Declare UI tree | Existing |
| `WHEN` | `WHEN condition ->` | Conditional rendering | New |
| `SLOT` | `SLOT name` | Named content injection point | New |
| `FOR EACH ... RENDER` | `FOR EACH item RENDER:` | List rendering | Formalized |

### Async UI State

| Keyword | Syntax | Purpose | Status |
|---------|--------|---------|--------|
| `ASYNC_STATE` | `ASYNC_STATE name : idle \| loading \| success \| error` | Async status tracking | New |

---

## Phase 5: Architecture, Flows & Infrastructure (~12 keywords)

| Keyword | Syntax | Purpose | Status |
|---------|--------|---------|--------|
| `INTERFACE` | `INTERFACE Name` ... `END INTERFACE` | Behavioral contract | New |
| `FLOW` | `FLOW name` ... `END FLOW` | End-to-end data flow | New |
| `TRIGGER` | `TRIGGER:` (inside FLOW) | What initiates the flow | New |
| `STEPS` | `STEPS:` (inside FLOW) | Ordered sequence | New |
| `ERROR AT` | `ERROR AT step:` | Error branch in flow | New |
| `CANCEL AT` | `CANCEL AT step:` | Cancellation branch | New |
| `INVARIANT` | `INVARIANT: condition` | System-wide truth | New |
| `ROUTE` | `ROUTE name` ... `END ROUTE` | API endpoint | New |
| `METHOD` | `METHOD: GET/POST/...` | HTTP method | New |
| `PATH` | `PATH: /api/...` | URL path | New |
| `MIDDLEWARE` | `MIDDLEWARE: [list]` | Route middleware | New |
| `STREAM` | `STREAM:` | Streaming response | New |

---

## Phase 6: Documentation & Style (~2 keywords + conventions)

| Keyword | Syntax | Purpose | Status |
|---------|--------|---------|--------|
| `NOTE` | `NOTE: text` | Contextual annotation | Existing |
| `--` | `-- comment` | Inline comment | Existing |

Plus: file template, section ordering rules, naming conventions, indentation rules.

---

## Phase 7: Backend Service Model (~68 keywords)

### 7A: Foundation

| Keyword | Syntax | Purpose |
|---------|--------|---------|
| `SERVICE` / `END SERVICE` | `SERVICE Name` | Business logic unit with DI |
| `SCOPE` | `SCOPE: singleton/request/transient` | Lifecycle scope |
| `CONFIG` / `END CONFIG` | `CONFIG Name` | Typed environment configuration |
| `SOURCE` | `SOURCE: environment, configmap(...)` | Config source |
| `ENTITY` / `END ENTITY` | `ENTITY Name` | Persistent data model |
| `PRIMARY KEY` | `PRIMARY KEY: field` | Entity identity |
| `RELATION` | `RELATION: type(Target)` | Entity relationships |
| `INDEX` | `INDEX: fields` | Database indexes |
| `EXCEPTION` / `END EXCEPTION` | `EXCEPTION Name` | Typed error with HTTP status |
| `HTTP_STATUS` | `HTTP_STATUS: 404` | Exception → HTTP mapping |

### 7B: HTTP & Security

| Keyword | Syntax | Purpose |
|---------|--------|---------|
| `MIDDLEWARE` / `END MIDDLEWARE` | `MIDDLEWARE Name` | Request/response interceptor |
| `PIPELINE` | `PIPELINE: [middleware list]` | Ordered middleware chain |
| `AUTH SCHEME` / `END AUTH SCHEME` | `AUTH SCHEME Name` | Authentication strategy |
| `GUARD` | `GUARD: condition` | Authorization check |
| `RATE_LIMIT` | `RATE_LIMIT: spec` | Rate limiting |
| `CORS` | `CORS: config` | Cross-origin configuration |
| `VALIDATE` | `VALIDATE: schema` | Request validation |
| `REQUEST_BODY` | `REQUEST_BODY: Type` | Typed request body |
| `RESPONSE` | `RESPONSE: status -> Type` | Typed response mapping |

### 7C: Data & Integration

| Keyword | Syntax | Purpose |
|---------|--------|---------|
| `REPOSITORY` / `END REPOSITORY` | `REPOSITORY Name` | Data access layer |
| `QUERY` | `QUERY: dialect` | Database query |
| `EXTERNAL SERVICE` / `END EXTERNAL SERVICE` | `EXTERNAL SERVICE Name` | Third-party integration |
| `TRANSACTION` | `TRANSACTION: read-write/read-only` | Transaction boundary |
| `CIRCUIT_BREAKER` | `CIRCUIT_BREAKER: config` | Fault tolerance |
| `MAPPER` / `END MAPPER` | `MAPPER Name` | DTO ↔ Entity transformation |
| `MAP_FIELD` | `MAP_FIELD: source -> target` | Field mapping rule |

### 7D: Lifecycle & Operations

| Keyword | Syntax | Purpose |
|---------|--------|---------|
| `STATE MACHINE` / `END STATE MACHINE` | `STATE MACHINE Name` | Finite state machine |
| `TRANSITION` | `TRANSITION: from -> to WHEN condition` | State transition rule |
| `JOB` / `END JOB` | `JOB Name` | Scheduled/async task |
| `SCHEDULE` | `SCHEDULE: cron/interval` | Job schedule |
| `HEALTH` / `END HEALTH` | `HEALTH Name` | Health check endpoint |
| `RETRY POLICY` / `END RETRY POLICY` | `RETRY POLICY Name` | Retry configuration |
| `LOG` | `LOG level: message` | Structured logging |
| `AUDIT_EVENT` | `AUDIT_EVENT: type` | Audit trail entry |

### 7E: Infrastructure Extensions

| Keyword | Syntax | Purpose |
|---------|--------|---------|
| `COMMAND` / `END COMMAND` | `COMMAND Name` | CLI command / system command |
| `PARALLEL FOR EACH` | `PARALLEL FOR EACH item IN collection DO` | Concurrent iteration |
| `CLI` / `END CLI` | `CLI Name` | Command-line interface spec |
| `LIFECYCLE SERVER` | `LIFECYCLE SERVER:` | Server startup/shutdown hooks |
| `METRICS` | `METRICS: spec` | Observability metrics |
| `RESOURCE_POOL` | `RESOURCE_POOL: config` | Thread/connection pool |

---

## Keyword Count Summary

| Phase | New | Formalized | Existing | Total |
|-------|-----|-----------|----------|-------|
| 1 — Modules & Types | 8 | 1 | 8 | 17 |
| 2 — Functions & Control | 8 | 2 | 18 | 28 |
| 3 — Patterns | 3 | 0 | 0 | 3 |
| 4 — Reactive Components | 12 | 3 | 4 | 19 |
| 5 — Architecture | 12 | 0 | 0 | 12 |
| 6 — Style | 0 | 0 | 2 | 2 |
| 7 — Backend | ~68 | 0 | 0 | ~68 |
| **Total** | **~111** | **6** | **32** | **~149** |
