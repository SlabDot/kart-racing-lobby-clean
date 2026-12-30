# Monetization — products, gamepasses, loot boxes, and the shop

Everything a player can be given goes through one vocabulary: a **grant**. A shop product, a
gamepass award and a crate drop all hand over the same table, so none of them needs a handler written
by hand.

```lua
grant = {
    volts = 1000,
    items = { crate_gold = 3 },      -- ItemConfig id -> quantity
    karts = { "Kart2" },
    abilities = { "NitroBoost" },
    paints = { "Gold" },
    modelSkins = { "Kart1_HoverKart" },
    abilitySkins = { "Rocket_Wingman" },
    fn = function(player) end,       -- escape hatch, runs last
}
```

Every field is optional and they stack, so a bundle — or a jackpot crate drop — is one row.

## The four ways something is given

| | Declared in | Costs |
| --- | --- | --- |
| Volts packs, bundles, one-offs | `Config/ShopConfig.Products` | Robux |
| Gamepasses | `Config/ShopConfig.Gamepasses` | Robux |
| Karts, abilities, paints, kart skins, ability skins | nothing — listed automatically | Robux |
| Loot box drops | `Config/CrateConfig.Crates` | a crate |

The two crates are bought in different currencies, and that split is the point: the **Basic Skin Wheel**
(`crate_basic`) is listed in `ItemShopConfig` for Volts, the **Exclusive Skin Wheel** (`crate_gold`) is
three Robux products — `One Exclusive Wheel`, `Three Exclusive Wheels`, `Five Exclusive Wheels`, each
granting `items = { crate_gold = N }`. They carry `shelf = "wheels"`, which keeps them off the
Volt-pack cards while still reaching the storefront: `hidden` would drop them from the payload and
leave the wheel card with no price to show. `crate_gold` is deliberately absent from `ItemShopConfig`
— listing it there is what would make it sellable for Volts as well.

The **bundles** (`SlimeBundle`, `VIPBundle`) are gamepasses, since everything in them is permanent.

## Two fields for keeping a live storefront honest

`Product.id` pins a row to its dashboard product id. It is a PIN, not a requirement: the price lookup
and the receipt handler prefer it, so a product renamed on the dashboard keeps pricing and keeps
paying out. The purchase prompt still resolves by name.

`Gamepass.replaces` names the pass a newer one supersedes. Owning the replacement answers
`HasGamepass` for the old name too, so every perk written against the old name keeps reading true —
which is what lets a pass be retired without breaking the people who bought it. `VIPBundle` replaces
`VIP`. Retire the old one by taking it **off sale on the dashboard**: `Storefront` only publishes a
pass with a price above 0, so an off-sale pass leaves the shelf by itself.

**A price with no product on the dashboard is invisible, not broken.** `Storefront` asks
MarketplaceService what actually exists and only advertises that, so the Robux button in the garage
stays hidden and the shop tab reads "coming soon" until the product is made. Nothing has to be
commented out while a price waits for its product.

## A limited item

One kind of catalogue row is finite: a kart skin carrying `KartSkinConfig.Limited`. The count lives
in `Economy/LimitedStockService` (one DataStore key, cross-server), `Catalog.canBuy` refuses the
prompt once the copies are gone, and the receipt handler CLAIMS a copy before it grants one --
paying the buyer back in Volts if it loses that race, the same way a duplicate purchase is paid
back. See `docs/skins.md`.

## The Robux price is the dashboard's, live

Nothing in `src/` decides what a player is charged. `Products` reads the whole universe catalogue in
one `GetDeveloperProductsAsync` call — every product with its current `PriceInRobux` — and that
number is what the storefront advertises. `PriceConfig.Robux` is only a fallback for a surface asked
about an item with no product yet.

That read repeats every 5 minutes (`Storefront.REFRESH_PERIOD`), and gamepass prices with it. When a
price actually moved, the payload is rebuilt and pushed over `StorefrontUpdated`; the client swaps it
in and re-runs every `onStorefront` subscriber, so open shop panels and garage tiles repaint
themselves. **Repricing on the dashboard reaches live servers within 5 minutes — no shutdown.**

Two rules follow from that:

- `MonetizationController.onStorefront(fn)` fires again on every republish, so `fn` must be a
  **repaint**, not a build. Don't create instances in it that aren't cleared first.
- Prices come from `GetDeveloperProductsAsync`, never `GetProductInfo`. The latter answers from an
  internal cache and will happily hand back a price that changed minutes ago. (Gamepasses have no
  bulk equivalent, so they do use `GetProductInfo` — one call per pass, on the same tick.)

## Two things the server's price is NOT

**The region.** Roblox Managed Pricing charges a player their region's price, not the dashboard's.
`PriceLevels` reads each player's level at join (thousandths; 1000 = the dashboard price) and
`Storefront` scales every Robux number it publishes through it — one scaled payload per level in the
server, never per player.

**The subscriber discount.** Roblox Plus takes a percentage off what the buyer is charged (10% for
the first two months, 20% after). It is a property of the *account*, so nothing the server reads can
see it — and a shop quoting the undiscounted number quotes one the prompt then undercuts.
`MonetizationController` resolves it on the buyer's own client: the payload carries a `probe` product
id, one `GetProductInfoAsync` call answers with that account's `UserBasePriceInRobux` vs
`PriceInRobux`, and the ratio is applied to every price in the payload before it is published to the
panels. The discount belongs to the subscription and not to the item, so ONE probe prices the whole
catalogue and the gamepasses with it.

The probe lands after the storefront does, and re-firing `onStorefront` is what repaints the shop at
the discounted price — another reason a subscriber must never be quoted from a hardcoded number.

A failed refresh changes nothing: the previous tables are kept and nothing is republished, so a
MarketplaceService blip can't de-list the shop.

## Pinning a product by id

The `<prefix>: <id>` name convention is a default, not a requirement. `CatalogKinds.ProductIds` maps
`"<kind>:<id>"` onto a dashboard product id, and where one is listed it is the **only** key used —
for the price lookup, the purchase prompt and the receipt handler alike. An id survives the product
being renamed on the dashboard; a name does not.

```lua
["Abilities:MiniMode"] = 3612563274,       -- dashboard name: "Mini Mode"
["AbilitySkins:Rocket_Wingman"] = 3612564322,  -- "Wingman"
```

The trailing comment is documentation — nothing reads it. All 38 products currently on the dashboard
are pinned this way: every sellable kart, every player-facing ability, and the kart / ability skins
that have one — including the three starter-ability skins (Guardian, Blue Flame, Chopper), which are now
sellable for Robux as well as Volts, and `Kart4_BananaDenis` (dashboard "denis"). Paints and the two
admin kart skins have no product yet and so hide their Robux button.

`TNTDrop` has no row on purpose: it is a free starter, so the id it used to carry now pins `Jump`,
which took its place in the priced roster when the dashboard product was renamed.

An id that the universe doesn't return is refused (`Products.PromptById`) rather than prompted, so a
typo'd row hides the item instead of charging Robux for another game's product.

## Adding a Volts pack / bundle

One row in `ShopConfig.Products`:

```lua
{
    product = "5000 Volts",     -- EXACT developer-product name on the dashboard
    title = "5000 Volts",
    icon = "⚡",
    tag = "BEST VALUE",
    rarity = "Epic",            -- tints the card stroke
    grant = { volts = 5000 },
}
```

Create the product on the dashboard under that exact name. Nothing else. A `Gift: <name>` twin is
registered automatically — create that product too if the pack should be giftable.

Set `hidden = true` to keep honouring a retired product's receipts without listing it again.

The ladder is also what a refusal is answered with: any "not enough Volts" anywhere in the game goes
through `RewardNotice.shortOnVolts(cost)`, and `Controllers/Shared/VoltTopUp` prompts the smallest
pack on this list that covers the shortfall (see `docs/notifications.md`). A new pack joins that
ladder by existing — nothing else reads the sizes. A pack with no dashboard product is skipped, since
it is never priced onto the storefront.

## Adding a gamepass

One row in `ShopConfig.Gamepasses`:

```lua
{
    name = "DoubleVolts",     -- the key used by HasGamepass, awards and gifting
    id = 0,                   -- dashboard asset id; 0 until it exists (the row is skipped meanwhile)
    giftProductId = nil,      -- dev product at the same price, for gifting
    title = "2x Volts",
    icon = "💎",
    tag = "2X PAYOUT",
    rarity = "Legendary",
    grant = { volts = 250 },  -- ONE-OFF payout the first time ownership is seen
}
```

`GamepassList` and `GamepassAwards` derive from this — don't edit them.

A **perk** (something the pass keeps doing) is not a `grant`. Ask for it where it applies:

```lua
if Import("MonetizationService"):HasGamepass(player, "DoubleVolts") then
    payout *= 2
end
```

⚠️ A `grant` added to a pass that already has owners reaches **nobody who already owns it** — the
awarded flag is per pass, not per grant. Adding an unlock to a live pass therefore needs a per-load
re-check as well as the row; `KartShopService.grantGamepassSkins` (the VIP kart, `docs/skins.md`) is
the shape to copy.

## Loot boxes

A crate is an `ItemConfig` item with a drop table in `CrateConfig.Crates`, keyed by its item id.
Opening one consumes it and rolls **one** drop by `weight` (relative, needn't sum to anything). A drop
is a grant plus a weight, so it can pay out anything above:

```lua
crate_gold = {
    { weight = 30, items = { volt_cache = 3 } },
    { weight = 12, paints = { "Bubblegum" } },
    { weight = 4,  modelSkins = { "Kart6_Hypercar" } },
    { weight = 1,  abilitySkins = { "Rocket_Wingman" }, volts = 250 },  -- stacks fine
}
```

Sell it by adding an `ItemShopConfig.Listings` row (Volts); it appears on the shop's **Crates** tab
automatically. To sell one for Robux, add a `ShopConfig.Products` row whose grant is
`items = { crate_gold = 1 }` and give it `shelf` so it doesn't draw as a Volt pack — one product per
bulk tier, since a quantity can't ride a purchase prompt.

**A drop that can't land pays back half the WHEEL.** A skin already owned, an item at its stack cap —
`Grants.apply` reports what it couldn't give and `CrateConfig.DuplicateRefund` (0.1) of the wheel's own
worth is paid instead, whatever the drop was. Not half the drop's price: a duplicate can then be worth
more than the pull that produced it, and both skin economies are Robux-or-crate so half their Volts
price is half of nothing. The reveal card names the drop and says "(Duplicate)", so a roll is never
silently lost.

`ItemDetailController` previews the odds from the same table (`CrateConfig.oddsFor`), so the drop
table is the only place a crate's contents are described.

### Account policy: not everyone may be offered one

Roblox restricts paid random items for some accounts, and a crate is one whichever currency buys it.
`PolicyGate` (server) asks `PolicyService` once per join and stamps `PolicyConfig.ATTR`
(`PaidRandomRestricted`) on the player; nothing else calls PolicyService. It **fails closed** — the
attribute starts `true` and stays `true` if the lookup never answers, because hiding a crate from
someone who could have bought it is only lost revenue while the reverse is a policy breach.

`PolicyConfig` owns the test, and it asks the item's **kind**, not its id — a crate added tomorrow is
compliant without touching any of this:

| Ask | Use |
| --- | --- |
| is this player restricted? | `PolicyConfig.restricted(player)` — server or client |
| is this item a crate? | `PolicyConfig.isRandomItem(itemId)` |
| does this grant contain one? | `PolicyConfig.isRandomGrant(grant)` |
| does this product / pass? | `PolicyConfig.isRandomProduct(name)` / `isRandomGamepass(name)` |

Enforced in four places, and a new buy path needs the same check:

- `ShopService.buy` — Volts crates, refused with reason `policy`
- `MonetizationService`'s `RequestProduct` — refuses **before** the Robux prompt is drawn, and answers
  on `PolicyRefused` (MonetizationController turns that into a toast)
- `Gifts.GiftProduct` — both ends: a restricted gifter can't buy one by aiming it elsewhere, and a
  restricted recipient can't be handed one
- `ShopWheels.paintPrices` — the wheel cards go **unsellable**: every buy chip hidden and the authored
  `Unavailable` overlay shown. Same state a card with no live price already had, so restriction needs
  no look of its own. The shelf stays on the page — it is what the wheels *are*, and pulling it would
  leave the rail with a tab pointing at nothing

Opening a crate already owned is not a purchase and is never blocked.

**Testing:** `/policy on|off|real|status [player]`. `on` forces the restricted flag, and it is the same
flag the live gates read — a forced `on` refuses purchases for real, it does not merely hide the
shelf. `real` clears the override and puts Roblox's own answer back.

## Selling a kart / ability / skin for Robux

Nothing to declare. Price it in `PriceConfig` (Volts, and optionally a `PriceConfig.Robux` override —
an unauthored Robux price is converted from the Volts one), then create a developer product named:

```
Kart: Kart3            Ability: BlackHole        Paint: Gold
Kart Skin: Kart1_HoverKart                       Ability Skin: Rocket_Wingman
```

The prefixes live in `CatalogKinds.Kinds[kind].prefix`; `CatalogKinds.ProductOverrides` overrides a
name that can't follow the convention, and `CatalogKinds.ProductIds` pins one by id instead (see
above — preferred, since it survives a rename). From then on the item appears in the shop's tab, and
the garage's BUY-ROBUX button lights up on it.

**Priced at 0 Volts = not for sale, in any currency.** That is what keeps crate-exclusive skins out
of the shop instead of listing them at the conversion floor. Give something a real Volts price before
expecting it on a shelf.

**Developer products are consumable** — Roblox will sell the same kart twice. `Catalog.canBuy` refuses
the prompt for something already owned, and if a receipt lands anyway (a gift to someone who already
has it) the grant is skipped and the Robux is paid back in Volts.

## Where things live

| File | Job |
| --- | --- |
| `Config/CatalogKinds` | **what a kind IS** — product name/id, owned field, grant field, ids, how it describes itself. Shared |
| `Config/ShopConfig` | tabs, products, gamepasses — the storefront definition, shared |
| `Config/PriceConfig` | every price. Numbers only |
| `Config/CrateConfig` | loot-box drop tables + odds |
| `MonetizationService/Catalog` | the server half of a kind: how to grant one, who owns it, what's sellable |
| `MonetizationService/Grants` | runs a grant, and reports what it couldn't give |
| `MonetizationService/Storefront` | what the client is told is on sale, and the buy request |
| `MonetizationService/Products` | receipt dedupe + `ProcessReceipt` |
| `MonetizationService/Gifts` | gifting, incl. regional-price arbitrage protection |
| `Economy/InventoryService` | opening a crate |
| `Controllers/Monetization/MonetizationController` | client prompts + the cached storefront |
| `Controllers/Lobby/Panels/ShopController` | the shop panel and its tabs |
| `Controllers/Lobby/Garage/GarageData` | `owns(kind, id)` — the one client ownership answer |

Adding a **sixth** purchasable kind is two files: a `CatalogKinds.Kinds` row (+ its name in
`CatalogKinds.List`) and its price tables in `PriceConfig`. The shop cards, the ownership checks, the
grant field, the reward reveal and the crate drops all follow from that row.

If it also needs a service to hand one over, add a `Catalog.Kinds` row with `grant` / `owns`.

## Testing without products

To hand one specific thing to one specific player, use the admin panel's **Gift** tab (P → Gift, pick a
target on the left) or `/give <volts|item|kart|ability|paint|kartskin|abilityskin|all> <id> [qty] [player]`.
Both run `AdminGifts`, which grants through the same `Catalog` verbs a purchase does.

`workspace.KartDevMode` / `workspace.AbilityDevMode` grant the whole catalogue on join, which hides
every BUY button — turn them off to see the shop as a player does. An item with no product on the
dashboard hides its Robux surface; that is the expected state, not a bug.

**There is no free Robux path, in Studio or anywhere else.** The garage, the ability wall and the shop
all show the storefront's price or nothing — none of them falls back to `PriceConfig`'s converted
number — and `RequestCatalogPurchase` only ever prompts. The Studio-admin test grant that used to
stand in for a missing product is gone: pressing BUY-ROBUX charges Robux or does nothing. To get an
item without paying, use the Gift tab or `/give`.
