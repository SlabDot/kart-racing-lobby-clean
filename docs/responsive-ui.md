# Responsive UI sizing (phones & tablets)

How to size UI so it holds up across **phones (wide, ~16:9 → 21:9)** and **tablets
(square-ish, 4:3)** without collisions, ballooning, or fuzzy scaling. Read this before adding
or resizing any on-screen HUD, and before touching the bottom control clusters.

The rules here are the ones the in-game HUD already follows
(`Controllers/Race/InGameHud/`). The layout itself is **authored in Studio** — this doc is how
to author it, not a scripting API. Our standing rule: **do sizing in the HUD (native
constraints), never in a runtime script.** A `UIScale` driven from a script is the one
sanctioned exception, and only via `HudScale` (see below).

## The two forces that break UI

A design that looks right on one device breaks on another for two independent reasons:

1. **Aspect ratio** — the screen's width/height. Ranges from **1.33** (4:3 tablet) through
   **1.78** (16:9) to **~2.2** (20:9 / 21:9 phone). This decides how much *horizontal* room a
   thing takes vs *vertical*.
2. **DPI / resolution** — `AbsoluteSize` is reported in the device's **raw pixels**, which span
   ~480 px (old phone) to **2732 px** (iPad Pro). So **a value in offset pixels is not a
   consistent physical size** — 40 px is a fat finger-target on a phone and a speck on an iPad.

Consequences, and the rules that fall out of them:

- **Never size interactive UI in offset pixels.** Use `Scale`. Offset (and any `px` cap like
  `UISizeConstraint`) is DPI-fragile.
- **A `Scale` alone is not enough** either — `Size = {0.2, 0}, {0.2, 0}` distorts with aspect
  (0.2×width by 0.2×height is a different shape on a phone vs a tablet). Lock the *shape* with a
  `UIAspectRatioConstraint`, then choose which axis drives it.

## The core mechanism: `UIAspectRatioConstraint` + `DominantAxis`

Put a `UIAspectRatioConstraint` on the frame (`AspectType = ScaleWithParentSize`). It keeps the
frame at a fixed `AspectRatio` (= element **width / height**). `DominantAxis` picks which axis
is authoritative; the other is derived:

- **`DominantAxis = Width`** → width = `Size.X.Scale × screenWidth`; height derived.
  The frame keeps a **constant horizontal footprint** on every aspect ratio. Height grows on
  taller/narrower screens.
- **`DominantAxis = Height`** → height = `Size.Y.Scale × screenHeight`; width derived.
  The frame keeps a **constant vertical footprint / physical button height in landscape**. Its
  **horizontal footprint balloons on tablets** (a 4:3 screen has lots of height, so height-driven
  width gets big) → this is what causes bottom-row clusters to collide on iPad.

### Decision guide

| Situation | Use |
|---|---|
| A row of edge/bottom-anchored clusters that must **not collide horizontally** (our touch + ability HUD) | **`DominantAxis = Width`** |
| A single element where a **constant physical height** matters more than footprint, with empty space around it | `DominantAxis = Height` — but still check its tablet footprint doesn't hit a neighbor |
| Full-screen scrim / backdrop | No aspect constraint; `Size = {1,0},{1,0}` |
| Info/text panel that should just shrink on small screens, layout intact | Native scale + **`HudScale`** (below), not a hand-tuned aspect |

When in doubt for gameplay HUD, prefer **Width-dominant** — a stable footprint is what prevents
the tablet collisions, and it stays DPI-correct because it's all `Scale`.

## The bottom-HUD layout contract

The three bottom clusters are all **Width-dominant**, edge/center-anchored, with footprints that
leave a comfortable gap on **every** aspect ratio (the footprint is aspect-independent for
Width-dominant, so these numbers hold on phone *and* tablet):

| Cluster | Anchor | Position | `AspectRatio` | `Size.X.Scale` | Footprint (screen width) |
|---|---|---|---|---|---|
| `MobileSteer` (‹ ›) | (0, 1) | (0.02, 0.97) | 2.397 | 0.216 | **0.020 – 0.236** |
| `AbilityBar` | (0.5, 1) | (0.5, 0.97) | 3.6 | 0.243 | **0.379 – 0.622** |
| `MobileControls` (gas/brake/drift) | (1, 1) | (0.98, 0.97) | 0.78 | 0.228 | **0.752 – 0.980** |

Gaps: **0.143** (steer → ability), **0.130** (ability → controls); bottom margin 0.03.
Adding a new bottom cluster? Fit it inside an unused footprint window and keep ≥ ~0.05 gap.

The lobby clusters are locked the same way, calibrated at 16:9 so nothing moved on a 16:9 monitor:

| Cluster | `AspectRatio` | `Size.X.Scale` |
|---|---|---|
| `LobbyHUD.BottomHotbar` | 3.974 | 0.407 |
| `LobbyHUD.Play` | 3.612 | 0.150 |
| `LobbyHUD.PartyStrip` | 5.926 | 0.279 |
| `LobbyHUD.InvitePrompt` | 5.273 | 0.292 |
| `CurrencyHUD.VoltPill` | 2.341 | 0.098 |
| `Actions.ActionFeed` | 1.456 | 0.235 |
| `SharedUI.RaceBanner` | 3.733 | 0.420 |
| `SharedUI.TrainingHud.Hint` | 18.965 | 0.320 |

Inside a cluster the aspect constraint only fixes the *cluster*; a child sized `{w, 0},{1, 0}`
still comes out `w × AspectRatio : 1`. For the `AbilityBar`'s N square cards with a `UIListLayout`:
`card Size.X.Scale = 1 / AspectRatio` and `Padding.Scale = (1 - N/AspectRatio) / (N - 1)`.

### Stacking above one of them: the height must be width-driven too

The contract above fixes *footprints*. The trap is **vertical** and it only shows on a phone.

A Width-dominant cluster's height grows with viewport **width**. Anything sitting above it that is
positioned as a fraction of viewport **height** therefore closes on it as the aspect widens — the
gap is `k₁·vpY − k₂·vpX`, which shrinks to nothing and then goes negative. The speedometer did
exactly this: a 64px gap above the `AbilityBar` on 16:9 desktop, 12px on a 19.5:9 phone, and
overlapping past 2.59:1. Counting the ability cards' `Glow` (it reaches `0.0245·vpX` above the bar's
own top) the crossover is **1.94:1** — i.e. every phone, and no desktop. That is what "it only
overlaps on mobile" looks like.

**The fix is not a bigger gap** — any constant you pick is still `k₁·vpY − k₂·vpX` and still crosses
over somewhere. Make the offset width-driven as well, by hanging the widget off a bottom-anchored
wrapper whose *height* is a `UIAspectRatioConstraint`:

```
KartHUD.Stack   Anchor (0.5,1)  Position (0.5, 0.9648)  Size {1,0}  ARC 9.3732 Width-dominant
  └─ Content    Anchor (0.5,1)  Position (0.5, 0)        -- bottom sits on the wrapper's top edge
```

The wrapper shares the `AbilityBar`'s bottom line, so both now scale off the same axis and the gap is
a **constant fraction of `vpX` at every aspect** (`0.0335·vpX` frame-to-frame, `0.0089·vpX` to the
glow). Verified 1.43 → 3.33:1, all clear.

Pick the ratio to preserve the current look at `Rref`, exactly as for sizes — the distance the widget
sits above the shared line, converted from height units to width units:

> `wrapper AspectRatio = Rref / (lineY − widgetBottomY)`

Here `1.778 / (0.9648 − 0.7751) = 9.3732`. A wrapper is required because a `UDim2` cannot mix axes:
`Position.Y` has no way to say "a fraction of the width".

**Two traps, both of which bit while doing this:**

1. **`Size` is a MAX BOX, not a hint.** The default `AspectType.FitWithinMaxSize` fits the frame
   *inside* the authored `Size` — so a "decorative" `Size.Y.Scale` smaller than `width / ratio`
   clamps **both** axes. A wrapper authored `{1,0},{0.107,0}` came out **1024×109 instead of
   1919×205**, and the widget landed ~90px low. Give a width-driven wrapper `Size = {1,1}`: a
   full-parent max box can never bind. (The authored clusters get away with a real `Size.Y` because
   theirs already equals the aspect result at 16:9 — copy that pattern or use `{1,1}`.)
2. **The two frames may not share a viewport.** `AbilityBar` lives in `SharedUI`
   (`DeviceSafeInsets`, full height); `KartHUD` lives in `MatchUI` (`CoreUISafeInsets`, minus the
   topbar). "0.9648 of the parent" is therefore a *different* pixel row in each. Measured, the two
   bottom lines land **2px** apart, which is fine — but check it rather than assume it, and note the
   inset is a constant that does **not** scale, so it is proportionally largest on a small screen.
   That is why the tightest case is a small 16:9 phone rather than the widest aspect.

## Calibration math

Let `R` = screen aspect (`viewportWidth / viewportHeight`), `A` = the element's `AspectRatio`.

- **Width-dominant** — pick the footprint you want, that *is* the scale:
  - `footprint (width fraction) = Size.X.Scale`
  - `height fraction = Size.X.Scale × R / A`
- **Height-dominant**:
  - `height fraction = Size.Y.Scale`
  - `width fraction (footprint) = Size.Y.Scale × A / R`
- **Convert an existing Height-dominant frame to Width-dominant, preserving its look at a
  reference aspect `Rref`:**
  - `Size.X.Scale = A × Size.Y.Scale / Rref`

We calibrate to **`Rref = 1.778` (16:9)**. Example — `MobileControls` was `Size.Y.Scale = 0.52`,
`A = 0.78` ⇒ `Size.X.Scale = 0.78 × 0.52 / 1.778 = 0.228`. On 16:9 it renders identically; on a
tablet its footprint no longer grows.

> **Heads-up on the reference aspect.** Calibrating to 16:9 means a *taller* phone (19.5:9,
> 20:9) renders these a little larger than a 16:9 phone. That's usually fine (bigger touch
> targets), but if a specific phone looks too big, nudge the `Size.X.Scale` down a few percent —
> don't switch back to Height-dominant.

## `TextScaled` + `AutomaticSize` is undefined

They size each other: `AutomaticSize` grows the box to fit the text, `TextScaled` grows the text to
fit the box. Roblox resolves the loop by measuring at the label's **`TextSize`** while rendering the
glyphs at the scaled size, so the box and the letters disagree — by a different amount on every
viewport, which reads as text that "changes size for no reason". The training keybind strip
(`TrainingHud.Hint`) was `TextScaled` + `AutomaticSize.X` on a zero-width box, so it also wrapped.

Pick one. A label with a shape of its own (a pill, a banner, a hint strip) gets a `Scale` size + an
aspect constraint + `TextScaled`, `TextWrapped = false`, `AutomaticSize = None` — that is the fix
applied to `Hint`. A label that must hug its text for an inline row (`ActionFeed`'s
"<name> hit <name> with <item>") keeps `AutomaticSize.X` and drops `TextScaled` for a `TextSize`
driven off the row height.

Also: a **px inset or bloom on a `Scale`-sized box** (`Size = {1, -64}, {1, -14}`) is the same trap
in another suit — 64 px is most of a phone-width button and nothing on a tablet. Express the inset as
a fraction of the box at the 16:9 reference instead.

## UIStroke thickness is a trap: `StrokeSizingMode`

Authored rims/outlines in this project use **`StrokeSizingMode = ScaledSize`**, where
`Thickness` is a **fraction of the element's size** (≈ `Thickness × elementSize` pixels), not
offset pixels. That's why a rim rests at `~0.04` (a hairline that stays proportional across
resolutions) and why setting it to `1.2` renders a ~30–100 px slab.

- **`ScaledSize`** — `Thickness` ≈ fraction of element size. DPI/scale-proportional. Use for
  authored outlines that should track the UI.
- **`FixedSize`** — `Thickness` = raw offset pixels.

Rule when animating an outline **in code** (e.g. a press "lit" state):

1. Capture the original `StrokeSizingMode` **and** `Thickness`.
2. On activate: set `StrokeSizingMode = FixedSize`, then set a real pixel `Thickness`
   (`clamp(frame.AbsoluteSize.Y × k, min, max)` reads as the same physical size phone→tablet
   because `AbsoluteSize` is the *rendered* size).
3. On release: restore the captured mode **and** value.

**Never** run a spring/tween toward a pixel value while the stroke is still `ScaledSize` — the
in-between frames interpret that pixel number as a fraction and render enormous. Snap the
mode+value instead. Reference: `Controllers/Race/InGameHud/PressFx.luau`.

## The topbar: `ScreenInsets`, not inset maths

The Roblox topbar is a **fixed pixel height**, so it eats ~3% of a 1080p desktop and ~9–11% of a
phone. A pure-`Scale` position therefore cannot clear it on both — and a hand-written
`GuiService.TopbarInset` offset in a controller re-solves, per widget, a problem the engine already
solves per screen.

Use the container's **`ScreenGui.ScreenInsets`** (it supersedes `IgnoreGuiInset`):

| Value | Area the ScreenGui gets |
|---|---|
| `None` | the whole screen |
| `DeviceSafeInsets` | minus notch / rounded corners |
| `TopbarSafeInsets` | minus the topbar |
| `CoreUISafeInsets` | minus the topbar **and** the device safe area ← the one you want |

At `CoreUISafeInsets` the ScreenGui's coordinate space *starts below the topbar*, so every
pure-`Scale` child clears it on every device with no code. `LobbyUI` and `MatchUI` are set this way.

**Check before flipping a container:** does it hold a full-bleed node that *paints* (a scrim or
backdrop)? Insetting stops that node reaching the top edge and leaves the topbar strip unpainted.
`ModalUI` fails this test — `SelectorUI.Background` is a painted full-bleed backdrop — so it stays
`DeviceSafeInsets` and the panels inside it that need clearance do it themselves
(`InviteFriendsController.fitBelowTopbar`).

### `Position` and `AbsolutePosition` are different spaces

The corollary, and the expensive one. **You cannot read a `GuiObject.AbsolutePosition` and write it
back as another object's `Position`.** How far apart the two spaces are depends on the owning
ScreenGui. A child authored at `Position = (100, 200)` reports:

| owning ScreenGui | `AbsolutePosition` | `Position − Absolute` |
|---|---|---|
| `CoreUISafeInsets` | `(100, 200)` | `(0, 0)` |
| `None` | `(100, 142)` | **`(0, +58)`** |
| `DeviceSafeInsets` | `(100, 142)` | **`(0, +58)`** |

So an overlay that tracks a target this way is **58px too high** on every screen except a
CoreUI-inset one — and that number is the topbar, so it is *larger* on a phone. `Pointer` shipped
exactly this: the click icon floated above the ability cards and the gas pedal (both live in
`SharedUI`, `DeviceSafeInsets`).

Two ways of "fixing" it that do not work:

- **`GuiService:GetGuiInset()`** reports `(0,0)` in Studio while the spaces measurably differ, so the
  correction is untestable exactly where it matters.
- **Matching the overlay's `ScreenInsets` to the target's.** Tempting, and it *measures* clean if you
  test against a `CoreUISafeInsets` target — which is how it passed review once. It does not help:
  both screens then share the same non-zero delta, and it costs the overlay its reach (a full-bleed
  screen can point at a HUD sitting in the topbar strip; an inset one cannot).

**Measure the origin instead.** Keep a zero-size probe frame pinned at the overlay's own local
`(0, 0)`; its `AbsolutePosition` *is* the offset between the two spaces. Subtract it:

```lua
local o = originProbe.AbsolutePosition          -- e.g. (0, -58)
frame.Position = UDim2.fromOffset(absX - o.X, absY - o.Y)
```

Self-calibrating, exact for any combination of screens and any device, nothing to keep in sync.
Verified `(0,-58)` error → `(0,0)` against `DeviceSafeInsets`, `CoreUISafeInsets` and `None` targets
(`Pointer.build`'s `_Origin`).

## `HudScale` vs native constraints — don't double-scale

`HudScale.attach(frame, opts)` (`Controllers/Shared/HudScale.luau`) parents a `UIScale` sized
from the live viewport: `clamp(min(vpX/refW, vpY/refH), min, max)` (ref 1280×800, clamp
`[0.65, 1]` by default; group `"hud"`/`"menu"` for the settings multiplier). It's the sanctioned
"scale by script" — a whole-panel shrink on small screens that keeps the authored internal
layout.

- **Use `HudScale`** for a panel sized in **plain `Scale` with no aspect constraint** — a uniform
  shrink is exactly right there, and nothing else is deciding its footprint.
- **Do NOT `HudScale`** anything already carrying a `UIAspectRatioConstraint` — the constraint
  makes its footprint a constant fraction of the screen, so a `UIScale` on top **double-scales**
  it. That covers the touch / ability clusters *and* the race info panels: `RaceInfoHud`,
  `MiniLeaderboard` and `KeybindHints` gained Width-dominant constraints and kept their
  `HudScale.attach` for a while, which is why they rendered ~35% under-size on phones (the fit
  bottoms out at its `0.65` clamp there). `InGameHud/init.luau` now attaches nothing.

**There is no user scale setting.** The Settings HUD/menu size sliders and the whole group-multiplier
half of `HudScale` (`autoGroup`, the per-parent clusters, `releaseAutoAncestors`) were removed on
2026-08-26 — they had been pinned to `1` since the sliders were switched off, so every authored screen
was paying for a solve that could only ever return the authored layout. Only `attach()`'s viewport fit
remains, and **only the frames that call it are bound**. Sizing is the HUD's job (native constraints);
if the sliders ever come back, they get rebuilt on top of `attach`, not as a second binder.

`attach` still caps growth per frame with `roomFor` — a `UIScale` grows a frame about its **anchor
point**, so a `touch`-boosted fit above 1× walks a HUD off whichever edge it hugs and into whatever
sits beside it. `roomFor` clamps against both the viewport edges and every other frame in the same
`group` (the gap no edge cap can see). Never below 1× — the authored layout is the designer's, and
shrinking is always safe. A frame with no layout yet can't be measured, so it re-checks itself
shortly after; measurement is also skipped while `_uiAnimMult ≠ 1`, since a frame mid-zoom would read
its own animation as room. `group` (`"hud"` / `"menu"`) now only partitions that cap.

**Never `attach` a full-bleed frame** (size `1,1` at the screen corner). It's a canvas, not a HUD: a
`UIScale` grows it about its top-left anchor and drags everything inside toward that corner. Measured
on `Notice`'s toast holder, a toast landed 128px left of centre at 70% size on a phone while desktop
looked fine. Scale the frames inside instead — each carries the anchor for the edge it hugs.

**The `AnchorPoint` decides where a frame grows about.** Per axis:

| Anchor on that axis | Meaning | What scaling does |
| --- | --- | --- |
| `0` or `1` | "I belong to that screen edge" | the frame grows **away from that edge**, staying on it |
| anything else | "I'm placed on my own terms" | the frame grows **in place**, about its own anchor |

That single rule is why `AbilityBar` `(0.5, 1)` behaves: `x` stays centred at every multiplier while
`y` keeps its bottom on the bottom. It's also
what holds the bottom HUD together as a block — the speedometer `(0.5, 1)` at `y 0.764` and the
ability bar at `y 0.965` keep a *proportional* gap (0.040 / 0.081 / 0.136 at k = 0.5 / 1.0 / 1.69),
so shrinking moves the speedometer **down** with the bar instead of stranding it mid-screen.

**Set the anchor to the edge or corner the frame hugs.** A frame that sits near the bottom with a
`0.5` y-anchor is declaring it does *not* belong to the bottom, and it will stay put while its
neighbours move.

Auto-bound frames sharing a parent form a **cluster**, which shares the multiplier and the **cap**:
the min over visible members of the screen-edge limit and the grow-into-a-neighbour limit. Whichever
member runs out of room first holds the whole group back, so the HUD scales as one piece and can never
overlap itself. The neighbour scan is **group-wide, not per-parent** — the gameplay HUD is spread over
several containers (`MatchUI.KartHUD.Frame` vs `SharedUI.AbilityBar`), and a per-parent scan can't see
the frame it's actually growing into.

> Never derive the pivot from anything but the anchor. Taking it from the cluster's bounding box put
> the race HUD on the floor: on PC the visible `hud` cluster is `KeybindHints` (bottom **left**) plus
> `AbilityBar` (bottom **centre**), a box hugging the left edge and nothing else — so the shared pivot
> was `x = 0` and the ability bar travelled to `0.5·k`, straight off the right of the screen.

`attach()` frames never travel at all — their controllers own their positions — but they take part in
the same group-wide cap.

Roblox honours **one `UIScale` per object**; `HudScale` and `UIAnim` compose on it via
`_hudBase` × `_uiAnimMult`. Don't add a second `UIScale` or write `.Scale` directly on a HudScaled
frame.

## Touch targets & the platform controls

- **Comfortable tap target** ≈ 44+ px on the *smallest* supported screen. Because sizing is
  `Scale`, verify by emulating the smallest phone, not by trusting the desktop preview.
- **Press feedback** goes through `PressFx.attach` (spring depress + `FixedSize` rim), not raw
  `TweenService`; springs don't move in Edit mode, only at runtime.
- **Kill the default walk controls while a kart HUD is up.** Roblox's `PlayerModule` renders the
  mobile thumbstick + jump button whenever a character exists; they overlay the kart HUD. When
  the touch pad is shown, disable them and re-enable in the lobby (re-assert on `CharacterAdded`,
  since a respawn turns them back on). Reference: `TouchControls.luau` (`setDefaultMovement`).

## Don't reposition authored widgets from code

Layout lives in Studio. A controller that "parks" an authored widget overrides the design on
every screen at once, and it almost always does it with a pixel offset — the one thing this
whole document says not to write.

- **Never write `Offset` into an authored widget.** That includes anything computed from
  `GuiService:GetGuiInset()` or a `TOP_GAP`-style constant. If a widget collides with the
  Roblox topbar, move it in Studio.
- **A widget's default home is the authored one.** Don't re-assert it from code even to the
  "same" value.
- When a controller genuinely must move a widget between two homes (the Volts pill slides
  right so the garage showroom can use the centre), **capture `Position`/`AnchorPoint` at
  `Init`** and restore them verbatim for the default home; the other dock changes the single
  axis it has to and reuses the authored scale on the rest. `CurrencyHudController` is the
  reference.

## Checklist — adding or adjusting a mobile UI

- [ ] Size in **`Scale`**, never offset px (except a `FixedSize` stroke or a deliberate hairline).
- [ ] Shape locked with a **`UIAspectRatioConstraint`** (`ScaleWithParentSize`).
- [ ] **`DominantAxis = Width`** for anything that shares a screen edge with a neighbour; check the
      footprint window against the [layout contract](#the-bottom-hud-layout-contract).
- [ ] Anchored to its edge/center so a constant footprint stays pinned (bottom-left → (0,1), etc.).
- [ ] Info panel that should shrink uniformly? `HudScale` it. Interactive cluster? **Don't** —
      it's already native-scaled.
- [ ] Outline animated in code? Flip `StrokeSizingMode` to `FixedSize` for the px value, restore on
      release (never tween a px value under `ScaledSize`).
- [ ] Touch target ≥ ~44 px on the smallest phone; press feedback via `PressFx`.
- [ ] Default `PlayerModule` controls disabled while the pad is visible.

## Testing

StarterGui frames are **not rendered in Edit mode** (`AbsoluteSize` reads 0), so footprint/height
must be verified at **runtime**: enter Play and use Studio's **Device emulator**. Always sweep at
least three shapes:

- a **wide phone** (16:9 / 19.5:9) — the calibrated case,
- a **4:3 tablet** (iPad) — the collision/balloon case this doc exists for,
- a **small phone** (e.g. 960×540) — the minimum-tap-target case.

Confirm: no cluster overlaps a neighbour on any shape, every button clears ~44 px, and the
thumbstick/jump are gone while driving.
