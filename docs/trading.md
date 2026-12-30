# Trading: spare copies and rented abilities

Two things arrived together, and they are the same object underneath.

**A spare** is what a duplicate pays out now. Buy an ability you already own, roll a skin you already
have, and instead of Volts coming back you get a copy in the backpack that can be gifted, held or
redeemed. **A rental** is a temporary ability: 15 minutes, 30 minutes or an hour of something you do
not own, handed out by quests, level-ups, codes and ranked rewards. Both sit in `Inventory` as
ordinary items, which is what makes them tradeable without a second economy.

## The id IS the item

`Config/TokenConfig` is a codec, not a table of rows:

| shape | means |
| --- | --- |
| `token:Abilities:UFO` | a spare permanent UFO |
| `token:AbilitySkins:UFO:Gold` | a spare ability skin (the id itself has a colon in it; only the first two fields are split off) |
| `token:ModelSkins:<id>`, `token:Paints:<id>`, `token:Karts:<id>` | the other catalogue kinds |
| `tempab:1800:UFO` | thirty minutes of UFO |

`ItemConfig.get` falls through to `TokenConfig.item`, so a token draws itself in the backpack grid,
the detail card, the gift picker and every reward notice with no per-surface knowledge of tokens. Its
name, icon and rarity come from `CatalogKinds.look` — the same vocabulary the shop and the wheel use.

Because a token is an item id, **any reward table can already pay one out**: `items = { ["tempab:3600:UFO"] = 1 }`
hands over an hour of UFO from anywhere, with no new plumbing.

For a prize that has to keep meaning something at level 15 and at level 90, the grant vocabulary
carries a **rental** instead (`ShopConfig.Rental`), which names a tier rather than an ability:

```lua
grant = { rentals = { { rarity = "Legendary", minutes = 15 } } }   -- or { ability = "UFO", minutes = 60 }
```

`Grants.apply` rolls it per player (`TempAbilityService.rollRental` — preferring an ability they do
NOT own, falling back to the whole tier rather than paying nothing) and mints the token. It is then
reported as an **Items** reward carrying the token id, because that is what it is: saying
"Abilities / UFO" instead would have every notice announce an unlock the player did not get.

### Who pays one today

| source | where |
| --- | --- |
| Level up | five rows up the ladder (6 / 15 / 20 / 35 / 70) — see `docs/levels.md` |
| The Basic Wheel | 24.5% of it: 15 min at 10.6% (Rare) / 6.3% (Epic), 30 min at 4.2% / 2.1% / 0.95% (Legendary), 60 min Legendary at 0.32% |
| Ranked | `RankConfig` Silver I (Epic, 30 min) and Gold II (Legendary, 60 min) |
| Quests | the `abilities` ladder at 1,200 casts (Epic, 15 min) and `playtime` at 700 min (Rare, 30 min) |
| Codes | any code can carry `rentals` (`docs/codes.md`) |

Level 15 used to be a `loan`: ownership written into `OwnedAbilities` through `AdminLoan`, equipped
into the last rack slot, and taken back by a `task.delay` that a server restart simply lost. That
whole path is gone — the rental token replaces it, and the clock only starts when the player spends
it, so the prize survives being won at a bad moment.

`value = 0`, so a LIVE token cannot be sold: a sale price on something still redeemable would turn
every duplicate into a Volts printer.

**A dead spare sells.** A spare of something you already own can never be redeemed -- USE refuses it --
so the two things left to do with it are GIFT and SELL. That is deliberate: it is the object the trade
is made of. One can also go dead in the player's hands — they bought the thing, or painted their last kart with it — and
`RedeemToken` then refuses it for good. `ShopService.sell` takes it instead and pays
`TokenConfig.sellValue`, which has two prices:

- **A permanent ability spare: 70% of the ability's own Volts price** (`TokenConfig.AbilitySellShare`
  of `PriceConfig.voltsOr("Abilities", id)`), so a spare UFO pays 1049 and a spare Black Hole 1750.
  An ability carries a price of its own, and the gap is the sink: buying one you already own and
  selling the spare back costs you the remaining 30%, so it can never be farmed. A starter (priced 0
  because it is not for sale) falls through to the flat price rather than offering "Sell +0", and a
  RENTAL is not an unlock, so it stays flat too.
- **Everything else: half a wheel, 24 Volts, whatever it is a spare of**
  (`TokenConfig.SellShare` of `CrateConfig.wheelWorth("crate_basic")`). Flat for the same reason the
  duplicate refund is (`refundFor`, a tenth of the same wheel): every pull costs the same, so a rarer
  spare paying more would make owning the good half of the pool the profitable state. A skin has no
  price of its own to work from; pricing one off the THING would make a spare Mythic ability skin
  worth ~3000 Volts, more than any kart is sold for.

The server asks `Catalog.spareIsDead` itself rather than trusting the card — the same test that
decides whether a spare is minted and whether it can be redeemed — and refuses a still-usable spare
with `still-usable`. `GarageData.spareIsDead` is the client's mirror of it, and has to keep mirroring
it or the card offers a sell the server will refuse.

## Where spares are minted

`Grants.apply` is one of them. A catalogue grant that comes back false used to be a `missed` entry
that the caller paid back in Volts; it now mints a token and counts as `given`, marked `duplicate`.
That covers wheels, bundles, products, codes, quests, level rewards and ranked tiers in one edit.
The two remaining refund paths (`LevelRewardService`, `RankService`) now only ever pay for an item at
its stack cap.

**A duplicate is never converted to Volts.** Owning the thing already does not stop the token being
minted, even though the player can never redeem it: a spare exists to be GIFTED, and paying out 24
Volts instead is the game deciding for them that they had nobody to send it to. Selling it is still the
other half of the card, at the same 24.

**Sprays are the one exception: they never enter the backpack.** A spray is not a thing you hold, it is
a look unlocked ON a kart, so a spare of one is a row nobody can read. `Grants.apply` skips the mint for
`Paints` and leaves the duplicate in `missed`, which the caller converts: the wheel pays its
`refundFor` share, `LevelRewardService` / `RankService` pay the spray's own price. The reveal card still
names the spray and still says duplicate — only the payout changed. Spray tokens minted before this
stay redeemable and sellable; nothing new mints one.

**Every Volts door mints one.** Owning it is not a refusal anywhere a Volts price is shown:

| door | what a second copy pays |
| --- | --- |
| `AbilityService.BuyWithVolts` (stock shelf, garage abilities) | `token:Abilities:<id>` |
| `AbilitySkinService.buyAbilitySkin` | `token:AbilitySkins:<ability>:<skin>` |
| `KartShopService.buyKart` / `buyModelSkin` | `token:Karts:` / `token:ModelSkins:` |
| `KartShopService.buySkin` | nothing — an owned spray is refused `already-owned` |
| `HourlyShopService.buy` (the skin shelf) | whatever kind the card was, except a `Paints` card: `already-owned` |

Each charges the same price and answers `"token"` as its reply reason, which is what makes the buy read
as "stored in your backpack" instead of a card flipping to OWNED. A backpack too full to hold it refunds
the Volts. Nothing else about a shelf changes: the card keeps its price and its press.

The ROBUX doors are untouched. `Catalog.canBuy` still refuses an owned item at the prompt, because a
developer product is consumable and a duplicate charge there is real money.

**A first copy is worn, later copies are not.** `BuyWithVolts` calls `AbilityService.autoEquip` (slot
1, unless it is already racked), `GrantAbilitySkin` equips the look it just granted, and
`GrantModelSkin` wears a kart skin on its own kart when the player owns that kart. All three are on the
*grant* path only: a spare is inventory, not a change of kit.

Paints keep their scope. A spray out of a wheel unlocks on ONE kart, so redeeming a spray token rolls
a kart the same way (`KartShopService.rollSprayKart`). Buying the spray in the shop is still what
covers the whole garage.

**The wheel rolls blind, the redeem does not.** A crate spray keeps rolling onto karts that already
wear it — steering around them would quietly make the wheel generous and delete the duplicate it is
priced with. A TOKEN is the other way round: it is already in the player's hands and unlocking is the
only thing it does, so `rollSprayKart(player, skinId)` narrows to `spraySpots` — the owned karts still
missing that spray. No spot left is refused up front (`already-owned`), never by falling through to a
nil-kart grant: **that one unlocks the spray outright**, across the whole garage.

## Redeeming and gifting

`InventoryService:RedeemToken` (behind `ItemUseRequest`, so USE on the card) takes the copy out
BEFORE granting and puts it back if the grant refuses — the same order a gift uses. Pressing USE on
something you already own is refused **without spending the token**: it stays tradeable, and the card
says "You already have that one".

Gifting is the existing `ItemGiftRequest` path; `ItemConfig.GiftableKinds` simply gained `token`.
Both players must be in the same server, as with every other gift.

## Rentals

`Gameplay/TempAbilityService` owns `TempAbilities` on the profile: abilityId -> the unix instant it
ends. Never `OwnedAbilities` — a rental has to stay buyable, stay out of ranked, and never survive as
ownership if the granting server dies.

- The clock is **wall time from USE**. An hour is an hour whether or not the player is online, and a
  sweep prunes what has run out (a `task.delay` would leak the ability across a restart).
- Access rides `AbilityService.hasAccess`, beside the stock shelf's loan, behind the same
  `loanCounts` gate — which is exactly the rule "ranked and the tutorial show PERMANENT abilities
  only". `normalizeLoadout` treats a live rental as reachable and repairs the rack when it expires.
- Using a second token on an ability already rented **extends** it.
- The pickers (Selection, the training switcher) list rentals beside loans and give the tile its own
  countdown: a rental runs to its own instant, not to the shelf reset.

## Admin events vs rentals

An admin's temporary grant is a different mechanism with the same word on the tin, and the two must
not read each other as ownership.

`/disco` and `/forceability` write their ability straight into **`OwnedAbilities`** through `AdminLoan`
— they have to, or the spawn lifecycle and the loadout invariant refuse to use it, and the ledger row
beside it is what survives the granting server dying. A rental writes to `TempAbilities` and never
touches `OwnedAbilities`. So during an event `ownsAbility()` answers **yes** for something nobody owns.

That is exactly the trap the Disco shelf hit once already ("refusing them as already-owned made that
shelf unsellable for the whole event"), so every path that asks "is there anything left to give this
player" asks `Catalog.ownsOutright` — owns it AND is not holding it on loan:

| during a `/disco` of an ability | before | now |
| --- | --- | --- |
| Volts buy off the shelf | worked (asked `AdminLoan.holds`) | unchanged |
| USE a spare token of it | refused for the whole event, token stranded | redeems, and **settles the loan into real ownership** |
| a quest/code paying a rental of it | silently refused | granted |
| Robux buy of it | refused as "owned" | **still refused** — pre-existing, `Catalog.canBuy` could adopt `ownsOutright` in one line |

The other direction is safe as it stands: a loan opened on top of a live rental is a no-op collision
(`AdminLoan.open` only refuses what is already in `OwnedAbilities`), and closing it removes only what
the ledger put there — the rental is untouched and keeps working. `/loans` and `/loans clean` see only
the admin ledger; `/rental` sees only rentals. Neither can take the other's away.

One deliberate overlap is left alone: renting an ability the stock shelf happens to be lending this
cycle spends the token on access the player already had for a few minutes. Refusing it would be worse
— the shelf turns over inside ten minutes and the rental is the thing that outlives it.

## Rejoining, and what cleans up

Both halves live on the profile, so a rejoin is not a special case:

- **A token** is a row in `Inventory`. It persists like any item, and it is the same object on the
  other side of a rejoin, a server hop or a crash.
- **A rental** is a row in `TempAbilities` holding an absolute unix instant. The clock is wall time,
  so it keeps running while the player is offline; the first thing `ProfileLoaded` does is prune what
  ran out and repair the rack (quietly — a rental that died while you were away is not news, and a
  toast at the join lands before the HUD has bound).

Nothing needs taking back on the way out, which is the whole reason a rental is not ownership: it is
never written into `OwnedAbilities`, so a server dying mid-rental leaks nothing. Compare `AdminLoan`,
which exists entirely to survive that.

**The rental lasts the race.** Nothing expires while its holder's Zone is `Match` — `frozen()` gates
both the prune and the "is it still good" read, so a rental cannot stop firing between corners and the
rack is never repaired mid-race. Same promise the stock shelf's loan makes (`StockShopService`'s
`raceLoans`), settled the moment they are out of the match.

**A strip takes the tokens too.** `/purge`, `/lock all` and the queued `StripCatalog` repair drop every
`token:`/`tempab:` row from the backpack and clear `TempAbilities`. A strip that only read the `Owned*`
lists would leave the player holding the means to grant it all back by pressing USE. `/lock half` is
exempt: it is a dev tool for looking at locked states, and half a backpack is not one of them.

`/wipe` clears both by template (neither field is in `WIPE_KEEP`).

## Testing it

The TOKEN is an item id, so every item command already handles one:

```
/additem token:Abilities:UFO      /additem tempab:900:UFO      (/listitems prints both shapes)
/removeitem <same id> [qty]       /give item <id> [qty]        /take item <id> [qty]
```

The RUNNING rental is the other half, and has its own command:

```
/rental [player|all]                       what is running, and how long is left
/rental <abilityId> <minutes> [player]     start one without a token -- 1 minute watches an expiry land
/rental clear [abilityId|all] [player]     end it now
```

`/rental` takes any positive length on purpose: the 15/30/60 rule is the TOKEN's (its label is the
contract), while a rental already running is just a stamp. Nobody should have to wait a quarter of an
hour to see the rack repair itself.

## The card is two buttons

`StarterGui.ModalUI.GiftingFrame` has exactly two: `ViewButton` and `UseButton` (there has never been
a `GiftButton` — the old code looked one up, found nil, and the card's Gift silently never rendered).
So each slot plays a ROLE that `ItemDetailController.refresh` picks per item:

| item | left slot | right slot |
| --- | --- | --- |
| crate | View (drop table) | Open + the 1/3/5/10 chips |
| **token** | **Gift** | **Use** (the badge over the icon says which kind it is: a length on a rental, `Perm` on a spare) |
| **token you already own outright** | **Gift** | **Sell + payout** with the Volt icon (`TokenConfig.sellValue`) |
| consumable | Gift | Use |
| material / other | Gift (if giftable) | Sell |
| any, in gift mode | hidden | `Gift to <name>` |

A crate keeps View over Gift: the drop table is what the card is opened for, and a crate is still
giftable from the player side (Send Gift on their card). Adding a kind is a line in `refresh`, not
another button nobody drew.

A token wears the ability's own icon (`TokenConfig.imageFor`) rather than a kind emoji, so a spare UFO
looks like UFO in the grid.

## Not done here

- A Robux purchase of something already owned still pays back Volts (`ProductHandlers`); the prompt
  gate normally stops it reaching that path at all.
- No rental countdown outside the loadout pickers: no HUD pill, no timer on the backpack slot. The
  expiry announces itself with an ambient toast (`TempAbilityChanged`).
- Daily quests pay Volts only; rentals sit on the lifetime ladders, where a one-off prize belongs.
