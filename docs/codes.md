# Redeem codes

Players type `/code OVERTAKE` in chat. That is the whole player-facing surface — there is no authored
UI for it yet.

Codes work with **no setup at all**: `Config/CodeConfig.BuiltIn` ships with the place. The Roblox
config below exists only so you can add or retire codes **without republishing**.

---

## How to add a code (the short version)

1. Studio → **`File → Open Configs`** (or Creator Hub → your experience → **Configs**)
2. Find the key **`codes`** — create it if missing, type **JSON**
3. Add one line to the object
4. **Publish**
5. Set `CodeConfig.UseLiveConfig = true` and ship it — **once**. It is `false` while the key does not
   exist, because reading a missing key makes the ENGINE log
   `ConfigService: Config value not found for key codes` on every read, and that warning is not
   something the game can pcall away. Built-in codes work with it either way.

Live servers pick it up in seconds. No restart, no place update.

### The value is ONE object holding EVERY code

Not one config key per code. One key called `codes`, whose value is:

```json
{
  "OVERTAKE": { "volts": 150 },
  "WELCOME": { "volts": 100 }
}
```

Adding a code = adding a line to that object:

```json
{
  "OVERTAKE": { "volts": 150 },
  "WELCOME": { "volts": 100 },
  "SUMMER2026": { "volts": 200, "expires": "2026-09-01", "maxUses": 1000 }
}
```

The **key is the code name**, the **value is what it gives**.

---

## What ships in the place

`CodeConfig.BuiltIn`, deliberately modest — a race pays 5–10 Volts, and nothing here grants a kart, an
ability or anything that changes how you race.

| Code | Gives |
|---|---|
| `OVERTAKE` | 150 Volts |
| `NITRO` | 125 Volts |
| `WELCOME` / `THANKYOU` | 100 Volts |
| `SUNNYDAY` | 90 Volts |
| `PITSTOP` | 80 Volts |
| `VOLTRUSH` | 75 Volts |
| `GRIDSTART` | 70 Volts |
| `LAPONE` | 60 Volts |
| `RACEDAY` | 60 Volts + 1 Volt Cache |
| `DRIFTKING` | 50 Volts |
| `TOOLBOX` | 5 Scrap |
| `FRESHPAINT` | Crimson spray |
| `CITRUSBURST` | Citrus spray |
| `FREESPIN` | 1 Basic Skin Wheel (capped at 25,000 total) |

Retire any of them from the live config — same name, past `expires`.

---

## Fields

| Field | Type | Meaning |
|---|---|---|
| `volts` | number | Volts paid |
| `paints` | array | Paint ids — `Crimson`, `Citrus`, `Emerald`, `Slime`, `Rainbow`, … |
| `items` | object | `{ "volt_cache": 2 }` — ItemConfig id → quantity |
| `karts` | array | `Kart1`…`Kart7` |
| `abilities` | array | `MiniMode`, `Rocket`, `BlackHole`, … |
| `modelSkins` | array | `Kart7_RoadHog`, `Kart6_Hypercar`, … |
| `abilitySkins` | array | `NitroBoost_Blue`, `Rocket_Wingman`, … |
| `rentals` | array | `[{ "rarity": "Epic", "minutes": 30 }]` — a TEMPORARY ability as a tradeable token (`docs/trading.md`). `minutes` must be 15, 30 or 60; `rarity` rolls one of that tier the player doesn't own, or name an `ability` outright |
| `expires` | string | `"YYYY-MM-DD"` UTC, inclusive. Omit = never |
| `maxUses` | number | Total across all players. Omit or `0` = unlimited |
| `note` | string | For you. Never shown to players |

Any combination stacks in one code. These are `ShopConfig.Grant` fields — the same vocabulary
products, gamepasses and crate drops use — so anything grantable anywhere is grantable by a code.

Names match **case-insensitively** and are trimmed: `  overtake ` redeems `OVERTAKE`.

---

## Commands

| Command | Who | What |
|---|---|---|
| `/code <CODE>` | everyone | Redeem. `/redeem` is an alias |
| `/codes` | admin | List every live code with its reward and expiry |
| `/codes export` | admin | Print the live set as JSON — copy, edit, paste back |
| `/codes reload` | admin | Force a re-read. Says "built-ins only" if there is no snapshot |

`/codes export` is the intended edit loop: it starts you from what is *actually* live rather than from
whatever you think you published.

---

## Testing without touching live

In Studio, before the service reads it:

```lua
game:GetService("ConfigService"):SetTestingValue("codes", { TESTCODE = { volts = 999 } })
```

Local to your session. `ClearTestingValue("codes")` undoes it.

---

## Gotchas

- **A live entry REPLACES a built-in of the same name.** That is how you retire a shipped code —
  redefine it with a past `expires`. Deleting it from the config just falls back to the built-in.
- **Redemptions are permanent per player** (`RedeemedCodes` on the profile), so re-enabling an expired
  code never lets anyone claim it twice.
- **Staged is not published.** A staged config change reaches nobody.
- **`UseLiveConfig = false` means the config is never read at all.** That is the shipped default (see
  step 5); a published `codes` key changes nothing until it is flipped.
- **Wrong key name or type = silence.** If `/codes` shows only the built-in list after publishing, the
  key is not named exactly `codes` or is not typed JSON.
- **A code that lands nothing is not consumed.** If every unlock in it is already owned, the redemption
  is rolled back rather than burned, so it still pays out for a player it can still reward.
- **`maxUses` is best effort.** It is a DataStore counter (configs are read-only to a running server),
  correct under normal load but not exact inventory. Do not use it for anything you cannot over-issue.
- **Nothing here is client-authoritative.** The client sends a string; existence, expiry, per-player
  history and the cap are all decided server-side.

---

## Where the code lives

| File | Role |
|---|---|
| `Config/CodeConfig.luau` | Shape, built-in codes, the config key name, limits |
| `Services/Economy/CodeService.luau` | Reads the config, validates, redeems, grants |
| `Services/KartService/Admin/AdminCommands.luau` | `/code` (public) and `/codes` (admin) |
| `Core/DataService/DataTemplate.luau` | `RedeemedCodes` — per-player redemption history |

The live set is read through **`ConfigService`** (server-only), refreshed off the snapshot's
`UpdateAvailable` signal — there is no polling. A running server **cannot write a config**, which is
why there is no `/codes add`; edits go through Creator Hub, Studio, or the Open Cloud Configs API.

See also: `docs/prices.md` for what things cost.
