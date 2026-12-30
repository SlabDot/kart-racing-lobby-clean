# Client UI architecture

`docs/ui-system.md` owns where a screen is and whether it is shown. This owns everything inside one:
how a controller finds its widgets, fills a list, wires a button, and decides when to repaint.

## The audit

154 UI-touching modules under `StarterPlayerScripts/Controllers`, 108k LOC. Counted, not estimated.

| Gap | Measured | Cost |
| --- | --- | --- |
| widget lookup | 212 `FindFirstChild(name, true)` | each walks the whole subtree; a container holds ~2000 nodes |
| class filters | 1149 `:IsA(...)`, most inside a `GetDescendants` loop in a *refresh* | the same walk again, per repaint |
| lists | destroy-then-clone rebuild in every list panel but one | throws away bindings, gradients and images, then re-asks for them |
| screen acquisition | 33 files on `UI.wait`, 4 on `UI.observe` | `UI.observe` is already the documented default; a `wait` that misses bills its timeout to every controller behind it |
| button wiring | 145 `Activated:Connect`, 1 of them tracked | the other 144 outlive the widget |
| repaint gating | 46 refresh paths, 16 check visibility | 30 panels repaint while closed |
| hover | 22 on `MouseEnter`/`MouseLeave`, 25 on `GuiState` | the raw signals miss fast edges |
| file size | 11 panels over 900 LOC, one at 1648 | soft target is 300 |

**The traversal is the cost, not the test.** `IsA` is a cheap C call over an inheritance chain. The
expense is `GetDescendants()` on a 2000-node container, repeated. The rule is *no traversal after
bind*, not *no `IsA`*.

`LeaderboardTabsController` already pools rows, keys them, caches their widgets and repaints
idempotently. It is the fastest list in the game. The framework below is that file generalised — this
is extraction, not invention.

## The stack

| Layer | Module | Answers |
| --- | --- | --- |
| 0 | StarterGui | what it looks like (Studio, never code) |
| 1 | `Shared/UI` | where the screen is, whether it is shown |
| 2 | `Shared/MenuManager` | which panel is open |
| 3 | `Shared/Panel` | when to repaint, and what to tear down |
| 4 | `Shared/View` | which widget |
| 5 | `Shared/ListView` | which rows |
| 6 | `Shared/Button` | what a press does |
| 7 | `Shared/UIAnim` | how it moves |
| 8 | the controller | what it means, and nothing else |

Layers 3, 4, 5 and 6 did not exist, so all 154 modules wrote their own. That is the whole of the
problem.

## The framework

**`Panel`** — a screen's lifecycle. Binds on appear, repaints only when visible and dirty, tears down
on disappear.

```lua
local panel = Panel.new("PlayMenu", {
	schema = { title = "Header/Title", grid = "GamemodesHolder" },
	bind = function(w, root) end,
	paint = function(w) end,
})
panel.invalidate()
```

`bind` runs once per instance (`ResetOnSpawn` hands back a new one). `paint` runs when the panel is
both dirty and on screen; a data push while it is closed sets the flag and nothing else. Built on
`UI.observe`, so the 33 `UI.wait` call sites migrate by deletion.

**`View`** — bind once, hold the result. One traversal answers a whole schema.

```lua
local w = View.bind(root, {
	title  = "Header/Title",  -- a path: two child lookups, no search, and it names the namesake
	icon   = "Icon",          -- a name: found in the single traversal
	locked = "Locked?",       -- optional; anything else warns when absent
})
```

An ambiguous name warns with the count instead of silently returning the wrong node — a `UIGradient`
named `Equip` once shadowed the Equip button, leaving it visible and dead. Reading a key that is not
in the schema errors, because otherwise a typo and a missing widget both read as `nil`.

`View.classes(root, "ImageLabel")` gives a snapshot captured at bind. Bind time only — the class of an
authored node does not change.

**`ListView`** — keyed, pooled rows.

```lua
local rows = ListView.new(scroll, template, { key = function(e) return e.userId end })
rows.render(entries, function(row, entry, index) end)
```

Survivors are reused in place, leavers are parked not destroyed. Without `key` rows are keyed by
position, so inserting at the top repaints everything below it.

**`Button`** — a press, with the teardown attached.

```lua
Button.bind(w.buy, function() end, { sound = "click", debounce = 0.25 })
```

Connects through `Conns`, so it dies with the widget; hover goes through `GuiState`, not
`MouseEnter`.

## The rules

1. A controller gets its screen through `Panel` or `UI.observe`. Never `UI.wait` — it blocks the
   shared Init chain, and `ResetOnSpawn` invalidates whatever it resolved.
2. Widgets are bound once, in one schema, at the top. No `FindFirstChild(name, true)` after that.
3. No traversal in a repaint. Collect classes at bind.
4. Lists are keyed and pooled, never rebuilt.
5. Rows are ordered with `LayoutOrder` and placed by a layout. Never write `Position` to place a row.
   The exception is a windowed list, where the pool is deliberately out of tree order.
6. `CanvasSize` is written from the layout, not left to `AutomaticCanvasSize` — with scale-sized
   children the automatic canvas feeds its own measurement and settles at about half the list.
7. A `UIListLayout` re-solves on every child add and every `LayoutOrder` write. For a churn of tens of
   rows pass `detach = true`; opt-in, because a detached `ScrollingFrame` reads `AbsoluteSize` as zero
   inside `paint`.
8. Every connection to a signal on a widget goes through `Conns`.
9. A closed panel does not repaint.

Lifecycle stays `:Init()` / `:Start()` with a colon — that is the loader's contract, and the 94
controllers using it are correct. The "no `:method`" rule applies to module APIs, which the
framework follows.

## The plan

Each phase is independently shippable and independently revertable.

| Phase | Work | Done when |
| --- | --- | --- |
| 1 | build `View`, `ListView`, `Button`, `Panel` | smoke-tested against authored art in Studio |
| 2 | migrate the four heaviest panels | `GridSelector`, `RankedController`, `GarageHud`, `StockShopController` |
| 3 | convert the 33 `UI.wait` call sites to `Panel`/`UI.observe` | boot no longer pays a missed timeout |
| 4 | route the 144 untracked `Activated` handlers through `Button` | `Conns.census()` stops climbing |
| 5 | split what is still over 1000 LOC | `SettingsController`, `RankedController`, `ExclusiveShopController`, `StockShopController`, `InviteFriendsController` |

Per panel, phase 2 is: replace the deep lookups with one `View.bind`; lift `GetDescendants` filters
out of the refresh into `View.classes`; replace the rebuild with a `ListView` whose paint is
idempotent; wrap the whole thing in a `Panel`. What is left is behaviour.

## Not built, on purpose

- **No reactive framework.** The art is authored in Studio and Rojo does not own it. These layers bind
  to authored art; they never build it.
- **No state store.** `ReplicaClient` and `PlayerState` already own client state.
- **No styling layer.** Colour and gradient live in the design, where an artist can change them.
