# Audio

Who owns what, and the one rule that keeps the settings sliders honest.

## The rule

**The SFX slider is a `SoundGroup` fader.** A Sound that never gets `SoundGroup` assigned is deaf to
it *forever* — there is no second chance, which is why a looped engine bed built once per spawn could
outlive every setting change for the whole session. So: never build a bare `Instance.new("Sound")` on
the client. Go through a door that routes.

Two faders, and they are the only two: `SoundService.SFX` and `SoundService.Music`. Neither exists in
the place file; both are created at runtime. A non-nil `SoundGroup` means "already spoken for", which
is how routing tells Music apart from everything else.

## The modules

| Module | Owns |
|---|---|
| `Scripts/SoundKit` | the library lookup **and** the SFX group: `sfxGroup()` creates it, `route(inst)` puts an instance + its descendants on it, `get`/`fromId`/`play` route for you |
| `Controllers/Audio/SfxBus` | the SFX mixer: applies enable/volume, and adopts strays (see below) |
| `Controllers/Audio/MusicController` | the Music group, playlist, crossfade, ducking |
| `Controllers/Shared/UiSound` | **the** non-positional cue emitter — throttle, tuning, cleanup. Every panel's clicks/ticks/whooshes |
| `Controllers/Audio/CharacterSfxController` | footsteps; mutes the Roblox defaults it replaces |
| `Controllers/KartController/Audio/*` | engine, boost, rev — positional, parented to the kart body |
| `Abilities/Util/Assets` | every ability sound, routed at clone time |

`Controllers/Lobby/Garage/GarageAudio` is the shape to copy for a new area's voice: it decides WHICH
cue and how it's tuned, and hands the playing to `UiSound`. It does not own an emitter.

## Routing doors

Use one of these and the slider works. Anything else is a bug.

```lua
SoundKit.get(name)                       -- clone, you parent + play it
SoundKit.play(name, parent, volume)      -- clone, parented, played, auto-cleaned
SoundKit.fromId(rbxassetid)              -- raw id, when the library entry isn't authored yet
UiSound.play(name, volume, speed)        -- non-positional UI cue (throttled)
Assets.playSound(abilityId, name, ...)   -- ability audio; see docs/ability-sounds.md
```

For a sustained bed, `Assets.get` / `SoundKit.get` the Sound and own its lifetime — the `play`
helpers Debris-clean on a timer that truncates a loop.

## Music is never a library entry

A Sound replicated to the client is downloaded **and decoded** whether or not it ever plays —
measured 141/141 library sounds loaded on an idle client, ~10 MB per stereo minute. Short SFX are
cheap and need to be instant, so the library carries them; music is ~2 minutes a track, so a music
Sound in `SoundLibrary` charges every client ~20 MB for silence. Tracks therefore live as raw
`rbxassetid://` entries in `MusicConfig.Sets` only, and `MusicController` builds one Sound for the
playing track. A `{ track =, after = seconds }` entry joins the shuffle only that far into the
session, so short sessions decode one track per set, not all of them.

## An area can own the music

The garage does. `MusicController:SetAreaSet(key, setName)` puts a set (`MusicConfig.Sets.Garage`)
over whatever the round phase asks for; passing nil for the same key hands the phase back. Both sides
**resume where they left off**, so stepping in and out doesn't restart either song, and only an area
handoff stamps a resume point -- a race still opens its set on the downbeat. `SetSilenced` is the
other half of the same idea, for an area that wants the music gone rather than replaced: it fades the
group and leaves the track running underneath.

## Strays

Two categories can't be routed at the call site, and `SfxBus` adopts them on the client by watching
`DescendantAdded` on workspace / SoundService / PlayerGui:

- **Server-created sounds** (admin mothership hum, football goal cues). A group made on the server
  would replicate as a *second* `SFX` and split the routing, so `SoundKit` only ever creates one on
  the client.
- **Place-authored sounds** that play themselves. There are currently none in workspace — keep it
  that way; a Sound authored into a kart never passes through our code.

## Who destroys a sound

Every one-shot goes through `SoundKit.reap(sound, speed?)`, and nothing else may size a sound's
lifetime by hand. `TimeLength` reads **0 until the asset streams in**, so a `Debris:AddItem` measured
on a cold clone is always its own floor: a clip longer than the floor was cut off mid-cue, and every
short one sat parented for the whole floor instead of its own length. `reap` starts the clock on
`Loaded` (with a 10s grace, because a dead or private id never fires it).

- **One-shots** — `SoundKit.play`, `Assets.playSound`, `VFX.playSound`, `UiSound` all reap. Play and
  forget.
- **Loops and repeats** — build the voice ONCE at attach, parent it to the thing it belongs to, and
  destroy it in the teardown (`CollisionFX`, `EngineAudio`, `BoostAudio`'s loop and pad voices). A
  fresh `Sound` per hit is not just garbage: `Play()` on an unfetched asset makes its noise whenever
  the bytes land, which is how the boost pad ended up audibly late.
- **Anything parented to a kart, a character or a rig** dies with it, so it needs no timer — but it
  does need to be parented there rather than to `SoundService`.

## Kart voices, and what a skin can override

A kart's voice is `KartConfigs.KartSounds`, and a model skin may replace it per role via its
`Sounds` table. Those **five roles are the entire per-skin surface** — `EngineIdle`, `EngineDrive`,
`EngineReverse`, `BoostPop`, `AmbientLoop`. Each is one `SoundManifest.LIBRARY` row named
`"<SkinId> <Role>"` in `folder = "Karts/<SkinId>"`, swapped in by `KartConfigs.resolveForModel` when
the skin's model is the one spawned.

Everything else a kart makes is a hardcoded module constant, shared by the whole roster and **not
skinnable today**: `Car Skid Loop` (`EngineAudio`, drift/skid), `Land` (`EngineAudio`, touchdown),
`Boost Loop` (`BoostAudio`), `Car Bump` / `Car Slam` (contact; `Car Slam` pitched down also voices
ability Knockback / Fling / Shove in `KartImpactFXController.KNOCK_SOUNDS`), and the `Tyres` folder's
`Drift Skid` / `Tire Screech` / `Car Scrape`. Making one skinnable is the same shape as the engine
roles — add the key to `KartSounds`, read it off `stats.Sounds` instead of the constant.

There is no takeoff cue for any kart, only `Land`.

### Kart1_Skate — needed

The skateboard's roll replaces an engine outright, so its rows are load-bearing rather than flavour.
None are authored yet.

| Role | Name | What it is |
|---|---|---|
| `EngineIdle` | `Kart1_Skate EngineIdle` | Near-silence — a faint bearing tick or deck creak. **Required**: unset falls back to `Car Idle` and a parked board sounds like an idling car. Looped. |
| `EngineDrive` | `Kart1_Skate EngineDrive` | Urethane wheels on tarmac, pitch rising with speed. The main voice. |
| `EngineReverse` | `Kart1_Skate EngineReverse` | The same roll, slower and rougher — pushing backwards. |
| `BoostPop` | `Kart1_Skate BoostPop` | A hard push-kick / deck pop. No shared default, so silent if skipped. |
| `AmbientLoop` | `Kart1_Skate AmbientLoop` | Optional — trucks chattering over cracks. Looped, fixed low volume. |

`EngineIdle` + `EngineDrive` is the minimum that stops it sounding like a car. Of the shared sounds
above, `Car Skid Loop` and `Land` are the two that read worst under it: the skin has six drift clips
and a `Jumping` state, all currently scored with car tyres and a suspension thump.

## Related

- `docs/ability-sounds.md` — per-ability sound names, skin overrides, what's missing.
- `docs/skins.md` — the Skateboard skin itself and its driver-animation pack.
- `src/ServerStorage/AbilityAssetManager/SoundManifest.luau` — id→name map for the Fill Sounds plugin
  action, plus the kart/race/UI `LIBRARY` rows.
