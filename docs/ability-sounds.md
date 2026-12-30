# Ability sounds

How ability audio resolves, what each ability asks for, what's still missing, and the recipe
for adding sound to a new ability or skin.

Audit date: 2026-07-20. The "live" column reflects the place file at that time — re-run the
audit snippet at the bottom before trusting it.

## How lookup works

Ability audio lives in the **place file**, not the repo:

```
ReplicatedStorage.Assets.AbilityAssets.<AbilityId>.Sounds.<Name>          -- Sound instance
ReplicatedStorage.Assets.AbilityAssets.<AbilityId>.Skins.<SkinId>.Sounds.<Name>   -- skin override
```

`Assets.playSound(abilityId, name, parent, volume?, skinId?)`
(`src/ReplicatedStorage/Scripts/Abilities/Util/Assets.luau`) clones `Sounds/<Name>`, parents it to
`parent` (a BasePart — that's what makes it positional), plays it, and Debris-cleans after
`max(TimeLength + 0.25, 5)`.

Three rules fall out of that:

- **Names are exact and case-sensitive.** `FindFirstChild` with no fuzzy match. A typo = silence,
  not an error.
- **Missing is not an error.** Every lookup returns `nil` and the ability carries on. Audio is an
  upgrade, never a dependency — which is exactly why a missing sound can sit unnoticed for months.
- **A skinId resolves `Skins/<skinId>/Sounds/<Name>` first, then the base name.** So a skin only
  needs to author the sounds it wants to *change*; anything it omits falls through to the default.

### Looped / sustained sounds do NOT use playSound

`playSound`'s Debris timer would cut a loop short. For a sustained bed, `Assets.get` the Sound and
own its lifetime yourself — see `BlackHole.luau` (`Sounds/Hum`) and `UFO.luau` (`Sounds/Hovering`):

```lua
local hum = Assets.get(ABILITY_ID, "Sounds/Hum", skinId)
if hum and hum:IsA("Sound") then
    hum.Looped = true
    hum.Parent = humAnchor   -- a BasePart, so it's positional
    hum:Play()
    scope:Add(hum)           -- Scope owns the cleanup
end
```

### Raw-id fallback

`Assets.playSoundWithFallback(abilityId, name, parent, volume, fallbackId, fallbackVolume?, skinId?)`
plays the authored asset if present, else a hardcoded `rbxassetid://`. Use it when an ability must
be audible before the asset folder is filled. `Shockwave`, `TNTDrop` and `SlimeThrow` do this.

### Garage previews

An ability's `Preview(kart, kit, ctx)` uses `kit.sound(name, volume?)`, which resolves the same
`Sounds/<Name>` folder through the equipped skin and auto-stops when the preview ends. It force-sets
`Looped = false`, so a sustained bed plays once rather than droning past the clip.

## Range and loudness

Authored Sounds ship on Roblox's defaults — `RollOffMinDistance` 10, `Inverse` — which is
intimate-object range and made abilities near-inaudible at race spacing. `VFX.tuneSound`, applied
inside `Assets.get` (and to the raw-id fallbacks in `VFX.playSound`), gives every ability sound:

- **min 40 / max 500 studs, `InverseTapered`** falloff, **set** on every sound, not raised. It used
  to be min 90 / max 1200 raise-only, which sounded like every ability was cast next to you: Roblox's
  default `RollOffMaxDistance` is **10000**, so the raise-only max never applied and every cast
  carried across the whole map. Both numbers are now flat — tune them in `Util/VFX.luau`, and don't
  reintroduce raise-only without accounting for that default.
- **×1.0 gain**, clamped at `Volume` 2 — the master ability level. It was ×1.5 to carry over the
  engine and tyre loops; those were turned down, so this came down with them.

The `volume` argument at every call site (`Assets.playSound(..., 0.7, ...)`, `kit.sound("Pop", 0.6)`)
stays a **relative mix value** — how loud this beat is against the other ability sounds. It runs
through `VFX.gain` on the way in. Both constants live at the top of `Util/VFX.luau`; tune them there,
not by editing 20 call sites.

Anything that sets `Volume` itself *after* `Assets.get` must wrap it in `VFX.gain` or it opts out of
the master gain (`UFO`'s hover bed and `BalloonRig`'s wind loop do this). The garage preview is the
deliberate exception: it plays 2D under `SoundService`, where the spatial gain isn't wanted.

## Naming

- Match the beat, not the asset: `Raise` / `Break`, `Spawn` / `Despawn`, `Vanish` / `Reappear`.
- Spaces are fine and already in use (`Turbo Fizz`, `Car Disappear`).
- A skin override MUST reuse the base name — that's the whole resolution mechanism. A tornado's
  wind loop is still `Sounds/Hum` if the base ability calls it `Hum`.

## Current state

Everything below is what the **code actually asks for**, cross-checked against the place.

| Ability | Sound(s) code requests | Live in place | Notes |
|---|---|---|---|
| BEWARE | `Spawn`, `Break` | `Spawn` only | `Break` plays when a kart runs into the wall; missing, so it falls back to a quieter `Spawn` |
| BalloonBoost | `Liftoff`, `Pop`, `Wind` | ✅ | `Wind` is a looped bed held for the whole float, hand-managed — skin-only, the stock bunch has none and resolves nil |
| BlackHole | `Hum` | ✅ | looped, hand-managed |
| CloneCar | `Spawn`, `Despawn` | ✅ | |
| DiscoFever | `DiscoMusic`, `ToPlayers` | ✅ | `ToPlayers` is the per-dancer bed, looped on each affected racer for as long as they're in range — skin-only, the base party has none |
| DiveStomp | `Stomp` | ✅ | |
| FreakyFriday | `Car Disappear`, `Car Summon` | ✅ | code also tries misspelling `Car Dissapear` as a fallback |
| GiantMode | `Grow`, `Shrink` | ✅ | |
| Invisibility | `Vanish`, `Reappear` | ✅ | |
| Jump | `Boing` | ✅ | |
| Magnetizer | `Chime` | ✅ | |
| MiniMode | `Grow`, `Shrink` | ✅ | |
| NitroBoost | `Turbo`, `Turbo Fizz` | ✅ | |
| OilSpill | `Spill`, `Skid` | ✅ | `Spill` on the press; `Skid` on the victim's kart the frame they cross a slick, throttled to one per crossing |
| Rocket | `Launch`, `Boom` | ✅ | |
| Shield | `Raise`, `Break` | ⚠️ | `Block` is called on every refused hit and does not exist — `playSound` returns nil silently, so the impact ripple currently plays mute. Add `Sounds/Block` to the Shield asset and it wires itself. |
| Shockwave | `Boom` | ✅ | + raw-id fallback |
| SlimeThrow | `Throw`, `Splat` | ✅ | + raw-id fallback |
| TNTDrop | `Boom` | ✅ | + raw-id fallback |
| UFO | `Hovering` | ✅ | looped, hand-managed |
| **FlashFreeze** | `Crack` | ⚠️ **empty** | Sound instance exists with **no SoundId** — silent |

### Staged but unwired

These have a Sound in the place and a `SoundManifest` entry, but **no code plays them**. Either wire
them up or drop them: `CutTheBrakes/Screech`, `SmokeScreen/Hiss`,
`SpikeStrip/TirePop`, `TripMine/Alarm`.

## ⚠️ SoundManifest has drifted

`src/ServerStorage/AbilityAssetManager/SoundManifest.luau` maps asset ids onto sound names and feeds
the AssetManager plugin's **"Fill Sounds"** action. Its `ABILITY` table no longer matches what the
code asks for. Running Fill Sounds today would create *wrongly named* Sounds alongside the correct
ones — the ability would keep resolving the right one, so the damage is clutter and confusion, not
breakage.

| Manifest says | Code actually wants |
|---|---|
| `BEWARE/Jumpscare` | `BEWARE/Spawn` |
| `NitroBoost/Ignite` (+ TODO `Fizzle`) | `NitroBoost/Turbo`, `NitroBoost/Turbo Fizz` |
| TODO `FreakyFriday/Chime` | `FreakyFriday/Car Disappear`, `Car Summon` |
| TODO `UFO/Hum` | `UFO/Hovering` |
| *(absent)* | `DiveStomp/Stomp`, `DiscoFever/DiscoMusic`, `FlashFreeze/Crack` |

Fix the manifest to match the code, not the other way round — the place file is already correct.

Skin overrides live in a separate `SKIN` table, keyed `[abilityId][skinId][name]` and filled to
`AbilityAssets/<id>/Skins/<skinId>/Sounds/<name>` by the same Fill Sounds pass.

Also flagged inside the manifest: `Jump/Boing` originally carried the same asset id as
`TNT Explosion`, which looks like a copy-paste slip. Worth an ear check.

## Tracking what SKINS are missing

A skin silently inherits anything it doesn't author. That's usually correct — `BlackHole_Singularity`
*should* inherit the base `Hum`, because it is the singularity. So "skin has no override" can't be
flagged on its own without drowning the report in false positives.

Instead the skin **declares** what it must author itself, via `Needs` in
`src/ReplicatedStorage/Config/AbilitySkinConfig.luau`:

```lua
BlackHole = {
    { Id = "BlackHole_Tornado", Name = "Tornado", Rarity = "Epic", Price = 1500,
      Needs = { "Sounds/Hum" } },          -- a funnel cloud must not drone like a black hole
    { Id = "BlackHole_Singularity", Name = "Singularity", Rarity = "Legendary", Price = 3000 },
},
```

`Needs` holds asset **paths** (`"Sounds/Hum"`, `"VFX/Burst"`, `"Models/Foo"`), so it covers VFX and
Models too, not just audio.

The Asset Manager plugin's **Scan → Report** then has an `ABILITY SKINS` section listing, per skin:
declared needs with OK/MISS/EMPTY, and what it actually overrides. `skin-gaps` appears in the
summary line. Current output:

```
skins found = 6, skinGaps = 1
  BlackHole/BlackHole_Tornado     needs=[OK Sounds/Hum]  overrides=[Sounds/Hum, VFX/Tornado]
  BlackHole/BlackHole_Singularity needs=[]  overrides=[Models/BlackholeAura, VFX/BlackHole, VFX/RocksEffect]
  Magnetizer/Magnetizer_Voidpull  <-- NO SKIN FOLDER
  NitroBoost/NitroBoost_Blue      <-- NO SKIN FOLDER (expected: its art is a sibling VFX part)
  UFO/UFO_Mothership              <-- NO SKIN FOLDER
  Jump/Jump_Chopper               needs=[MISSING Sounds/Boing, MISSING VFX/Wind Effects]
```

**When you add a skin:** if its new look implies different audio, add the sound name to `Needs`
straight away — even before the asset exists. That's the whole point: the gap becomes visible in the
report instead of shipping the base ability's audio under a new skin and nobody noticing.

## Sounds we still need

### FlashFreeze

`Sounds/Crack` exists with an empty `SoundId`. Needs a real id — an ice shatter/crack.

### Jump — Chopper skin

`Sounds/Boing` (a spring under a helicopter) and `VFX/Wind Effects` are both declared in `Needs` and
still missing. Wants a rotor spin-up.

## Skin audio already in place

| Skin | Path | Sound |
|---|---|---|
| `BalloonBoost_Paraglider` | `Skins/BalloonBoost_Paraglider/Sounds/Liftoff` | canopy deploy, replacing the balloon inflate |
| `BalloonBoost_Paraglider` | `Skins/BalloonBoost_Paraglider/Sounds/Wind` | looping wind held for the whole glide — a beat the base ability has no equivalent for |
| `BlackHole_Tornado` | `Skins/BlackHole_Tornado/Sounds/Hum` | funnel roar, replacing the singularity's collapse drone |
| `DiscoFever_Sun` | `Skins/DiscoFever_Sun/Sounds/DiscoMusic` | sunrise swell, replacing the disco track |
| `DiscoFever_Sun` | `Skins/DiscoFever_Sun/Sounds/ToPlayers` | looping fire bed worn by every racer the sun catches |

## Adding sound to a new ability

1. Decide the beats and name them for what they *are* (`Launch` / `Impact`, not `sfx1`).
2. In the ability module, call at each beat:
   ```lua
   Assets.playSound(ABILITY_ID, "Launch", body, 0.7, skinId)
   ```
   Pass `skinId` (from `Karts.getSkin(kart, ABILITY_ID)`) or skins can never override it.
   For a sustained bed use the `Assets.get` + `Looped` + `Scope` pattern above instead.
3. Mirror it in `Preview` with `kit.sound("Launch", 0.7)` so the garage matches.
4. Create the Sound in the place at `AbilityAssets/<Id>/Sounds/Launch`, or add it to
   `SoundManifest.ABILITY` and run **Fill Sounds** from the AssetManager plugin.
5. Add a row to the table above.

Gotchas that have actually bitten:
- Parent to a **BasePart**, not a Model/Folder, or the sound is non-positional.
- Don't `playSound` a loop — the Debris timer truncates it.
- A skin override must reuse the **base** name.

## Re-running the audit

Paste into the Studio command bar (Edit mode) to dump what's actually in the place:

```lua
local aa = game:GetService("ReplicatedStorage").Assets.AbilityAssets
for _, ab in aa:GetChildren() do
    local sf = ab:FindFirstChild("Sounds")
    local list = {}
    if sf then
        for _, s in sf:GetChildren() do
            list[#list + 1] = s.Name .. ((s:IsA("Sound") and s.SoundId == "") and " (EMPTY)" or "")
        end
    end
    print(ab.Name, sf and table.concat(list, ", ") or "<no Sounds folder>")
end
```

Cross-check against what the code asks for:

```
rg "playSound\(|playSoundWithFallback\(|kit\.sound\(|Sounds/" src/ReplicatedStorage/Scripts/Abilities
```

## The SFX bus

Every ability sound is routed onto the `SFX` SoundGroup by `Assets.get`, which is the single door all
of them come through — one-shots, the hand-managed loops, skin overrides, and Sounds buried inside an
authored VFX rig. That group is what the settings panel's SFX toggle/slider actually moves, so a new
ability needs to do nothing to obey it. Two things can't be routed at the call site and are adopted
client-side by `Controllers/Audio/SfxBus` instead: sounds created on the **server**, and sounds
**authored into the place** that play themselves.

Don't set `SoundGroup` by hand on an ability sound. A group that isn't nil is treated as Music.

## Related

- `src/ReplicatedStorage/Scripts/Abilities/Util/Assets.luau` — the loader (authoritative).
- `src/StarterPlayer/.../Controllers/Audio/SfxBus.luau` — the SFX mixer + stray adoption.
- `src/ServerStorage/AbilityAssetManager/SoundManifest.luau` — id→name map + the kart/race/UI
  `LIBRARY` (engine, boost, tyres, impacts). Non-ability audio resolves via `Scripts/SoundKit`.
- `src/ReplicatedStorage/Config/AbilitySkinConfig.luau` — which skins exist per ability.
