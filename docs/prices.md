# Price list

Volts = in-game currency. Robux = R$. A dash means not for sale.
Source of truth: `Config/PriceConfig.luau`.

**Most Robux prices below are now AUTHORED, not converted.** Karts, abilities and both skin families
have real numbers in `PriceConfig.Robux`; only a row marked "conv" still falls back to the Volts→Robux
conversion. Either way a player is charged whatever the developer product costs on the dashboard — an
authored price only sizes the button. See [Robux products](#robux-products) below and
`docs/monetization.md`.

**Skins are Robux-or-crate.** Neither kart skins nor ability skins can be bought with Volts at all.

## Volts vs Robux

Everything with both prices, cheapest first. The last column is what a player's Robux actually buys —
Volts ÷ Robux — and it is the number to read when adding a price, because nothing else in the file
states the exchange rate the catalogue was actually built at.

| Item | Kind | Volts | Robux | Volts per R$ |
|---|---|---:|---:|---:|
| Common paint | Paint | 25 | 5 *conv* | 5.00 |
| Mini Mode | Ability | 50 | 49 | 1.02 |
| Rare paint | Paint | 50 | 9 *conv* | 5.56 |
| Magnetizer | Ability | 75 | 74 | 1.01 |
| Epic paint | Paint | 100 | 19 *conv* | 5.26 |
| Slime Throw | Ability | 125 | 124 | 1.01 |
| TNT Drop | Ability | 150 | 169 | 0.89 |
| BEWARE | Ability | 200 | 229 | 0.87 |
| Toy Car | Kart | 200 | 249 | 0.80 |
| Legendary paint | Paint | 250 | 49 *conv* | 5.10 |
| Dance Party | Ability | 275 | 279 | 0.99 |
| Giant Mode | Ability | 350 | 349 | 1.00 |
| Truck | Kart | 450 | 499 | 0.90 |
| Balloon Boost | Ability | 500 | 499 | 1.00 |
| Dive Stomp | Ability | 600 | 119 *conv* | 5.04 |
| Invisibility | Ability | 700 | 649 | 1.08 |
| Oil Spill | Ability | 849 | 849 | 1.00 |
| Clone Car | Ability | 800 | 159 *conv* | 5.03 |
| Golf Kart | Kart | 900 | 799 | 1.13 |
| Rocket Launcher | Ability | 1100 | 999 | 1.10 |
| ATV | Kart | 1400 | 1249 | 1.12 |
| UFO | Ability | 1600 | 1499 | 1.07 |
| Formula Car | Kart | 2400 | 1999 | 1.20 |
| Black Hole | Ability | 2500 | 2499 | 1.00 |
| Super Car | Kart | 2999 | 2499 | 1.20 |

*conv* = no authored Robux row, so the price is `PriceConfig.Conversion` output.

### The conversion constant is wrong

`PriceConfig.Conversion.VoltsPerRobux = 5` says 5 Volts = R$1. **Every authored price in the table
says roughly 1 Volt = R$1** — abilities sit at 0.99–1.10 almost exactly, and karts run 0.80 (Toy Car)
to 1.20 (Super Car), a deliberate bulk discount at the top of the ladder.

So the constant is off by about 5x, and everything still falling through to it is priced at a fifth of
what the rest of the catalogue charges: **all four paint tiers, Dive Stomp and Clone Car**. A
Legendary paint is 250 Volts but R$49; at the catalogue's real rate it would be around R$250.

Worse at the bottom: an unpriced skin converts from 0 Volts and clamps to `Conversion.Minimum`, so
HoverKart (the Mythic leaderboard reward), VIP, both admin kart skins and Crimson Shield would all
quote **R$5** the moment anyone gave one a dashboard product. They are invisible today only because no
product is pinned for them — see [Robux products](#robux-products).

Fixing this is one number, but it moves six live prices at once, so it is a decision rather than a
typo: either set `VoltsPerRobux = 1` and let the paints jump to ~R$25/50/100/250, or author Robux rows
for the six and leave the constant as the safety net it has become.

## Karts

| Kart | Rarity | Volts | Robux |
|---|---|---:|---:|
| Octane (starter) | Rare | — | — |
| Toy Car | Rare | 200 | 249 |
| Truck | Epic | 450 | 499 |
| Golf Kart | Epic | 900 | 799 |
| ATV | Epic | 1400 | 1249 |
| Formula Car | Legendary | 2400 | 1999 |
| Super Car | Legendary | 2999 | 2499 |

Both columns are authored here, so neither is a conversion. Note the ids are **not** in price order:
Truck is `Kart7` and ATV is `Kart2`.

### Buying a kart with Volt packs

The other price a player actually pays. Volts are sold in five fixed sizes
(`ShopConfig.Products`) — 80 / 250 / 525 / 1200 / 2500 — so a kart costs whatever the smallest
combination that clears its price adds up to, and the overshoot is change the player is left holding.

| Kart | Volts | Cheapest packs | Volts bought | Overshoot |
|---|---:|---|---:|---:|
| Toy Car | 200 | Medium | 250 | +50 |
| Truck | 450 | Large | 525 | +75 |
| Golf Kart | 900 | Mega | 1200 | +300 |
| ATV | 1400 | Mega + Medium | 1450 | +50 |
| Formula Car | 2400 | Ultra | 2500 | +100 |
| Super Car | 2999 | Ultra + Large | 3025 | +26 |

**What this costs in Robux is unknown.** The five pack products are dashboard-priced and every one
of them is still a R$1 placeholder, and unlike the wheels there is no `RobuxCost`-style intended
figure anywhere in the repo. So the two doors onto a kart — buy it for Robux directly, or buy Volts
and spend them — cannot be compared until the packs are priced. Whichever door is cheaper is the only
one anyone will use, so price the packs before the karts ship.

## Paints (sprays)

Priced **by rarity**, not per paint: the ladder is `PriceConfig.VoltsByRarity.Paints`, and a spray's
tier is `KartShopConfig.Rarities`. To reprice a whole tier, change one number; to move one spray,
change its rarity. Robux is converted, not authored.

| Tier | Volts | Robux |
|---|---:|---:|
| Common | 25 | 5 |
| Rare | 50 | 9 |
| Epic | 100 | 19 |
| Legendary | 250 | 49 |
| Mythic | 500 | 99 |

Plain colours are the Common starter set; everything with a pattern or a `MaterialVariant` climbs.

| Paint | Tier | Volts |
|---|---|---:|
| Red (id `Crimson`) | Common | 25 |
| Yellow (id `Citrus`) | Common | 25 |
| Turquoise Green (id `Emerald`) | Common | 25 |
| Blue (id `Cobalt`) | Common | 25 |
| Amethyst | Common | 25 |
| Studs | Rare | 50 |
| Weld (id `Fabricator`) | Rare | 50 |
| Timber | Rare | 50 |
| Hazard | Rare | 50 |
| Error 404 | Epic | 100 |
| Slime | Epic | 100 |
| Malachite | Epic | 100 |
| Glacier | Epic | 100 |
| Candy (id `SugarRush`) | Legendary | 250 |
| Green Grid (id `Nether`) | Legendary | 250 |
| Diamond | Legendary | 250 |
| Rainbow | Legendary | 250 |
| VIP | Legendary | 250 |

There are no Mythic sprays. Legendary is the paint ceiling — Mythic is where the kart and ability
skins are sold, and a spray sharing that tier made the top of the colour ladder read as the top of the
game's. Rainbow and VIP were the two that sat there, at 300.

## Kart skins

**Robux or a crate — never Volts.** Every skin's Volts price is 0, and all three skin buy handlers
reject `price <= 0` with "not-for-sale", so a skin cannot be bought with Volts at any price. The other
way in is a crate drop, which is unaffected.

| Skin | Fits | Rarity | Volts | Robux |
|---|---|---|---:|---:|
| Road Hog | Truck | Rare | — | 399 |
| Voltquad | ATV | Epic | — | 799 |
| Ambulance | Golf Kart | Epic | — | 799 |
| Apex GT | Formula Car | Epic | — | 799 |
| denis | Formula Car | Legendary | — | 1399 |
| Hotshot | Octane | Legendary | — | 1399 |
| Hypercar | Super Car | Legendary | — | 1399 |
| Amethyst Truck | Truck | Mythic | — | 1999 |
| HoverKart | Toy Car | Mythic | — | — |
| VIP | Octane | Legendary | — | — |

Amethyst Truck sits above the ladder rather than on it: **250 copies exist, game-wide, ever**
(`KartSkinConfig.Limited`, counted by `Economy/LimitedStockService`). Once they are gone the card
reads SOLD OUT and the prompt is refused; a receipt that beats the last copy home is paid back in
Volts. It is the only finite thing in the game — every other shelf runs on the clock.

HoverKart is a **leaderboard reward**, so it is not sold in either currency. VIP has no price for the
same reason it never did: it comes with the VIP gamepass, and a price would be a second, cheaper door
onto it. See `docs/skins.md`.

## Abilities

The starters are Jump, Nitro and Shield — owned from the first join, which is what a 0 means here.
Rarity is DERIVED from the Volts price (`AbilityShopConfig.RarityBands`, rescaled with this ladder:
Rare ≤150, Epic ≤350, Legendary ≤1200, Mythic above). Repricing an ability re-tiers it — the top of
the ladder was raised on 2026-08-14 and the band edges moved with it, so no tier changed.

| Ability | Rarity | Volts | Robux |
|---|---|---:|---:|
| Jump (starter) | Common | — | — |
| Nitro (starter) | Common | — | — |
| Shield (starter) | Common | — | — |
| Mini Mode | Rare | 50 | 49 |
| Magnetizer | Rare | 75 | 74 |
| Slime Throw | Rare | 125 | 124 |
| TNT Drop | Rare | 150 | 169 |
| BEWARE | Epic | 200 | 229 |
| Dance Party | Epic | 275 | 279 |
| Giant Mode | Epic | 350 | 349 |
| Balloon Boost | Legendary | 500 | 499 |
| Invisibility | Legendary | 700 | 649 |
| Oil Spill | Legendary | 849 | 849 |
| Rocket Launcher | Legendary | 1100 | 999 |
| UFO | Legendary † | 1600 | 1499 |
| Black Hole | Mythic | 2500 | 2499 |

Off the ladder — neither appears in the priced roster, so both keep their old numbers and their Robux
price is still a conversion. Price them properly or retire them:

| Ability | Rarity | Volts | Robux |
|---|---|---:|---:|
| Dive Stomp | Legendary | 600 | conv |
| Clone Car | Rare † | 800 | conv |

† `RarityOverrides` disagrees with the band on purpose. UFO now prices into Mythic but is pinned
Legendary; Clone Car prices into Legendary but is pinned Rare. Both predate this ladder — drop the
override if the price should win.

## Ability skins

**Robux or a crate — never Volts**, same as the kart skins. The tier here is the one the Exclusive
Wheel rolls against (Rare 68% / Epic 24% / Legendary 6% / Mythic 2%).

| Skin | Ability | Rarity | Volts | Robux |
|---|---|---|---:|---:|
| Blue Flame | Nitro | Rare | — | 299 |
| Voidpull | Magnetizer | Rare | — | 299 |
| Time Bomb | TNT Drop | Rare | — | 299 |
| Industrial | BEWARE | Rare | — | 299 |
| Paraglider | Balloon Boost | Epic | — | 499 |
| Tomato Throw | Slime Throw | Epic | — | 499 |
| Guardian | Shield | Epic | — | 499 |
| Chopper | Jump | Epic | — | 499 |
| Wingman | Rocket Launcher | Legendary | — | 999 |
| The Sun | Dance Party | Legendary | — | 999 |
| Tornado | Black Hole | Legendary | — | 999 |
| Mothership | UFO | Mythic | — | 1199 |
| Singularity | Black Hole | Mythic | — | 1199 |
| Crimson Shield (admin only) | Shield | Mythic | — | — |

## Skin ladders

Robux, by rarity. Kart skins sit a tier above ability skins because they drop far less often.

| Rarity | Kart skin | Ability skin |
|---|---:|---:|
| Rare | 399 | 299 |
| Epic | 799 | 499 |
| Legendary | 1399 | 999 |
| Mythic | not sold (leaderboard) | 1199 |

## Streak recovery

Buying back the win streak a loss wiped (`PriceConfig.StreakRecover`, charged by
`StreakRecoverService`). Priced in Volts by how many recoveries the player has EVER bought, so the
rung never resets: 25, 50, 75, 125, 200, 300, 450, 700, then 1000 for every one after.

The modal's second button buys the same rung for Robux, one dashboard product per rung
(`PriceConfig.StreakRecoverProducts`). Five products for nine Volt rungs, so rung 5 and up all prompt
the last one; the price shown is the dashboard's, published on the storefront payload and hidden when
a rung has no product.

| Rung | Volts | Product | Id |
|---:|---:|---|---:|
| 1 | 25 | Recover Winstreak 1 | 3712095009 |
| 2 | 50 | Recover Winstreak 2 | 3712095037 |
| 3 | 75 | Recover Winstreak 3 | 3712095050 |
| 4 | 125 | Recover Winstreak 4 | 3712095282 |
| 5+ | 200+ | Recover Winstreak 5 | 3712095301 |

## Robux products

An item is buyable for Robux exactly when a developer product exists for it, pinned by id in
`CatalogKinds.ProductIds`. Anything below has no product, so its Robux button **hides** — the Volts
price still stands. That is the designed state, not a bug; never paper over it with a hardcoded price.

### TODO

- [ ] **Price the 38 existing products.** All of them sit at R$1 on the dashboard, which is what a
      player is now charged. Blocks any real launch — and now that the Robux numbers above are
      authored rather than converted, the dashboard is the ONLY place they can be made true.
- [ ] **Skins now need their products more than anything else.** They are Robux-or-crate, so a skin
      with no dashboard product has no purchase path at all — it is crate-only until one exists.
- [ ] **Make the 7 missing products** — the 6 paints and `Kart4_BananaDenis`, listed below. Deferred,
      not forgotten.
- [ ] Rename the `Kart2_Voltquad` product — the dashboard spells it "Voldquad". Cosmetic (the pin is
      by id) but players see it at checkout.

| Kind | Id | Name | Volts |
|---|---|---|---:|
| Paints | `Crimson` | Red | 300 |
| Paints | `Ocean` | Ocean | 300 |
| Paints | `Slime` | Slime | 500 |
| Paints | `Bubblegum` | Bubblegum | 800 |
| Paints | `Midnight` | Midnight | 1200 |
| Paints | `Gold` | Gold | 2500 |
| ModelSkins | `Kart4_BananaDenis` | denis | 3000 |
| AbilitySkins | `NitroBoost_Blue` | Blue Flame | 1000 |
| AbilitySkins | `Shield_Aegis` | Guardian | 1500 |
| AbilitySkins | `Jump_Chopper` | Chopper | 1800 |

Everything else is covered: all six sellable karts, all seven sellable kart skins, every player-facing
ability, and the ten ability skins belonging to the paid abilities.

Two more are deliberately absent and should stay that way — `Kart6_ArminSupercar` and
`Kart6_ShadowDrifter` are admin skins behind an Owners allowlist, and their 5000-Volt rows are display
only. Giving them a product would put them on the shelf. The three ability skins above belong to the
free starter abilities, which is likely why they were skipped.

To cover one: make the product on the dashboard, then add its id to `CatalogKinds.ProductIds`
(`["Paints:Gold"] = <id>`). Nothing else — price, prompt and receipt handler all follow from that row.
