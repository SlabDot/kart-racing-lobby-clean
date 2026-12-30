# Client UI system

Three modules own the screen. Everything else asks them.

| Module | Owns |
| --- | --- |
| `Controllers/Shared/UI` | where a screen IS (lookup), and whether it is SHOWN (policies + exclusive contexts) |
| `Controllers/Shared/MenuManager` | which panel is OPEN — grouping, keys, blur, movement lock, per-panel contexts |
| `Controllers/Shared/UIAnim` | how it moves (springs; see `docs/responsive-ui.md` for how it sizes) |

Layout lives in Studio (`StarterGui`), behaviour lives here.

## How StarterGui is arranged

Four ZONE folders, and within each the screens sit in z-band order. The folders are flattened up to
PlayerGui at boot, so they are an Explorer convenience and **never** load-bearing — every lookup is by
name. Any Folder under StarterGui is treated as a zone folder; there is no name list to be left off.

| Folder | Screens (DisplayOrder) |
| --- | --- |
| `Lobby/` | `ModalBackgrounds`(-1000) `LobbyUI`(-1) `Leaderboard`(0) `KartsGarage`(8), plus the `LeaderboardDisplay` SurfaceGui |
| `Match/` | `MatchTop`(30) `Actions`(30) `MatchUI`(30) `OtherPlayers`(30) `WinPanel`(60) `HitVignette`(90) |
| `Shared/` | `SharedUI`(35) `ModalUI`(41) `Notice`(150) `ZoneCover`(1e6) |
| `Debug/` | `DebugUI`(100) |

A **container** (`UI.Containers`) carries its HUDs as top-level Frames, each named exactly as its old
standalone ScreenGui was, and stays `Enabled` — the Frames drive their own `Visible` and an exclusive
context hides them individually. Everything else is one unit. Two screens exist purely because
`ScreenInsets` is per-ScreenGui and they need a different answer: `MatchTop` (the lap block sits in the
topbar strip) and `OtherPlayers` (edge-pinned rear markers).

**Every full-bleed background is a frame in `ModalBackgrounds`** — one screen for all of them, at
DisplayOrder -1000. Each frame has exactly ONE owner: `ModalBackdrop` drives the ones a `MenuDef`
names (`GreenBackground` by default), a `UI.Huds` policy drives the rest (`GarageBackground`). Adding
a look is a new frame in there, not a new screen. The screen itself stays `Enabled` and is whitelisted
by name in any exclusive context that needs a backdrop — never blanked per-frame, or one owner's
whitelist entry silently takes another owner's art down with it.

`UI.get(name)` / `UI.wait(name)` / `UI.observe(name, fn)` find either kind by name — never walk the
folders yourself.

### When a name is not unique

`UI.get` is a recursive name search and makes **no promise** about which namesake it returns. When a
name appears twice, resolve through the container instead — `UI.wait("ModalUI"):FindFirstChild(...)` —
as `CountdownController`, `InviteFriendsController` and `RematchBarController` each do. `UI.audit()`
runs once at boot and warns with the count for every ambiguous name it is asked about, and for every
policy/whitelist entry that has no instance at all.

### Which lookup to use

| | |
|---|---|
| `UI.get(name)` | it's there now, or it isn't. No waiting. |
| `UI.observe(name, onAppear)` | **the default for a controller.** Never blocks; runs again on a re-copy. |
| `UI.wait(name, timeout)` | only when the next line genuinely cannot run without it. |

`UI.observe` returns a disconnect, and `onAppear` may return a cleanup run when that instance goes
away — the [Streamable](https://sleitnick.github.io/RbxUtil/api/Streamable/) `observeChild` shape,
because appearing and disappearing is the honest model for authored UI.

Two reasons it is the default:

- **The Init chain is shared.** The loader runs every controller's `Init()` synchronously, one after
  another, so a `UI.wait` that misses charges its *whole* timeout to every controller behind it — and
  to the boot overlay, which holds until the loader finishes. Two deleted GUIs (`ShopPanel`,
  `TrainingButton`) were costing twenty seconds of every join between them this way.
- **`ResetOnSpawn` hands the screen back as a NEW instance.** A controller that resolved once writes
  to the destroyed one forever after; `seenScreens` can only warn about it. An observer re-binds.

`UI.wait` no longer sits out its full timeout for a screen that will never come: once the authored
StarterGui batch has landed, a name still missing is missing for good, so it gives 0.75s of slack and
then returns `nil` with a warning naming the screen.

**"Landed" means every container, not the first one.** The copy is one batch but it is not one frame:
the containers replicate in Explorer order and the heavy ones trail badly — `SharedUI` and `ModalUI`
carry ~2000 descendants each and are the *last* two. Keying the batch off the first container to
arrive (`LobbyUI`, ~4th) declared their children missing while they were still in flight, and the
warning is a one-way door: the controller is disabled for the rest of the session. `AbilityBar`,
`CurrencyHUD`, `GamemodeHolder` and `GiftingFrame` were all being lost this way on slow joins — four
screens that exist, four controllers dead, the Play menu among them.
`UI.waitForAuthored` (which the boot overlay holds on) had the same bug and the same fix.

`BATCH_DEADLINE` (8s) is the escape hatch: a container that is genuinely gone — deleted in Studio,
never authored in this place — must not hold the batch open forever, or every `UI.wait` is back to
paying its full timeout. It warns and names what never arrived.

## The invariant

> A menu that is open is on screen, and a menu that is on screen is open.

Both halves are enforced, because for a long time neither was: a panel could be flagged open while
something else blanked it (blur and nothing else, its close button dead), or sit on screen while the
registry had it shut (`close()` early-returning on a menu already flagged closed).

## Visibility, in the order it is decided

1. **Policy** — `UI.Huds[name]`, one line per managed screen:
   `"lobby"` (chrome: hidden under any context) · `{ keep = {ctx} }` · `{ show = {ctx} }` ·
   `"manual"` (only ever force-hidden).
2. **Exclusive context** — a context in UI's `EXCLUSIVE` table blanks the screen down to its
   whitelist. Everything not on it is hidden and restored when the context clears, and is re-hidden if
   it lights up again while the context is held.
3. **Menu claims** — the roots of every OPEN menu (and one that closed within the last `EXIT_TIME`,
   so a swap hands over instead of cutting) are exempt from step 2 **and** keep their container up
   against step 1. MenuManager registers that claim via `UI.addAllowProvider`.

Step 3 is why a panel never has to appear in a whitelist. Whitelists describe the non-menu things a
context must keep — a toast, the fade, a HUD readout.

### Which exclusive wins

**The one raised most recently.** A fixed ladder answers "which screen matters more" with a guess made
at authoring time and gets it wrong for every pair its author didn't picture. Recency means "the screen
you just asked for", which is right for every lobby pair and needs no maintenance.

`EXCLUSIVE_RANK` is the short list of exceptions, and it beats recency outright:
`results` > `abilityPick` > `spectate` > *everything else (recency)* > `tasksDone`. Round-driven
screens outrank lobby ones; the all-tasks-done flourish loses to anything the player is doing. A new
screen belongs in the unranked middle.

## Adding a UI

* **Authored lobby chrome** → one line in `UI.Huds`.
* **Code-built HUD** → `UI.register(name, policy)` from its controller's `Init`.
* **A panel** → `MenuManager.register(id, def)` and drive it only through the registry.

```lua
MenuManager.register("Shop", {
    group = "panel",        -- opening one closes its peers (and any layered child)
    roots = { panel },      -- what this menu shows: claimed, audited, exempt from blanking
    modal = true,           -- blur the world + drop lobby chrome while open
    exclusive = "stockShop",-- optional: this panel IS the screen (whitelist in UI.EXCLUSIVE)
    freeze = false,         -- default true: a menu is a "stop and look" state
    setOpen = function(on) ... end,   -- OR build = function(gui) ... end
})
```

Rules that are not optional:

* **Never raise a panel's exclusive context from the controller.** Declare `exclusive` and let
  MenuManager raise it before the render and drop it a beat after the exit. A context dropped at the
  end of a close animation outlives the panel and blanks whatever opened in the meantime.
* **Always declare `roots`.** It is what claims the panel (step 3), what lets the restore pass tell
  "I hid this" from "its owner closed it", and what makes the menu auditable.
* **Every open and close goes through MenuManager** — including closes driven by a world prompt, a
  zone change or another panel.

Two deliberate exceptions, both documented at their call site: the **garage** raises `showcase` itself
(its context has to change under the fade it tears down beneath), and **PlayMenu** owns `matchmaking`
(the queue outlives the picker — so it instead stands down while any other menu is open).

## When something is invisible anyway

`MenuManager` audits every panel it opens a beat after the entrance and warns with the name of the
context sitting on it:

```
[MenuManager] "Shop" is open but nothing of it is on screen — the "results" exclusive context is blanking it
```

That warning means one of the three steps above disagreed with the registry. Check, in order: does the
menu declare `roots`; does its own render actually show them; is a context up that nothing drops.

`UI.blockedBy(node)` answers the same question on demand.

## Related

* `docs/zones-and-transitions.md` — the `Zone` attribute and the client enter/exit registry.
* `docs/responsive-ui.md` — sizing, HudScale, phone/tablet footprints.

## Authored art is edited without the code — assume it

The art in `StarterGui` changes independently of the controllers that drive it. In one session a
deleted decoration, a switched-off frame and a renamed wrapper each **disabled a whole feature**, and
none of them logged anything:

| What changed in Studio | What broke |
| --- | --- |
| `RaceBanner.Line` deleted | Every race banner, and its sting — the play path required the rule and four values derived from it |
| `SharedUI.Countdown` set `Visible = false` | The 3-2-1 overlay: the controller only ever toggled the numbers, inside a parent nothing turned on |
| `KartHUD.Frame` renamed to `Content` | The whole speedometer: `gui.Frame.Speed` resolved to nil and `attach` returned a no-op |
| In-game screens grouped under a `Game` folder | `MatchTop` / `Actions` / `WinPanel` never hoisted, so they kept `Enabled = false` |
| `ZoneCoverV2` renamed to `ZoneCover` | The whole zone-transition wipe — `bind()` returned false and nothing logged |
| `ModalBackgrounds` renamed to `Backgrounds` | Every modal backdrop; panels opened over the bare world |
| `OtherPlayers` flattened into `MatchUI` | Rear-threat markers disabled — the screen the controller waits on no longer existed |

Three rules, all of them cheap:

1. **A controller owns the visibility of what it drives.** Show it when you show something, hide it
   when you are done. Never inherit the authored rest state — that makes a designer's toggle a
   silent feature switch.
2. **Find parts by name, recursively; treat the boxes as arrangement.** `gui:FindFirstChild("Speed",
   true)` survives a wrapper being renamed or re-nested. Path-walking does not.
3. **Decoration is optional, and its absence must not take the content with it.** Require the word;
   let the rule be nil. Guard every value derived from the optional part — a nil dereference two
   functions away is the same outage.

And `warn` when a REQUIRED part is missing, so the next one of these is a line in Output rather than
an evening. `UI.audit()` is the same idea applied to the registry itself: every name in `UI.Huds`,
`UI.Containers` and the `EXCLUSIVE` whitelists is checked against PlayerGui once the
authored batch lands. All four rows above would have been one warning each.
