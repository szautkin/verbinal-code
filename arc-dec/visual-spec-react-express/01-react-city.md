# React City: Components, Hooks, State, Context, Store

> Part of [README.md](README.md). Grammar: [../07-vision-visual-grammar-strata.md](../07-vision-visual-grammar-strata.md).

## 1. Components — the storefronts

| Aspect | Spec |
|---|---|
| **Form** | Archetype #4 storefront: one facade is a **screen** (can render a live miniature/wireframe of the component's output at high zoom). Height = LOC; footprint = props count + hooks count (coupling proxy). |
| **Stratum/connections** | Surface. **Roads = render composition**: parent renders child ⇒ a street from parent's port to child's door (JSX is a call — render edges *are* call edges, consistent with the grammar). Props flow with the road direction; callback props are marked as **return lanes** (two-way street striping). |
| **Detection** | Capitalized function returning JSX (tree-sitter: `jsx_element` in return position) or `extends React.Component`; export status from the symbol index. |
| **Boring mode** | Component tree (the React DevTools tree, statically derived), columns: props, hooks, state. |

- **Presentational vs container** needs no new shape: containers naturally show more risers (store taps, context taps, fetch beams); pure presentational components read as clean storefronts with only road connections — the *plumbing density is the signal*.
- **Memoized components** (`React.memo`): awning over the door (calls may stop at the door if props unchanged). Runtime overlay: renders skipped at the awning are visible during replay.
- **Conditional rendering**: branches inside one storefront, not separate buildings; at runtime, unrendered children's roads are unlit.

## 2. Hooks

| Element | Visual | Detection |
|---|---|---|
| **`useState` / `useReducer`** | **Rooftop water tank** on the storefront (NYC-style). Tank count = state slots; tank activity (ripple) = state updates at runtime. Stateful ≠ impure *building* hue — state is a tank, not a chimney. | `useState`/`useReducer` call in component body |
| **`useEffect`** | **Chimney** on the storefront (it *is* the component's side-effect outlet); what the effect touches determines where the plume/beam goes (fetch → sky; subscription → filament; DOM → User-anchor shimmer). Cleanup = damper on the chimney. | `useEffect` call; effect body's sink classification from [../05](../05-vision-execution-flow-dx.md) |
| **Custom hook (`useXxx`)** | **Pump house** — a small infrastructure annex building in the Hooks commons (or attached to its only consumer if private). Components consuming it connect by **vertical riser**, not road. | Function named `/^use[A-Z]/` |
| **Hook call edges** | **Risers (vertical taps), never roads.** This is the React city's key de-cluttering rule: roads show *render structure*; risers show *capability taps*. Toggling the underground/X-ray view shows the riser network. | call graph, filtered by hook naming |

## 3. Context — water towers and service areas

| Aspect | Spec |
|---|---|
| **`createContext`** | A **water tower**: civic infrastructure, named, with the context's value type as its foundation slab. |
| **`<Provider>`** | The tower **serves a zone**: the provider's subtree is rendered as a subtly shaded **service area** on the ground (zones nest for nested providers). Tower placement: at the provider's position in the render hierarchy. |
| **`useContext` / `use(Context)`** | A **riser from the service line** into the consuming storefront, line colored to the tower. A consumer *outside* the service area (the classic missing-provider bug) renders as a **dry tap** — broken riser with a warning ping. This makes React's most common context bug *visible before runtime*. |
| **Runtime overlay** | Context value change = pulse propagating through the service area; storefronts that re-render flash their windows — context-driven render storms become literally visible. |
| **Detection** | `createContext()` assignment; Provider JSX element ⇒ zone = its statically-known subtree; `useContext(X)` calls. |
| **Boring mode** | Context list → providers → consumers, with "consumer outside provider" lint column. |

## 4. Store (Redux Toolkit / Zustand)

| Aspect | Spec |
|---|---|
| **The store** | **Central reservoir / power plant** in the Infrastructure zone — the city's biggest civic structure. One per Redux app; Zustand: several **neighborhood tanks** (one per `create()`). |
| **Slices / reducers** | **Treatment works** inside the plant compound: each slice a basin; reducer functions are buildings *within the compound* (pure — green glass, fittingly: reducers should be pure, and an impure reducer visibly grows a chimney = code smell rendered). |
| **Selectors (`useSelector`/`useStore`)** | **Metered taps**: risers from the reservoir's distribution line into consuming storefronts. Tap meter = selectivity (memoized selector = meter with regulator; unmemoized broad selector = wide-open pipe — over-subscription visible). |
| **Dispatch / actions** | **Message chutes** to the plant: a dispatch at runtime is a capsule traveling the chute; reducers process; the distribution network pulses to subscribed taps. The full Redux cycle is a watchable loop. |
| **Middleware (redux-thunk/saga)** | Annex on the plant where capsules may detour and emit sky beams (async effects) before settling — same checkpoint visual class as Express middleware ([03](03-express-city.md)), placed on the chute. |
| **Detection** | `configureStore`/`createSlice`/`create()(…)`; `useSelector`/`useDispatch`/store hooks. |
| **Boring mode** | Store → slices → actions/selectors → consumer components table. |

## 5. Event handling — where the User strikes

- User input arrives from the **User anchor (the sun)** in the sky: a click is a beam striking the storefront's **antenna** (the `onClick` handler — handlers on components are roof-mounted receivers, not separate buildings, unless extracted as named functions, in which case they are red hat-roof buildings connected by road).
- Handler → `dispatch`/state update/fetch chains follow as chute capsules, tank ripples, or sky beams — the *whole input→render cycle is one traceable journey* (worked example in [06-heaven-and-flows.md](06-heaven-and-flows.md)).

## 6. District layout within React city

- **Neighborhoods = routes** (see [02-react-router.md](02-react-router.md)).
- **Commons** = shared/design-system components (`components/ui`, imported by 3+ neighborhoods — promotion to Commons is automatic and visible: a building *relocating* to the commons is a refactor signal, one of the few sanctioned layout moves, animated as a building move during "urban renewal").
- **Infrastructure zone** = store, contexts' towers (unless provider-scoped to a neighborhood), api-client, query cache (React Query's cache = a purple reclaimed-water reservoir — it *is* a cache, per the APWA mapping).
- **Hooks commons** = shared custom hooks (pump houses).

## Open questions

- Show the render tree as roads (chosen here) vs as containment (buildings inside buildings)? Roads preserve one grammar for both cities; revisit after prototyping deep trees (a 15-deep render chain = a long street — maybe fine, streets are how cities work).
- React Query/SWR: each query = a tap on the purple cache reservoir + a sky beam on miss — needs a worked example.
- Are class components worth distinct treatment, or legacy-tooltip only? (Lean: tooltip only.)
