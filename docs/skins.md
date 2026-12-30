# Skins

Two unrelated systems share the word. Get the right one first:

| | **Kart skin** | **Ability skin** |
|---|---|---|
| Swaps | the kart's whole displayed MODEL | an ability's VFX / Sounds / Models |
| Config | `Config/KartSkinConfig.luau` | `Config/AbilitySkinConfig.luau` |
| Art lives | `ReplicatedStorage.KartTemplates.Skins.<Model>` | `Assets.AbilityAssets.<Id>.Skins.<SkinId>/` |
| Equipped as | `EquippedKartModelSkins[kartId]` | `EquippedAbilitySkins[abilityId]` |
| Can change gameplay? | no, cosmetic only | **yes** — see [SKIN_PLAY](#layer-3-skin_play--gameplay) |

Ownership is **global** for both (`OwnedKartModelSkins`, `OwnedAbilitySkins`), equip is **per
kart / per ability**. Ids must be globally unique.

---

# Ability skins

## How a skin reaches the code

```
player equips ──> EquippedAbilitySkins[abilityId]
   KartService/Lifecycle/Spawn.luau:437  kartModel:SetAttribute("Skin_"..abilityId, skinId)
   ability module                        Karts.getSkin(kart, abilityId) -> skinId?
   Util/Assets.luau                      Skins/<skinId>/<path>  →  <path>  →  nil
```

The garage does the same stamp locally (`KartShowcaseController:505`) so previews show the
selected skin without a respawn.

**Everything hangs off passing `skinId` through.** An `Assets.*` call that omits it silently
resolves the base asset and the skin does nothing — that was the bug that made BlackHole's skins
inert (`getFolder` had no `skinId` parameter at all).

## Asset resolution

```lua
Assets.get(abilityId, "VFX/Burst", skinId)        -- clone; skin first, then base
Assets.getFolder(abilityId, "VFX", skinId)        -- live folder; skin only if NON-EMPTY
Assets.playSound(abilityId, "Raise", part, vol, skinId)
```

Two rules worth knowing:

- **A skin must reuse the BASE leaf names.** Resolution is per-path, so `Skins/X/VFX/Bubble`
  overrides `VFX/Bubble` — but `Skins/X/VFX/SomethingElse` overrides nothing and the base plays
  instead. Name the tornado rig whatever the base calls it.
- **An EMPTY skin folder falls through to the base.** Most skin folders in this repo are stubs;
  returning an empty one would render nothing instead of the default look.

Anything a skin doesn't author, it inherits. That's usually what you want.

## Four layers of customisation

Pick the lowest layer that does the job.

### Layer 1: same names, different art

Drop assets at `Skins/<SkinId>/VFX/<same name as base>`. Zero code. This covers most skins.

### Layer 2: attributes on the skin's art

When art needs to *stage itself* differently, put a flag on the skin's own folder/instances so the
choreography travels with the art instead of the ability module learning skin ids.

**Generic — any ability's art, read by the preview runner** (`AbilityPreviews.emitClone`):

| attribute | on | effect |
|---|---|---|
| `Sustain = true` | any group above a renderable | emitters **run** for `life` instead of firing `EmitCount` once. A burst-authored pack would otherwise be over in a fraction of a second while the shot runs for seconds. |
| `PlayAt = <sec>` | any group above a renderable | that group starts N seconds in, so an effect stages itself (ground, then aura, then each funnel) |

Both resolve by walking **up** from the emitter to the effect root, so wrapping a rig in a
correcting parent (to fix its orientation) can't silently strip its choreography — and a single
group can opt in on its own. `PlayAt` is also honoured in-game by BlackHole's `setRenderables`.

**Ability-specific** — only the ability that defines them reads these. BlackHole's set, all on the
skin's `VFX` folder, via `Assets.getFolder(id, "VFX", skinId)`:

| attribute | effect |
|---|---|
| `Lensing = false` | skip the gravitational blur/desaturate/FOV warp |
| `Grounded = true` | plant the art on the floor instead of hovering; also picks the rising preview |
| `PreviewScale = <n>` | override the garage shrink for art already sized right |

**Never put gameplay in an attribute** — art is editable outside code review.

### Layer 3: `SKIN_PLAY` — gameplay

A skin MAY change how the ability plays. Those variants live in a `SKIN_PLAY` table **in the
ability module**, which the server reads — reviewable, and not editable from the art side.
Canonical example, `BlackHole.luau`:

```lua
local SKIN_PLAY: { [string]: { [string]: any } } = {
    BlackHole_Tornado = {
        Updraft = true,
        CatchRadius = 26,   -- tighter than the singularity's rim
        LaunchUpSpeed = 104,
    },
}

local function playVariant(skinId: string?): { [string]: any }
    local v = skinId and SKIN_PLAY[skinId]
    if not v then return CONFIG end
    local merged = table.clone(CONFIG) :: any
    for k, val in v do merged[k] = val end
    return merged
end
```

Anything the variant omits falls back to `CONFIG`. Assume a skin is cosmetic unless its ability
declares otherwise — **check `SKIN_PLAY` before balancing anything.**

### Layer 4: preview overrides

The garage preview tables in `AbilityPreviews.luau` accept a `"<AbilityId>/<SkinId>"` key that
wins over the plain ability entry, via `variant(tbl, id, skinId)`:

```lua
BlackHole = 4.6,
["BlackHole/BlackHole_Tornado"] = 5.7,  -- showcase runs past the collapse
```

A skin only declares what it changes. Works for `HOLD_FACING`, `PREVIEW_DUR`, `CAMERA`.

Note: **`Assets.getFolder`-driven preview VFX is skin-aware, but `playVFXAt` is not** — it resolves
the base folder. And preview *audio* (`kit.sound`) always plays the base sound.

## Tracking missing skin assets

A skin inherits silently, so "no override" can't be flagged on its own without drowning in false
positives (`BlackHole_Singularity` *should* inherit the base `Hum`). So the skin **declares** what
it must author, in `AbilitySkinConfig`:

```lua
{ Id = "BlackHole_Tornado", Name = "Tornado", Rarity = "Epic", Price = 1500,
  Needs = { "Sounds/Hum" } },   -- a funnel must not drone like a black hole
```

`Needs` holds asset **paths**, so it covers VFX and Models too. The Asset Manager plugin's
**Scan → Report** then lists an `ABILITY SKINS` section with each declared need as OK/MISS/EMPTY,
what the skin actually overrides, and a `skin-gaps` count in the summary.

**Add the entry when you create the skin, before the asset exists.** That's the point — the gap
shows up in the report instead of shipping the base ability's audio under a new skin.

## Adding an ability skin

1. **Config** — add to `AbilitySkinConfig.SKINS[abilityId]`: `Id` (globally unique, convention
   `<AbilityId>_<Name>`), `Name`, `Rarity`, `Price`, and `Needs` for anything it must author.
2. **Art** — build `Assets.AbilityAssets.<AbilityId>.Skins.<SkinId>/VFX|Sounds|Models/`, reusing
   the **base leaf names**. Ship emitters/beams `Enabled = false` (the rig convention), parts
   inert (`CanCollide/CanQuery/CanTouch = false`, `CastShadow = false`).
3. **Verify the ability threads `skinId`** through every `Assets.*` call it makes.
4. **Behaviour?** → `SKIN_PLAY` in the ability module. **Staging?** → an attribute on the art.
5. **Preview** — add `"<AbilityId>/<SkinId>"` entries only if timing/framing differ.
6. Run Scan → Report and confirm the skin shows no gaps.

### Promoting the current look to a skin

Done for BlackHole when a better default arrived: move the existing `VFX/*` and `Models/*` into
`Skins/<Old>_<Name>/`, install the new art as the base, and register the old one as a skin. Two
traps: keep the base leaf name the preview asks for (`playVFXAt`'s `FindFirstChild` is
case-sensitive with no fallback), and anything left in the base is now inherited by *every* skin.

---

# Wraps (paints)

A wrap is a **recolour** of the kart already standing there, not a model swap. `KartShopConfig.SKINS`
is the whole catalogue; `KartShopConfig.applySkin(model, id)` is the only thing that paints, and it is
called from three places — kart spawn, the garage podium, and the garage focus pad.

> **Templates must be fully anchored.** `KartValidator` fails a kart whose `Body` is unanchored and
> `Lifecycle` then refuses to spawn it — the kart silently doesn't exist in training or a race. Spawn
> unanchors the non-Body parts itself, so anchoring everything in the template is always correct.

## Colour roles come from the model

Karts are multi-panel models: Kart5's shell alone is six meshes in one red family, with a gold trim
family, a blue detail family and a gunmetal frame beside it. The **artist already groups them**, and
a wrap reads those folders rather than a table of part names:

| Folder in the model | Role | Painted when |
| --- | --- | --- |
| `MainColor1` (+ the loose `Body`) | `Main1` | always — `Skin.Color`, also the garage swatch |
| `MainColor2` | `Main2` | `Skin.Main2` set |
| `MainColor3` | `Main3` | `Skin.Main3` set |
| `SecondaryColor1` | `Secondary1` | `Skin.Secondary1` set |
| `SecondaryColor2` | `Secondary2` | `Skin.Secondary2` set |
| `SecondaryColor3` | `Secondary3` | `Skin.Secondary3` set |
| — (legacy `Rim*` parts) | `Rim` | always — shell darkened 40% |

**Anything left loose in the model is never touched.** On Kart5 that is the tyres, tread stripes,
`InnerLight`, the nameplate, `VFXContainer` and the seat — the artist saying those don't recolour. A
role no wrap names is left alone too, so adding a colour to a wrap is always additive: nothing
repaints until you give it a colour.

**A new kart needs no config edit** — group its panels into those six folders and it wraps. Overrides
if you need them: `PaintRole` on a part wins over everything, and `PaintRole = "None"` opts a part out.
The single-mesh karts (Kart1/2/3/4/6, Tank, Skate) have no folders; they match on `Body` + `Rim*`
and keep exactly the look they always had.

### The garage's spray can

The paint rail sells each wrap in a can (`SprayPreview` → a ViewportFrame of
`Assets.Templates.SprayCan`) rather than as a colour swatch, so a wrap whose product is a texture or
a finish shows what you are buying. The can is wrapped by the same `applySkin`: its parts carry
`PaintRole` attributes — sleeve (`Texture`) `Main1`, cap `Main2`, cap ring `Main3`, body
`Secondary1`, nozzle `Secondary2` — so a new wrap needs nothing added here. The mesh set is the
artist's and is left alone: the roles are attributes on the template copy, so a wrap shows five of
its colours with no geometry added for it.

Two things the template strips from the artist's model, both of which would hide every wrap: the
sleeve's baked `TextureID` and its `SurfaceAppearance` (`rbxassetid://112812500686549`). A MeshPart
texture is **not** tinted by `Color`, and that SurfaceAppearance is opaque, so either one paints all
19 wraps the same. Re-import the can and they come back — strip them again.

The sleeve's four `Down-Top Gradient` **decals** are a third such trap and are handled rather than
stripped. A decal draws over the panel's `Color`, so the authored grey printed straight through every
wrap — colour up top, grey from the waist down. `applySkin` paints any `Decal`/`Texture` on a roled
part as part of that panel: its authored `Color3` is pinned once, and the wrap colour is darkened
toward the wrap's **own darkest role colour** by the ratio the art authored (the grey is 0.41 of the
white sleeve). Toward the palette's shadow, not toward black or a neutral — that is what makes it
land where the hand-tinted reference cans sit. A decal that is real artwork rather than shading opts
out with `PaintRole = "None"` **on the decal**.

Anything showing a wrap AS a can calls **`KartShopConfig.dressSprayCan`**, not `applySkin` — the tile,
the buy spray, the prize wheel. The difference is `KeepColors` (Studs, Weld): those wraps paint no
colour, so where a kart keeps its own paint the can would keep the *template's* — a white sleeve with
a near-black cap and nozzle, on which a studded or welded finish is invisible. `dressSprayCan` primes
the can in the wrap's swatch first, so the surface reads on every part.

The **outline** is its own authored mesh (`Assets.Templates.SprayOutlineMagic`), a shell modelled
around the can with flipped normals, cloned and pivoted to the can's exact pose — nothing scales or
offsets it, and its thickness is the artist's to change. It replaced a grown, pushed-back copy of the
can, which needed the push to beat backface culling and so came out thicker on the far side than the
near one. Framing (fill, lean, band) is dialled through `SprayPreview.Tune`, which `mount` takes per
call. To eyeball it in Studio put a 341×197 Frame in a `StarterGui` ScreenGui and mount onto that: a
ScreenGui renders in the editor viewport, and a SurfaceGui on a world part does **not** render a
ViewportFrame in Edit at all. Delete the rig when you are done — StarterGui ships to every player.

### Buying one: the spray (`GarageSpray`)

Buying a wrap or a kart skin plays it on the podium instead of chiming. 3–5 copies of the same can —
wearing the wrap that was bought — fly in over the kart, hang above it angled down, hose it, and
peel away; the kart comes out of the cloud wearing the paint and glowing wet in its colour.

**Nothing is ever stripped back to default.** Every paint switch is its own spray, so a colour already
arrived by being sprayed on when it was picked — and a purchase that yanks the kart back to default to
re-spray the same wrap reads as the garage forgetting what you were looking at. Buying plays over
what is there:

1. **Hold**, on the frame the jets open: `GarageCoat.hold` remembers the look the kart *has*.
2. **Sweep**, at the end of the charge: the wrap is handed out panel by panel along the kart's long
   axis (`Spray.WAVE`), from the held look to whatever the kart is being given.
3. **Settle**: the body flushes with the wrap's colour a few times, each weaker than the last.

The sweep replays rather than re-derives — `hold` snapshots the look, the reveal repaints however it
likes, and `sweep` puts the held look straight back on (within one frame, so it is never rendered
mid-swap) and hands the new one out over time. `GarageCoat` therefore knows nothing about wraps,
roles or shading: whatever `applySkin` computed, it delivers gradually, `SurfaceAppearance` included.

**The cans belong to PUTTING PAINT ON, not to buying it.** A wrap arrives from a shelf, a pack, a gift
or a rail step, and only one of those is a purchase — so stepping the paint rail plays the whole beat
(`GarageFocus.sprayTo`): cans in, hiss, cloud, wrap sweeping on underneath. The unlock payoff is the
same beat with a card and a stand flare on top, and it hangs off `OwnedKartSkins` changing rather than
off a buy, so a paint out of a pack fires it too.

Because the wrap lands on the JETS rather than on the press, a step superseded before its cans open
would leave the kart on the previous colour while the rail says otherwise. `sprayTo` tracks that debt
in `pending` and the next step pays it instantly before starting its own — the model can never lag the
rail. Fast scrolling is self-limiting: a cancelled beat never reaches its jets, so it costs no hiss.

**Every** paint switch the player causes takes it — clicking a tile, equipping, and the revert when
they leave the strip all route to `sprayTo` (`replaceSkin(id, true)` is just the door). Switching
paint IS the spray, so there is only one way it can look. Instant is reserved for the two swaps that
are hidden on purpose: the unlock's strip, and the repaint its own sweep is about to replay.

The podium does **not** rise for a paint. The disc dropping and lifting is the stand presenting
something new — right for a kart or a body swap, wrong for a colour landing on the kart already
standing there, where the bob reads as a hiccup under a car that never left.

The flushes are a tinted `Highlight`, **not** per-part writes — those were tried for the "wet" look
and are wrong twice over: a kart shell is a handful of big meshes, so per-part is too coarse to read
as a band (it reads as "those panels got bleached"), and both levers a part offers go the wrong way —
lifting `Color` toward white washes the paint out, and `Reflectance` mirrors the *sky*, which in this
lobby is white-blue. A locked kart gets none of it and falls back to the flat wash, since lighting a
silhouette hands over the shape the lock withholds.

`GarageUnlock` re-applies the bought wrap itself immediately before the sweep captures it. On the
Robux path the reveal ran before the beat even started, so by then the only thing that has touched the
kart is the strip — and a sweep capturing *that* would play the old paint onto the old paint and leave
it there.

The cloud still covers the one swap that IS real — a model skin's whole new body coming out from under
its silhouette — so `GarageUnlock` stretches its charge to `GarageSpray.COAT_AT` (`Spray.IN +
Spray.COAT`) and runs the reveal on the frame the cloud is thickest. Every timing and distance is in
`KartShowcaseConfig.Spray`; nothing is authored in Studio for it, and a place with no
`Assets.Templates.SprayCan` degrades to the hiss alone.

The sound is split across the two moments: the press rattles the can (`GarageAudio.canShake`) and the
jets opening play the hiss (`GarageAudio.hiss`), so what you hear is what the cans are doing.

**A wrap sprays as its whole palette, not its swatch.** `KartShopConfig.paletteOf` returns every
distinct colour the wrap actually paints, shell first; one can takes each (3–5 of them, so the count
follows the wrap), and the cloud drifts across all of them over a particle's life. Amethyst is the
case that forces this — black bodywork lit by violet, which in Main1 alone sprays a black kart. The
spray then floors each colour's *value* before use: the trim slots are near-black by design (they are
the shadow line on a panel) and spray as dirty smoke at their authored brightness. Because lifting
them makes neighbours converge, the spray dedups **again** after the floor — `paletteOf`'s own dedup
runs on the true colours and cannot know that.

**A textured wrap sprays its texture.** `KartShopConfig.patternOf` gives the wrap's pattern as a plain
image — the explicit `Texture.Id`, or the row's `Pattern` — and the spray throws chips of it out of
the cloud, tumbling and falling, untinted.

`Pattern` is the `MaterialVariant`'s ColorMap **copied by hand into the row**, and it has to be:
`MaterialVariant.ColorMap` is plugin-security, so reading it from a game script throws `cannot read
'ColorMap' (lacking capability Plugin)` and takes the caller down with it — which it did, killing the
whole unlock. The command bar *can* read it (that is the trap: it tests clean and ships broken), so
when adding a textured wrap, read the id there once and paste it in. That is where the
pattern rides and never the cloud: a material ColorMap is an opaque tile, so as mist it renders as
squares, and as flecks of paint squares are exactly right. `KeepColors` wraps (Studs) are the extreme
case — one swatch colour and all of their identity in the pattern, which is precisely what the flecks
carry. A wrap that is colour alone gets no flecks.

## Shading

Within a role the wrap colour lands on the **brightest** part, and every other part keeps its
saturation/value *ratio* against it. A panel authored at half the shell's brightness stays half as
bright in every wrap, so a wrapped kart still reads as modelled instead of flat. Consequence worth
knowing: on a multi-panel kart `Body` is usually not the brightest panel, so it renders slightly
darker than the swatch.

Each part's pre-wrap colour, material and material variant are pinned to `_wrapBaseColor` /
`_wrapBaseMaterial` / `_wrapBaseVariant` on first paint. The garage repaints in place, so without that
pin each wrap would shade off the previous wrap's output and drift. It also makes `Default` a real
restore rather than a no-op.

## Materials

Two knobs, and they cover different ground:

| field | applies to | use for |
| --- | --- | --- |
| `Material = Enum.Material.Metal` | `Main1` (the shell) only | a plain built-in finish — Midnight, Gold |
| `MaterialVariant = "MaterialCandy"` | **every** panel the wrap paints | an authored finish from `MaterialService` |

A `MaterialVariant` renders only while the part sits on the variant's own `BaseMaterial`, and it fails
**silently** otherwise — the panel just shows plain plastic. `applySkin` reads that base material off
the variant and writes it with the name, so a wrap row never has to state the pair (`Material`
alongside still wins if you want to force one). The lookup is recursive and cached per name: variants
live in `MaterialService."Kart Materials"`, and packs arrive as folders, so a direct-children lookup
would miss them. A name that resolves to nothing **warns once** rather than failing quietly.

`Reflectance` is the wrap's polish, used by the gem and metal finishes. Like colour, material and
variant, it is pinned per part on first paint and put back by `Default`.

### Surface-only wraps

`KeepColors = true` makes a wrap a SURFACE rather than a livery: every roled panel takes the material,
but the kart keeps its own factory colours (Studs, Weld). Two consequences worth knowing:

- the wrap's `Color` becomes the garage **swatch only** and is never written to the model;
- the colour is restored from the pinned base first, so switching Blue → Studs lands on the kart's
  own paint rather than inheriting the blue.

## Textures

`Skin.Texture = { Id = "rbxassetid://…", Roles = { "Main1" }, Opaque = false }` lays a pattern over
the wrap as a `SurfaceAppearance` named `WrapTexture`. `Opaque = false` (the default) is
`AlphaMode.Overlay` — the wrap colour tints through the pattern's transparent areas, which is what
makes one texture work on all six wraps. `Opaque = true` prints the texture flat instead. `NormalMap`
/ `MetalnessMap` / `RoughnessMap` are optional and complete the PBR set — a ColorMap on its own reads
as a sticker.

A `SurfaceAppearance` OVERRIDES a `MaterialVariant` on the same part, so a wrap that sets both gets
the texture on the roles it names and the variant everywhere else. Switching wraps removes the
previous `WrapTexture`, so textures never stack. The ColorMap needs the mesh's own UVs to be sane;
check a new pattern on the podium before shipping it.

---

# Kart skins

A full model swap; stats and gameplay are the kart's own. `Default` / no equipped skin = the kart's
own template.

```lua
Kart5 = {
    { Id = "Kart5_HotShot", Name = "Hotshot", Icon = "rbxassetid://91708501606404",
      Rarity = "Legendary", Price = 0, Model = "Kart5_HotShot", Source = "Crate" },
},
```

- **Convention: `Id` == `Model` == `<kartId>_<NameNoSpaces>`.** Keeping the three equal means a skin
  is one config row plus one correctly-named model — no cross-reference table to keep in sync.
- `Model` must exist under `ReplicatedStorage.KartTemplates` (flat, or one level of grouping
  subfolders — `KartSkinConfig.findTemplate` handles both).
- `Source`: `"Garage"` = buyable for `Price`; `"Crate"` = drop-only, `Price` ignored;
  `"Gamepass"` = carried by the `ShopConfig.Gamepasses` row named in `Gamepass`
  (see [Gamepass skins](#gamepass-skins-kart5_vip)).
- `Icon` (optional) = the garage tile art. Without it the tile keeps the template's own art.
- A model used as a skin is hidden from the roster as its own kart, via
  `KartSkinConfig.isSkinModel`.
- `Owners` (optional) makes the skin **personal** — see [Personal karts](#personal-karts-the-1v1-stake)
  below. It is a list of UserIds, deliberately NOT `AdminAuth`: that returns true for *everyone* in
  Studio, which is the opposite of the point.

## Gamepass skins: Kart5_VIP

A skin a Robux **pass** carries rather than a price. `Kart5_VIP` is the reference, on the VIP pass.
Three pieces, and the third is the one that is easy to leave out:

1. `Source = "Gamepass"`, `Gamepass = "VIP"`, and **no `PriceConfig.Volts.ModelSkins` row**. Unpriced
   is what keeps it off both buy buttons: `buyModelSkin` refuses a price of 0 as `not-for-sale`, and
   with no `CatalogKinds.ProductIds` entry the Robux half hides too.
2. The pass's own `grant` lists it (`modelSkins = { "Kart5_VIP" }`), so a new buyer has it before
   the purchase prompt closes.
3. `KartShopService.grantGamepassSkins`, on **every** profile load. A pass's `grant` runs once ever
   — `OwnedGamepasses[name].awarded` — so everyone who bought VIP before the kart existed is already
   marked awarded and (1) and (2) alone would never reach them. The re-check is idempotent
   (`ownsModelSkin` first) and spawned, because `HasGamepass` can block on MarketplaceService.

The garage card would otherwise be a rarity line over two hidden buttons, so a locked one reads
`🔒 Legendary · VIP Gamepass` — from `KartSkinConfig.obtainedFrom`, which is nil for every other
source because a visible buy button already says where those come from.

## Personal karts: the 1v1 stake

A skin with an `Owners` list belongs to a developer and is **never sold, dropped or granted**. The
only way anyone else gets one:

> **Beat an owner in a 1v1 while they are driving it.**

The winner takes a copy; the owner keeps theirs. A winner does **not** become a target — you can only
win a personal kart off someone on its `Owners` list — so every copy in circulation traces back to
somebody beating that dev in person, and the kart can't spread on its own.

Three predicates, and picking the wrong one is the bug to watch for:

| | means | use for |
|---|---|---|
| `isPersonal(skin)` | has an `Owners` list | "is this a dev kart at all" |
| `isInnate(skin, userId)` | public skin, **or** this user is a listed owner | may be granted *freely* — starter grant, `KartDevMode` top-up, `/unlock` |
| `KartShopService.ownsModelSkin` | it is in their profile | may **equip / spawn / see** it |

`ownsModelSkin` is deliberately pure profile membership with no `Owners` check on top — a duel prize
is owned as fully as a crate drop, and gating there would let someone win a kart they could never
wear. Personal skins are gated where they **enter** the profile instead:
`GrantModelSkin` refuses one unless the recipient is innate to it or `source == DUEL_SOURCE`, which
is the single door every crate roll, product and gamepass has to fail at.

The stake is settled in `Round/Race/KartWager.luau`, wired into the payout path (`Match.payout`):

- **`KartWager.duelShape(racers, teams, teamSize, bots)`** — two racers, two teams, one per side, no
  bots. The loop knows nothing about `MatchModes`, and needn't: a 1v1 is a shape, not a label.
  A team match, a 2v1 or a bot-padded grid stakes nothing.
- The stake is the skin recorded **at the grid spawn** (`lastSpawnModelSkin` / 
  `participantSpawnModelSkin`), not read back at payout, so unequipping after the flag can't dodge
  losing it. The caller stamps it onto the result rows as `entry.racedModelSkin`, and
  `KartWager.settleFromResults` does the rest.
- No winner (nobody scored) or a disconnect → no prize, silently.

⚠️ A 1v1 is read off the **shape** of the grid, so two people who simply happened to be matched
alone stake their karts like a challenged duel would. If that turns out to be too loose, tighten
`settleDuel` in `Match`, not `duelShape`.

The winner is told via the `KartSkinWon` remote, fired only to them, and picked up by
`Controllers/Results/KartWonNotice.luau`. That controller is deliberately one function wide
(`announce`) — it routes through the shared `Notice.banner` because that is what exists today; point
that one call at the real notification system when it lands.

`Kart6_ArminSupercar` and `Kart6_ShadowDrifter` are the two in the roster. `Owners`
is a list, so a kart may belong to more than one dev and beating any listed owner in a 1v1 wins it.

Skins are different **sizes** (Kart5 is 15.1 studs, Kart5_HotShot 17.1), which the garage camera
measures off the placed model — see `padFit` in `KartShowcaseController`.

A skin whose art has an **LED face** (a `Decal` part plus `Neon*` light parts) opts into
`KartController/Effects/Driving/KartFace` with one row in its `FACES` table, keyed by MODEL name so the base
kart doesn't inherit it. Three looks — cruise / over 130 / hit — each a decal texture, a decal tint
and an LED colour; the module swaps between them off `state.velocity` and the same impact events
`CollisionFX` listens to. `Kart6_ArminSupercar` is the reference. The spectator side reacts to the
pose stream's `Collided` bit, which carries kart-vs-kart contact only — a remote kart's WALL bonk
doesn't turn its face red for onlookers, only for its own driver.

---

## Current roster

**Ability skins** — `BlackHole`: Tornado (Epic), Singularity (Legendary) · `NitroBoost`: Blue Flame
(Rare) · `Magnetizer`: Voidpull (Rare) · `UFO`: Mothership (Mythic) · `Jump`: Chopper (Epic) ·
`SlimeThrow`: Tomato Throw (Epic).

Tomato Throw is the reference **colour** skin, and takes both routes at once. Its art is a red
recolour of the base rigs at `Skins/SlimeThrow_Tomato/VFX`, but most of what the ability draws is
procedural (held gob, drip, projectile ball, lens splat), which no asset folder can reach — so the
module carries a `SKIN_LOOK` palette keyed by skin id, resolved through `lookFor(skinId)` at every
draw. A look entry may also carry its own `Image` + `Art = true`: the Tomato's on-screen splat/gobs
use the real tomato texture (its garage `Icon`), rendered brightness-only so the red art isn't
hue-multiplied into mud — the palette still recolours the wash, held ball, and drip around it. The
same palette doubles as a `rigTint` ramp that recolours the SHARED rigs, used only while a
skin has no `Skins/` folder of its own; authoring the art turns it off. Two Runtime hooks exist for
that: the `projectile` prim now resolves `projVfx`/`hitVfx` **with** the skin id (it didn't before —
the omission in the gotchas below), and a step may declare `skin = function(skinId) -> { color, tint }`
to recolour the ball and tint the rigs.

`NitroBoost` has eight more colour variants (Toxic / Inferno / Frost / Plasma / Gold Rush / Void /
Aurora / Spectrum) whose ramps are staged in `FLAME_PALETTE` but which are **not listed in the
config**, so they can't be equipped. Re-listing one is a single config row — the palette is already
there.
Only BlackHole's two have art; the rest are economy/UI stubs with no `Skins/` folder yet.

Jump's Chopper is the reference `SKIN_PLAY` variant — a different *arc* (height / distance / hang
time / air control) plus a different trick, so it plays as a distinct movement option rather than a
recolour. Everything below was learned building and then cutting a five-skin set; read it before
adding another:

- **The trick is data now.** `ChassisTilt`'s flip was a fixed single rotation at a fixed speed;
  it now reads `state.jumpFlipTurns` / `jumpFlipTime` (carried by `KartAnim`, clamped in
  `sanitize`). `TrickKind = "spin"` borrows DriftSpin's yaw renderer instead — that one keeps
  spinning after touchdown, so its `TrickTime` must stay inside the hop. `"none"` holds upright.
- **The vertical somersault belongs to the stock jump.** A skin that somersaults just reads as
  the default with different numbers, so skins yaw-spin, barrel-roll, or stay upright. Keep
  `TrickTime` under the skin's own airtime (`2 * JumpImpulse / (175 * HangGravityScale)`) or the
  rotation is still mid-turn when the kart lands and snaps upright.
- **The preview reads the trick from `SKIN_PLAY`**, on the same `TrickTime` clock and smoothstep
  `ChassisTilt` uses. Don't reintroduce per-hop `turns`/`axis` in `PREVIEW_HOPS` — that was a
  second copy that silently drifted out of sync with the ability.
- **A multi-part preview must be ONE `kit.anim`, never chained `task.delay`s.** `PreviewKit`
  cancels an anim by bumping a shared token, and a delayed callback from a superseded preview is
  not cancelled by anything — it fires, starts its own anim, and fights the new preview for the
  same offset. Clicking along the ability-skin rail queues one preview per click, so the chains
  interleave and the kart jitters between poses no matter how the choreography is tuned. Jump
  drives its whole clip (every hop, plus launch/landing VFX and sound) from a single anim that
  finds the active hop from elapsed time; copy that shape rather than scheduling beats.
- **An ability can WEAR its gear on the podium at rest** (ability-general, not skin-specific). Export
  a `ShowPiece` from the ability module and the garage mounts it whenever that ability is selected,
  clears it on tab change / exit, and takes it off for the duration of a played clip so the effect's
  own copy isn't doubled:

  ```lua
  ShowPiece = { asset = "Models/Balloon", mount = "BackMount", lift = 0.55, ahead = 0.30 },
  ```

  `asset` resolves through the normal skin chain, so an equipped skin swaps the displayed prop with
  no extra wiring. `lift`/`ahead` are fractions of the kart's **own bounding box** (`kit.garagePose`,
  also callable from a Preview) — race mounts are framed from a chase camera and sink into the
  bodywork under the podium's 3/4 front shot, and sizing off the box makes one pair of numbers work
  across a 12-stud kart and a 22-stud one. `clear` seats the prop on the roofline first, and is
  **only** for something that sits on the kart: it measures the bounding-box bottom, which on a
  hanging prop is the end of its strings, so it launches balloons a full string-length skyward.

  A piece that has to **move** supplies `build = function(kart) -> Instance?` instead and constructs
  its own (DiscoFever's ball hovers and spins). Whatever it returns is tagged and destroyed by
  `clearShowpiece`, so it must not schedule its own cleanup, and a per-frame loop should end itself
  on `inst.Parent == nil`.

  Sizing is on you: the podium lens frames one kart from ~28 studs at 44° FOV, barely 11 studs of
  half-frame, so race-scale offsets go off-screen. DiscoFever hangs its showpiece ball at 8 studs
  against a race hang of 15.
- **`ChassisTilt`'s axis mapping is not the intuitive one.** It poses the trick as
  `CFrame.Angles(roll, 0, flip)` — a barrel roll is the **X** component and a somersault is **Z**,
  because kart forward is `-X`. Getting these backwards in a preview shows a barrel roll as a
  vertical somersault, which looks like a choreography problem and isn't.
- **Two unused sim hooks are still wired**, left from skins that were cut: `state.jumpBouncesLeft`
  / `jumpBounceImpulse` / `jumpBounceDecay` (the Integrator's landing edge re-launches instead of
  ending the hop — a pogo chain) and `state.fallGravityScale` in `AirborneStep` (extra gravity
  while descending only — a slam). Both are inert unless a variant sets `Bounces` or
  `FallGravityScale`, and Jump's step always writes both so a stale value can't leak into a later
  hop. They're free to use, or free to delete if no skin ever wants them.
- **Cooldown is not a per-skin lever.** `AbilityService` reads it off the static ability
  descriptor, so a `Cooldown` in `SKIN_PLAY` would silently do nothing. Balance inside the arc.

**Kart skins** — Kart1 HoverKart (Mythic) · Kart1 Skateboard (Admin) · Kart2 Voltquad (Epic) ·
Kart3 Ambulance (Epic) · Kart4 Apex GT (Epic) · Kart4 denis (Legendary) · Kart5 Hotshot (Legendary) ·
Kart5 Slime (Epic) · Kart5 VIP (Legendary) · Kart6 Hypercar (Legendary) · Kart6 Armin's Supercar (Admin) ·
Kart6 Shadow Drifter (Admin) · Kart6 The Cheeser (Admin) · Kart7 Road Hog (Rare) · Kart7 Tank (Admin).
All `Crate` except denis, which is `Garage` — the one kart skin sold outright rather than dropped —
and VIP, which is `Gamepass`.

Armin's Supercar, Shadow Drifter and The Cheeser each belong to one person and are won off
that owner in a 1v1; see [Personal karts](#personal-karts-the-1v1-stake). Tank and Skateboard use the
same `Owners` mechanism but list the whole admin roster, so they are staff-only rather than winnable.


**Skateboard** is the one skin whose driver doesn't sit. It ships its own
`DriverAnimations.Kart1_Skate` pack, which is the only pack using the optional clips `DriverAnims`
supports beyond the 9 required ones — `DriftingLeft/RightStart|Loop|Stop`, `Jumping`, `ToMove` —
and it has no `Braking`/`BrakingStop`, so `ToBrake` freezes on its last frame instead. The standing
pose comes from two attributes on the pack folder, both read live and honoured by the race and the
garage podium alike: `SeatFix` (Vector3 studs) overrides the global `Kart_DriverSeatFix`, and
`SeatRot` (Vector3 Euler degrees, YXZ) turns the driver to face somewhere other than the way the seat
does. `SeatRot` is pack-only; no kart needs a global one. See `DriverAnimator`.

**This pack ships `SeatRot (0, 0, 0)`, and that is not an oversight.** The skate clips bake the
sideways stance into their own root track — measured yaw of −70° (Idle) to −87° (Moving/Jumping). On
an `AnimationConstraint` rig, which is every current avatar, that root motion **cannot be cancelled**:
writes to the constraint's `Transform` are discarded. So the clip turns the rider and any `SeatRot`
stacks on top of it. A preview that zeroes the root will disagree with the game by exactly that yaw —
which is how `(0, 90, 0)` got saved and looked 90° wrong in-game. The same applies to the root's
baked TRANSLATION: it lands in-game too, and animates, so the rider bobs a little by design.
`SeatFix.Y` is fitted against the deepest clip (`Jumping`), not the average.

Two optional fields on the skin ROW cover the rest of the mismatch, both because a skateboard's
bodywork is not its silhouette — the rider is. `KartConfigs.resolveForModel` applies them by model
name, the same way `Sounds` is applied, and both only ever GROW the measured box:

- **`HitboxHeight`** (6) — the wall probe normally runs body-bottom to bounding-box top, which on
  the board is 0.45 studs. `Wallcast` caps the step-climb band at the probe's own height, so the
  board's clearance came out at **−0.05** and a 0.3-stud lip stopped it dead. At 6 it gets the same
  3.0-stud clearance every kart has. Grows upward from the body bottom, so ride height is untouched.
  Reaches `Spawn` as `stats.ProbeHeight`.
- **`CameraHalfHeight`** (4.5) — `KartCamera` frames off the measured half-height, which here is
  0.54, so the lens sat at deck level. Framing only; nothing physical reads it.
- **`CameraLookDown`** (2.5) / **`CameraDistBonus`** (5) / **`CameraHeightBonus`** (3) — aim point
  dropped, rig pushed back and up. The two bonuses are added AFTER the size reframe and the speed
  swing so they land as authored studs rather than being scaled away on a small model.
- **`CameraYTauScale`** (0.3) — multiplies the camera's vertical follow tau. The shared taus blend
  `GROUND_Y_TAU 0.08` → `AIR_Y_TAU 0.50` as you leave the ground, which is right for a kart meeting a
  ramp nose-first and half a second of lag for a board rocketing up one.
- **`WheelSpinScale`** (0.35) — roll is speed/radius, unwatchable on a 0.22-stud wheel.

It is also the only skin using **`Play`**, the driving override: more yaw authority than the ATV
under it (`HighSpeedYawRate` 1.2 → 1.55 is the one that matters), a later `YawRateRampSpeed`, a
harder-biting `SteerCurveExp`, `AirYawRateMultiplier` 0.4 → 0.7 because the hop leaves you airborne
constantly, and a stronger brake. A board turns on the rider leaning, not a steering rack.

These were briefly model attributes and are deliberately not any more: `KartTemplates` is place-only
content that does not live in `src`, and attributes set on it went missing between sessions. A value
the game depends on belongs in a config file.

Kart-vs-kart contact still uses the measured extents, so the board stays a small target — only the
wall band and the camera were lied to, deliberately.

**Space is an ollie, plus one air hop** (`KartController/Views/Own/SkateHop.luau`, opt-in by model name like
`TankSlam`). Not an ability: no slot, no cooldown, no remote — it writes the same sim fields Jump's
`Apply` does, on the kart the client already simulates, at 55 / 45 impulse against Jump's 110. While
it is attached `InputGather.slowIsHop` suppresses `slow`, because Space is the handbrake everywhere
else and a skateboard has none; S still brakes, so `ToBrake` still plays. The `Jumping` clip needs no
wiring — `DriverAnimator`'s air layer keys off `state.onGround`, which the hop clears.

It has **no sounds authored yet**, and unlike other skins that matters — an unset `EngineIdle` falls
back to `Car Idle`, so a parked board sounds like an idling car. The five rows it needs are listed in
`docs/audio.md`.
`Kart4_BananaDenis` (displayed as "denis") is the reference for a skin with its own engine voice on a
kart that already has one: its four `SoundLibrary.Karts.Kart4_BananaDenis` entries override Kart4's
per role, and the base kart keeps its own. It is also the one skin whose `Name` is deliberately not
its `Id` suffix — the Id/Model pair is what ownership and the sound lookup key off, so a display
rename never touches them.

## Kart skin VFX

Ship every effect **disabled**; the race turns them on. Nothing runs in the garage.

- `VFXContainer.Drifting` / `TireTrails` / `SideTurns`: `KartFX` picks one at a time (particles, trails and beams).
- An effect pinned to a **wheel** (it has to spin with it) carries the attribute `KartFX = "Driving"`
  and burns whenever the kart is moving on the ground.
- `VFXContainer.Boost`: the skin's **own boost flame**, authored in place on its pipes. `NitroFlames`
  switches it on for a boost instead of mounting the shared nitro pack, untinted. The drift jet stays
  the shared one, because its blue is the "boost is charged" read.

`Kart6_Cheese` is the reference for all three.

## Gotchas

- Omitting `skinId` from an `Assets.*` call silently resolves the base — the skin just does nothing.
- A skin override must reuse the **base** leaf name, or it overrides nothing.
- An empty skin folder deliberately falls through to the base.
- Gameplay belongs in `SKIN_PLAY`, never an art attribute.
- Preview audio and `playVFXAt` are not skin-aware.
- Art assets live in the **place file**, not the repo — only the configs are in `src/`.

## Related

- `docs/ability-sounds.md` — audio lookup, per-ability sound table, skin-gap reporting.
- `src/ReplicatedStorage/Scripts/Abilities/Util/Assets.luau` — the resolver (authoritative).
- `src/ServerStorage/AbilityAssetManager/` — the Scan → Report plugin.

## Limited kart skins

A kart skin row may carry `Limited = <n>`: **that many copies will ever be sold, game-wide**. It is
the only finite thing in the game — every shelf (`KartStockConfig`, `StockShopConfig`,
`HourlyShopConfig`) runs on the clock, and a shelved item never runs out, it just rotates away.

Today that is one row: **Amethyst Truck** (`Kart7_AmethystTruck`, Mythic, Robux 1999, 250 copies).

- The count is one DataStore key per id (`Economy/LimitedStockService`, store `LimitedStock_v1`),
  holding `sold` plus the buyers making up that number. Keyed on the buyer, so re-running a receipt
  cannot spend a second copy, and a server hop cannot reset anything. **Renaming the store orphans
  every sale ever made.**
- Three gates, and all three are needed. `Catalog.canBuy` refuses the prompt at zero, so nobody is
  offered one that is gone. The receipt handler *claims* before it grants, and a receipt that beats
  the last copy home is paid back in Volts rather than kept — the cap is only real if the last copy
  can be refused. The client (`Shared/LimitedStock`) is advisory: it paints the readout and greys the
  press, and cannot be trusted, because the count moves on other servers between pushes.
- A failed DataStore read answers with the FULL supply rather than "sold out". Refusing every buyer
  over a blip is worse than the handful of copies an over-sell costs.
- Sold out keeps its card on both surfaces, reading `SOLD OUT` (`StockText.SOLD_OUT`) — deliberately
  not `No Stock!`, which promises a rotation that will never come. In the garage that is the one
  block with no way out, so the CTA does not offer the trip to the shop.
- **Three surfaces**, all drawing the same advisory count. The garage card
  (`GarageRefresh.paintLimitedStock`); the shop's **Limited** shelf (`ShopLimited`, a section of the
  fullscreen page between Bundles and Hourly — no rail tab, because the authored rail is full); and the
  training-room podium with its sign (`Lobby/World/LimitedSkinDisplay`, tags `LimitedSkinDisplay` /
  `LimitedStockSign`). The remainder is worded by `StockText`: `limitedRatio` where the art has room for
  the total (`137/250 LEFT`), `limitedReadout` where it doesn't, and `limitedTotal` (`250 EVER MADE`)
  before the first push lands — never a guessed number.

**Robux only, on purpose.** A Volts price would let the shelf economy drain a supply that never comes
back. Its dashboard product is pinned by id (`CatalogKinds.ProductIds`, 3711417964), so renaming it on
the dashboard cannot unlist the skin or orphan its receipts — see `docs/monetization.md`.
