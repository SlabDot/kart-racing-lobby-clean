# Notifications

**To reword anything, edit `Config/NoticeCore`.** Every line a toast can say lives in one of two
files — fixed lines under `Text`, lines with a name or number in them under `Say`, server refusal
codes under `Reason`, and the reward composer's fragments under `Reward`. No controller spells a
message out any more, so rewording the game is one file rather than 76 call sites.

| File | What's in it |
| --- | --- |
| `Config/NoticeCore` | the lines a normal session actually hits: a cast, a buy, an equip, a gift, an invite, a lap. Read and reword these first. |
| `Config/NoticeExtra` | the rare half: corner cases, admin paths, refusal codes most players never see. Safe to trim a `Reason` row at a time — the caller's fallback covers it. |
| `Config/NoticeConfig` | the join. Merges both (Core wins a collision and warns in Studio) and owns `fill()`. **Every caller requires this one**, so a line moves between the two files by cut and paste. |

A `Text` or `Say` key is *not* safe to delete from either file — something names it directly. A
`Reason` code is, because the caller pairs the lookup with a fallback that lives in Core's `Text`.

`Controllers/Shared/Notice` is the widget that shows them. This page is the inventory: what the game
says, where it says it, and the rules that keep it reading like one voice.

See also `docs/toast-notifications` territory in `Notice.luau`'s own header for the widget mechanics
(stacking, DisplayOrder, the authored `ToastTemplates.Line` label it clones). This page is about the
**words**.

---

## Answers vs news

Every toast is one of two things, and it decides where and how loudly it lands.

- An **answer** is caused by something the player just did — a press, a cast, a buy, a lap. It always
  shows, in every zone. A refusal with no reason is worse in a race than anywhere else.
- **News** happens *to* them: a shelf rotated on the hour, someone sent a gift, the guide moved on.
  Pass `ambient = true`. `Notice` drops it outright while the zone is `Match` or `Spectate` — the
  screen belongs to the race — and shows it across the lobby side (Lobby / Queue / Garage) and
  Training. Nothing is lost: news that matters also marks its hotbar badge, which survives the zone.

Ambient today: shelf restocks (`HotbarNotifications`), an incoming gift (`GiftPickerController`, both
the Volts and Robux paths), the post-tutorial guide (`LobbyGuideController`). Quest and achievement
completions are deliberately **not** ambient — they carry a reward line and read as a payoff, so they
stand even mid-race.

### A card instead of a line

A completed quest is the one notice that is not a text label. `Notice.card(templateName)` mounts an
AUTHORED widget into the same stack — same cap, same park, same cue — and hands it back with a
dismiss, so the caller runs its own sequence and decides when it leaves. `QuestsController` draws the
`ToastTemplates.QuestDone` card: the row opens where the bar actually stood (`before`/`target`, both
sent by QuestService), fills to the end, and only then stamps COMPLETED over it. Every template in that
folder is forced Visible = false on resolve — the art ships them visible, and one left on screen has
nothing to expire it.

### The receipt card

A TILL is the other card, and unlike the quest one it is not a caller-driven sequence:
`Notice.panel(title, body, opts?)` mounts the authored `ToastTemplates.Good` (or `.Bad` for
`kind = "bad"`) and expires it on the same clock a line toast uses. `MainTxt` takes the headline,
`Description` the half it is about.

The art carried a SECOND, older pair of these (`GreenNoti` / `RedNoti`) in a different parent, and the
code was naming that pair while the live one sat elsewhere -- so a receipt could never mount, and every
till in the game had been quietly falling back to `opts.line`. The spare pair is deleted and the
survivors renamed; see **The template contract** for why the fix was one name rather than a longer
alias list.

`RewardNotice.granted` is the only caller, which makes it every till in the game: a shop buy, the
hourly shelf, the ability stock shelf, a garage unlock, a Robux receipt.

**The title is a title, and it names the thing.** Verb AND thing, which is rule 0's own ✓ shape
(`Bought Basic Skin Wheel ×3`) — not a bare `Bought!`, which says only what the player just did, and
not a bare `Basic Skin Wheel ×3`, which is a label rather than news. The subtitle then classifies
what the title named.

| slot | holds | example |
|---|---|---|
| `MainTxt` (larger, **green or red**) | `<Verb> <thing>!` | `Bought Basic Skin Wheel ×3!` |
| `Description` (smaller, grey) | where it went | `In your Backpack` |
| `Icon` | the hotbar glyph for that same place | 🎒 |

The subtitle says **where it went**, and the badge draws the same answer. Both come from one table,
`RewardNotice.SURFACE` — a card whose icon points at the Backpack while its line reads Garage is worse
than either half alone. The tier was considered for this slot and dropped: for anything the player
deliberately bought, the tier was already on the card they clicked, and the surface to go and find the
thing on is what a receipt can still add.

| kind | title | subtitle | badge |
|---|---|---|---|
| `Volts` | `Bought 1,200 Volts!` | `Added to your balance` | Volts bolt |
| `Items` | `Bought Basic Skin Wheel ×3!` | `In your Backpack` | Backpack |
| `Karts` | `Unlocked Toy Car!` | `In your Garage` | Garage |
| `Abilities` | `Unlocked BEWARE!` | `In your Garage` | Ability bolt |
| `Paints` | `Unlocked Red Spray for ATV!` | `In your Garage` | Garage |
| `ModelSkins` | `Unlocked Hypercar!` | `In your Garage` | Garage |
| `AbilitySkins` | `Unlocked Wingman!` | `In your Garage` | Ability bolt |

The verb is `Bought` for anything untiered (an Item, a Volts payout — only a till hands those over) and
`Unlocked` for a catalogue kind, which can arrive from a purchase, a wheel, a gift or a code. A spray
names the kart it unlocked ON in the title, because which one is the difference between finding it and
deciding the game ate it. Extra rewards in the same grant append `+N more` to the title. Longest real
title measures 28 characters against a ~30 budget.

The Epic+ tier SHOUT is gone: `"Legendary!"` as a title named nothing at all. The tier is the
subtitle's first word now, where it still leads without costing the title its slot.

**The TITLE is what carries the colour.** Both card templates are a BLACK slab at 50% transparency;
the green and the red live in `MainTxt`'s authored `UIGradient`, so `kind` picking the template *is*
the verdict being written — green title on `Good`, red on `Bad`, the same channel a line toast uses.
`Notice.panel` re-enables that gradient on every mount rather than trusting it: it is one Studio
checkbox away from leaving every receipt white, and that has no other symptom. Nothing else may paint
that label (a rarity ramp on it would take the verdict off the only thing wearing it), and the
subtitle stays grey.

Nothing in that path writes a colour. The BADGE it does write, and what it
wears is the SURFACE the news is about rather than the item's own art -- a wheel receipt takes the
Backpack mark, a kart, spray or model skin takes the Garage one, an ability takes the bolt, Volts take
the bolt-in-a-coin (`RewardNotice.SURFACE_ICON` -> `IconConfig`). Those are the hotbar's own icons, so
a receipt is drawn like the button the player would press to go and look at what they got. The
authored check/cross stands wherever the caller names no surface.

`opts.line` is the one-line fallback, shown if the template is ever renamed away, so a receipt is never
lost to missing art. THERE the verb still earns its place — one label has no subtitle to put the class
in, and `Thunderbolt` on its own is not news — so it composes to rule 0's own ✓ form,
`Bought Basic Skin Wheel ×3`. Exactly one `!` per line, added by `Reward.Line` alone: every fragment
in `NoticeCore` ends bare, because they used to carry their own and an ability read
`Unlocked! BEWARE!!`. That was the LIVE path for every purchase in the game for as long as the card
could not mount.

Still lines, deliberately: every refusal (including the shop's), a gift (`RewardNotice.gifted` paints a
tier ramp on the item's name, which a two-label card has no equivalent for), and the bundle-unlock and
code-redeem confirmations, which never went through the composer.

### The template contract

`Notice` clones authored art, and every name it needs is declared in two tables at the top of the
module. Nothing in the file does a recursive `FindFirstChild`.

```lua
local TEMPLATE_HOME = "ToastTemplates"
local TEMPLATE = { line = "Line", good = "Good", bad = "Bad" }
local SLOT = {
    headline = { "TextHolder", "MainTxt" },
    body     = { "TextHolder", "Description" },
    badge    = { "Icon" },
}
```

The art is split in two, and that split is the point:

| | |
|---|---|
| `Notice.ToastTemplates` | every template, one canonical name each — `Line` `Good` `Bad` `Quest` `QuestDone` |
| `Notice.Toasts` | the stack, and **nothing but its layout** — a `UIListLayout` and a `UIPadding` |

Templates used to live in the stack itself, which is why the module carried a loop hiding "every other
authored child": the art shipped the quest card `Visible` and it parked a permanent card with nothing
to expire it. Now every template is held out of the canvas, `resolveToasts` hides the folder once, and
anything in `Toasts` is by definition one of our own clones.

`slot(card, path)` walks a declared path; `slotText` / `slotImage` wrap it with the one class check, so
no call site carries an `IsA` or a cast. A missing slot warns in Studio only, naming the full path.

A descendant search is banned here rather than merely discouraged, and the art is why:

- Each receipt card ships **two** `UIStroke`s both named `Inner`.
- `Notification` is the unread badge on every hotbar button in the game (`NewBadge`,
  `HotbarNotifications`, `GarageTiles` all look for it), so a recursive search for it inside a
  container that reaches the hotbar has more than one right answer.

Both are the shape of the bug in `state-gradients-shadow-widget-names`, where `FindFirstChild("Equip",
true)` returned a `UIGradient` and left a button both stuck visible and dead. There is no error when a
descendant search picks the wrong namesake — it just writes to the wrong instance forever.

The same rule is what `docs/ui-system.md` already says one level up ("when a name is not unique,
resolve through the container"); this is that rule applied to slots inside a template.

The art's misspellings (`Notifcation`, `GreenNotication`) are gone — renamed in Studio, with the
matching line in `TEMPLATE` changed in the same pass. That is the only way to fix one: never a second
accepted spelling in code, which is how the module ended up unable to tell two generations of the same
card apart.

### The cue

One sound per burst. Toasts come from independent systems that share a clock, so two cards in one
frame is normal and two identical thumps a frame apart is what read as a glitch. `Notice` drops any
cue within `SOUND_GAP` (0.6s) of the last — except a red toast following a green, which interrupts
once, because a refusal under a confirmation is the card that matters. Volume is `TOAST_VOLUME`
(0.32), below the UI-click default: a toast has to be noticed, not acknowledged.

Two shelves rotating on the same boundary merge into one card ("Shelves restocked") rather than
racing each other — `RESTOCK_MERGE_WINDOW` in `HotbarNotifications`.

---

## The four rules

0. **One message.** `Notice.ok(text, opts?)` / `Notice.fail(text, opts?)` take a single string. There
   is no title, no subtitle and no `"Title: body"` join — a one-line label has nowhere to put a second
   half, and a colon in the middle just spends characters announcing the sentence after it. Write the
   thing you mean:

   | ✗ | ✓ |
   |---|---|
   | `"Not enough Volts", "Opening the Volts packs…"` | `"Not enough Volts"` |
   | `"Gift sent", "Nitro Wheel went to Bob"` | `"Nitro Wheel went to Bob"` |
   | `"Party", "Bob is in a match"` | `"Bob is in a match"` |
   | `"Purchase Complete", "Basic Skin Wheel ×3 added to your Backpack!"` | `"Bought Basic Skin Wheel ×3"` |

   About **40 characters** fit at full size; past that the label drops to two half-size lines, and
   Studio warns naming the offending line. A refusal table (`REFUSAL[reason]`) is now the whole
   message, so each entry has to stand on its own — give it a fallback, never a bare `nil`.
1. **The colour is the message** — and it is the colour of the TEXT. `Notice.ok` writes green (it
   worked), `Notice.fail` writes red (it didn't); the green and red panels are gone from the LINE --
   the receipt card above is the one place a panel carries the colour again. Never pick a
   Color3 by hand. A cancelled purchase, a declined invite and a refusal are all red: nothing
   happened, and the colour says so before the words are read.
2. **Never print an ID.** A player has never seen `Kart5`, `Error404` or `not-for-volts` anywhere in
   the game. Resolve through `CatalogKinds.look` (items, karts, skins, sprays) or a refusal table.
   A raw server `reason` code is an ID as far as the player is concerned.
3. **No em dashes.** A toast is on screen for three seconds. If a line needs a dash to join two
   clauses, the second clause belongs in the body (`Notice` joins it on with a colon), or it's a
   second sentence.

---

## The catalogue

Grouped by the surface that raises it. **(g)** = green, **(r)** = red, **(g/r)** = either.

### Shop & buying

| Toast | When |
| --- | --- |
| Purchase Complete (g) | a Volts or Robux buy landed |
| Unlocked! (g) | an unlock that wasn't bought — wheel, gift, code |
| `<Tier>` Unlocked! (g) | Epic and above lead with the rarity |
| Already yours (g) | tapped a card you already own |
| Already Owned (r) | duplicate product, refunded in Volts |
| Need `<n>` more Volts (r) | priced out, and the pack that covers `<n>` is prompted with it |
| Not enough Volts (r) | the same refusal where the price is unknown: the toast alone |
| Can't buy that / Can't refresh (r) | hourly shelf refused |
| Purchase failed (r) | ability shelf refused |
| Not on sale yet (r) | bundle isn't buyable, or a limited skin with no dashboard product |
| Every copy is gone (r) | pressed a limited card that has sold out (`ShopLimited`) |
| Bundle unlocked / already own it (g/r) | `ShopBundles` |
| Code redeemed / that code did not work (g/r) | `ShopCodes` |
| Couldn't reach the server (r) | code redeem timed out |
| Shelf restocked (g) | hourly, ability and kart rotations; gated on `Setting_StockNotifications` |
| Purchases unavailable (r) | account policy blocks paid random items |
| `<item>` went to your backpack (g) | bought something you already own: a spare copy to gift or trade (`docs/trading.md`) |
| Your backpack is full (r) | the spare had nowhere to go, so the Volts came back |

### Spares & rentals

| Toast | When |
| --- | --- |
| `<name>` is yours for `<15m/30m/1h>` (g) | a rental token redeemed |
| `<name>` ran out (g, ambient) | the rental expired and the rack repaired itself |
| You already have that one (r) | pressed USE on a spare you own outright; the token is NOT spent |

#### Priced out offers the pack

`RewardNotice.shortOnVolts(cost)` is the one door for "you can't afford that", and it now does two
things: it says how much is missing, and `Controllers/Shared/VoltTopUp` prompts the **smallest Volt
pack that covers the shortfall** on the spot. Short 100 gets the 250 pack; short 1000 gets the 1200.
Nothing is spent afterwards — the pack pays out and the player presses BUY again, so the game never
buys anything they did not ask for.

- `cost` is what the press would have been charged, bulk tiers included, not the price of one.
  Passing the wrong number offers a pack that is still short.
- Only packs the **live storefront** prices are offered, the same rule the packs shelf draws by. With
  none on sale the toast is the whole answer, and the garage falls back to its old trip to the shelf.
- Nothing covers a shortfall bigger than the top pack, so that one is offered and the next press asks
  again with what is left.
- A prompt is skipped while Roblox's own dialog is up (`Monetization.promptSettle`), which also
  debounces a second press landing on the back of the first.

### Garage

| Toast | When |
| --- | --- |
| `<name>` unlocked (g) | fallback when the full-screen payoff doesn't play |
| You don't own this kart / ability (r) | buy it first to customise it |
| That kart is out of stock (r) | come back when it restocks |
| Equip refusals (r) | not owned, locked, still loading |

### Gifting

| Toast | When |
| --- | --- |
| Sent `<item>` to `<player>` (g) | Volts and Robux gift paths both |
| `<player>` gifted you `<item>`! (g) | recipient side; arrives with no panel open |
| Gift failed (r) | server refused the send |
| Can't gift that (r) | item isn't giftable |
| Nothing to gift yet (r) | crates, consumables and materials can be sent |
| Gifting is unavailable right now (r) | picker never initialised |
| Nobody else is in this server yet (r) | |
| `<admin>` gave you x`<n>` `<item>`! Check your Backpack (w) | an admin handed it over (`/givewheel`) |
| `<admin>` just stocked `<item>` `<kind>`! (w) | an admin pinned something to a shop shelf |

**(w) is the one white toast**, and the only place a phrase inside a toast wears a gradient. An admin
gift is not a verdict: nothing the player did worked or failed, so the green would be answering a
question nobody asked. The line stays white and the ITEM's own tier ramp is laid over its name (a Basic
Skin Wheel is Rare, so it reads blue), which is the same ramp the shop card and the backpack ring wear.

Raised by `RewardNotice.gifted(by, rewards)`, off the `RewardGranted` remote with a `by` field
(`Notify.gifted`). The mechanism is `Notice`'s `highlight` / `highlightRarity` opts: a UIGradient runs
across the WHOLE label, so the toast stacks TWO identical labels and each hides the other's half through
RichText `transparency`. Same string, same box, same font — they wrap and scale identically, so the
visible glyphs land on top of each other however the line breaks. Measuring the phrase and shaping a
ColorSequence around it only holds for a line that never wraps, which this one does at ~42 characters.

### Party & matchmaking

| Toast | When |
| --- | --- |
| Party (g/r) | invited, joined, left, someone's busy |
| `<leader>` removed you from the party (r) | |
| Only the party leader can do that (r) | |
| Party too big (r) | names the mode's team size |
| `<player>` is `<busy reason>` (r) | |
| Pad's full (r) | step onto another one |
| Ranked is coming soon (r) | |
| Couldn't start the match (r) | teleport failed; you're still in the lobby |

### 1v1 & social

| Toast | When |
| --- | --- |
| Challenge sent (g) | |
| 1v1 declined / They're busy (r) | |
| The 1v1 couldn't start (r) | |
| `<player>` declined your 1v1 (r) | from the profile panel |

### In race

| Toast | When |
| --- | --- |
| LAP n! (g) | 1.2s |
| ROLLED! (orange) | pop: your hit rolled them |
| KNOCKOUT! (violet) | pop: your hit took them to 0 HP |
| `<attacker>` WRECKED `<victim>` (red plate, bomb icon) | an **action feed** line, not a toast: a kart hit took a kart to 0 HP, or it wrecked within 3s of a kart hitting it (a shove into a wall counts). Everyone on the layer, attacker and victim included |
| `<victim>` CRASHED (red plate, one headshot) | action feed line: a wreck no kart caused (wall, barrel, ability, `/kh`). Everyone on the layer, the victim included |
| -n HP (red) | pop, centred at 65% screen height, clear of the speed stack: YOUR kart just took damage from anything: a kart, a wall, a barrel, an ability (`KartImpactFXController` on your own `HitAt`); quick hits add up |
| Go through all the checkpoints! (r) | 1.6s |
| You're DRIVING / You're the GUNNER (g) | duo role, names your partner |
| Rematch starting… / Not everyone came back (g) | |
| KART WON | a **banner**, not a toast: you took the loser's kart |
| Nothing to spectate (r) | |

A refused ability press deliberately says NOTHING: the deny cue, the card squash and the slot's own
cooldown number (which kicks on the press) answer it, and the seconds are already on screen.

### Progress & system

| Toast | When |
| --- | --- |
| the quest card | a finished quest or ladder step: bar to the end, then COMPLETED. Falls back to `<quest>` complete! / Milestone: `<title>` (g) with the reward line when the art is missing |
| Follow the arrows (g) | post-tutorial lobby guide |
| Tutorial hints (g) | short glyph prompts |
| Admin command results (g/r) | staff only |
| Server announcements | the **global row** above the stack, with the sender's face |

---

## Fixed on 2026-08-17

### A toast raised over the shop landed mid-screen

The stack had a third park at `0.24` for "a panel is open, the strip belongs to its header". That
reasoning holds for a windowed panel and not for `FullscreenShop`, which is authored `0.000..1.000`
— there is no strip under its header, so the toast just landed in the middle of the shop. The park is
gone: on the lobby side the stack sits at `TOAST_TOP_CLEAR` (0.11) whether or not a panel is up, which
is 20px under the Volts pill at 1080p. A toast is at DisplayOrder 150 and draws over every panel in
the game, so it never needed a gap in the chrome to be readable. Dropping the branch also removed
`Notice`'s only lazy require (MenuManager, taken to break a cycle back through the panel modules).

### The destination came off the reward toast

`Bought Nitro Wheel ×3 → Backpack` is now `Bought Nitro Wheel ×3`. Naming where the thing went spent
a third of a forty-character line telling a player who just pressed the Backpack button where the
Backpack is. `Reward.ToBackpack` / `ToGarage` are now `Item` / `Unlock`; `ToKart` is `ForKart` and
keeps its kart, because a spray unlocks on ONE kart and that is *which* thing you got, not where it
sits: `Unlocked Slime Spray for Speedster`.

### No toast ever appeared

`StarterGui.Shared.Notice.Toasts` — the full-bleed canvas the cards are cloned into — was authored
`Visible = false`. Every toast still landed, faded in, ran its timer and expired, inside a hidden
frame, so the only symptom was silence. `Notice.resolveToasts` now owns that property on both the
first resolve and the cached path, the same way it owns `DisplayOrder`: a re-import can't take it
back. The template label inside it stays hidden (it is the template, never the card on screen).

---

## Fixed on 2026-08-15

### Kart IDs in the spray unlock

Every per-kart grant carries `reward.kart` as an ID.

```
before  Slime Spray unlocked for your Kart5 — spray it in the Garage!
after   Slime Spray unlocked for your Speedster in the Garage!
```

`RewardNotice.kartName` resolves it through `CatalogKinds.look({ kind = "Karts", ... })`, the same
describe the shop cards use.

### Paint IDs in the quest reward line

Ladder steps pay out a spray and the toast printed the config key. `CatalogKinds.look` also supplies
the word "Spray", so the hand-appended one is gone.

```
before  +900 Volts · Error404 spray
after   +900 Volts · Error 404 Spray
```

### Em dashes, cut in eight places

```
3 of you — 1v1 is 1 per team              ->  Party too big. 1v1 is 1 per team
You're the GUNNER — Alex drives           ->  You're the GUNNER  /  Alex drives
Could not reach the server — try again    ->  Couldn't reach the server  /  Try again
Rematch — starting again…                 ->  Rematch starting…
Not everyone came back — searching…       ->  Not everyone came back. Searching…
Your data is still loading — try again…   ->  Still loading your data. Try again
You already had X — refunded 300 Volts.   ->  Refunded 300 Volts for X.
Gold Wheel — +120 Volts                   ->  Gold Wheel (+120 Volts)
```

`PlayMenuController` · `DuoRoleController` · `ShopCodes` · `RematchBarController` ·
`KartShowcaseController` · `RewardNotice` · `LobbyUIController`

### Server reason codes shown as copy

Six fallbacks printed the raw refusal code when the refusal table had no row for it. The code now
stays in the log and the toast says what happened.

```
Can't buy that — not-for-volts            ->  Can't buy that — Try again in a moment.
Gift failed (recipient-full)              ->  Gift failed
Gift of Gold Wheel to Alex failed: …      ->  Gift failed  /  Gold Wheel didn't reach Alex
```

`ShopHourly` · `StockShopController` · `GiftPickerController`

### Left alone on purpose

- `GarageActions` prints a kart ID, but into `warn()` — not a toast.
- Admin command output keeps its dashes: staff read it as console text, not as the game talking.
