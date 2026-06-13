# Heaven & Flows: Sky Anchors and the End-to-End Journey

> Part of [README.md](README.md). Grammar: [../07 §6](../07-vision-visual-grammar-strata.md); flow model: [../05](../05-vision-execution-flow-dx.md).

## 1. The sky anchors for this stack

Fixed positions in the dome (stable landmarks — never re-laid-out):

| Anchor | Represents | Connects to | Detection |
|---|---|---|---|
| **The User (sun)** | Human input + what they see | Beams onto storefront antennas (clicks, keys); illuminates the active route ([02 §2](02-react-router.md)); render output shimmers back up | DOM event handlers; render roots |
| **Browser platform** | localStorage, IndexedDB, timers, geolocation, clipboard | Risers/beams from consuming components; `setTimeout`/`setInterval` = the **Clock face** sub-anchor | Web API call sites |
| **The HTTP arcs** | The frontend↔backend contract | Every `fetch`/axios call = an arc from a React-city pylon down onto an Express gate; **the arc bundle is the rendered API contract** — and each arc is typed if the shared DTO slab exists (untyped arc = visibly bare wire) | fetch/axios call sites ↔ route table matching (URL pattern join) |
| **MongoDB (cylinder)** | The database process | Bridge from the warehouse harbor ([04](04-mongoose-data.md)) | connection config |
| **Third-party APIs** | Stripe, S3, SendGrid, OAuth providers… one anchor each | Beams from the services that call them; OAuth = a **round-trip arc** touching User → provider anchor → callback gate | SDK/client call sites |
| **Telemetry sinks** | Sentry, Datadog, analytics | Green drains outfall here ([05 §3](05-types-underground.md)) | SDK init/call sites |
| **The Clock** | cron, schedulers, queues-with-delay | Scheduled beams onto job buildings ([03 §3](03-express-city.md)) | cron/queue registrations |
| **CI/CD + agents** | The builders ([../06](06-problem-definition-living-software-map.md)): agent activity, check runs | Construction effects on buildings; CI verdicts as weather *on specific buildings only* | hooks/webhooks per 06 §5 |

Anchor placement convention: **User over the React city; MongoDB and third-party services over the Express city; shared anchors (Clock, telemetry) on the meridian between them.** Beams' average direction therefore reads left-to-right = the request direction — the map's physics matches the system's.

## 2. The worked example: login, end to end

One user action, traced through every element class in this spec — the demo scenario for the prototype:

1. **Sun beam** → `LoginForm` storefront antenna (`onSubmit`) in the sunlit `/login` neighborhood.
2. Handler reads **rooftop tanks** (form state), runs the **zod slab** check locally (inspection emblem flashes at the storefront).
3. `api.login()` pylon fires an **HTTP arc** over the sky onto the `POST /api/auth/login` **gatehouse** opposite.
4. The request **vehicle** rolls the boulevard: `cors` booth → `express.json()` booth → **rate-limit barrier** → the gate's **inspection arch** (same zod slab, now server-side — one slab, two checkpoints, both cities).
5. **Controller workshop** → `AuthService` in the civic center; `bcrypt.compare` (a red trunk-main draw — CPU-heavy, visibly slow vehicle in replay).
6. `User` **warehouse** dock → **bridge beam** to the MongoDB cylinder → document returns.
7. JWT minted (yellow gas line tapped: `JWT_SECRET` — the secret's use is visible *in the flow*).
8. **Response beam** exits the gate, arcs back; the React **store reservoir** receives the dispatch capsule (`auth` slice basin fills); **context tower** (`AuthProvider`) pulses its service area.
9. Tram line fires: navigation to `/dashboard` — **the sunlight moves**. Subscribed taps pull; storefront windows flash as they re-render.
10. Green drain trickles to the telemetry anchor (`login_success` event).

Every hop is clickable to source; the whole journey is one replayable trace ([../05](05-vision-execution-flow-dx.md) values-on-edges: each hop carries the actual payload), and the static map shows the same route dimmed when no trace is loaded — confidence styling throughout.

## 3. Flow questions this stack-map answers at a glance

- *Which endpoints lack auth?* — gates without barrier booths (one orbit of the wall).
- *What can write to `users`?* — backward chop from the warehouse's inbound docks.
- *Which components break if `GET /api/users` changes shape?* — the arc's DTO slab lights its dependents in both cities.
- *Where do secrets flow?* — yellow lines + their consumers + which flows traverse them.
- *What did the agent change overnight, and did it touch the auth flow?* — Morning Briefing replay ([../06 §5](06-problem-definition-living-software-map.md)) with the login route pinned: construction effects intersecting the lit route are the review priorities.

## 4. Runtime modes

- **Day (static)**: geometry + confidence-dimmed edges; sun = current route in the dev's running app if connected, else neutral noon.
- **Night (trace/replay)**: lit windows = executing; vehicles/beams = the loaded trace (a test run, a `.cpuprofile`, a recorded session); Jaeger-style critical path = the one fully-lit route.
- **Agent layer** (either mode): scaffolding, worker sprites, fog per [../06](06-problem-definition-living-software-map.md).

## Open questions

- SSR/RSC variants of this stack would split the React city into server/client boroughs — out of scope for this spec, but the strata rule already handles it (server components' fetches don't arc through the public sky).
- Should the HTTP arcs render *through* the dome (great-circle) or as a straight bundle in a dedicated sky lane? Prototype both; legibility wins.
- Multi-environment (staging/prod anchors): one sky with environment as a dome "ring", or a scene switcher? (Lean: scene switcher; mixing environments in one sky invites misreading.)
