# Economy security

How money, items and gifts are kept honest, and the rules for adding to any of it.
Companion to `docs/monetization.md` (which covers *what* is sold and how a product is added).

## The five rules

1. **The server decides, always.** A remote carries intent, never a value. No client ever sends a
   price, a quantity, an owner or a currency delta.
2. **Priced means sellable.** A price of `0` means *not for sale in any currency* — crate-only,
   admin-only or granted. `PriceConfig` returns `0` for an id with no row, so "unpriced" and "not for
   sale" are deliberately the same value. Gate on the price being **positive**, never on whether the
   player can afford it: `coins < 0` is never true, so an affordability check alone hands the item
   over for free.
3. **Every economy remote type-checks its arguments and is rate-limited.** No exceptions; see the
   table below.
4. **Claim before you grant.** Anything driven by a Roblox receipt claims the `PurchaseId` against
   the profile *first* and releases it if the grant fails. A grant that isn't claimed can be
   delivered twice; a claim that isn't released strands a purchase the player paid for.
5. **Never report success before the save lands.** `PurchaseGranted` is returned only after the
   profile write is confirmed, or a server dying between the two takes the money and loses the item.

## The doors into the economy

| Door | Currency | Entry point | Authorisation |
|---|---|---|---|
| Kart / paint / model-skin buy | Volts | `KartShopService` | price > 0, not owned, on the shelf |
| Ability buy | Volts | `AbilityService.BuyWithVolts` | price > 0, not owned, not disabled/admin-only |
| Ability-skin buy | Volts | `AbilitySkinService` (`AbilitySkinBuyRequest`) | price > 0, not owned, not admin-only |
| Stock shelf | Volts | `StockShopService` | slot must be on the current shelf |
| Stock shelf *loan* | — | `StockShopService.isLoaned` | on the shelf now; casual/training only; expires at the reset, never persisted |
| Item shop | Volts | `ShopService` | `ItemShopConfig.costOf` (nil = not sold) |
| Catalogue | Robux | `Storefront` → `Catalog.canBuy` | priced, not owned, `requires` satisfied |
| Products / gamepasses | Robux | `MonetizationService` | `Products.Prompt` / `Gamepasses.PromptPurchase` |
| Gifting an item | — | `InventoryService:GiftItem` | giftable kind, not self, owned, recipient has headroom |
| Gifting Robux goods | Robux | `Gifts` | one gift in flight, regional price level |
| Admin grants | — | `AdminGifts` → `Catalog.grant` | `AdminAuth.isAdmin` |

`Catalog.canBuy` is the reference implementation of rule 2. When adding a Volts door, copy its
shape — the Volts side has drifted from it before and every skin priced `0` became free.

**The stock shelf LENDS what it carries, and a loan is not ownership.** An ability on the current
`StockShopService` shelf may be equipped and cast **in casual racing and in training** until the shelf
resets — that is what the
ability picker's "yours for a limited time" banner and the clock on each loaned tile promise. Nothing
is written to the profile: access is derived per call from `StockShopService.isLoaned`, which is why
the ability stays fully priced, still shows as unowned, and is still buyable while it is on trial.

**A loan is good in casual and training only — never ranked, never the tutorial.**
`StockShopConfig.lendsIn(modeId, inTutorial)` is the single place that rule is written, and both sides
ask it: the server in `AbilityService.hasAccess` / `normalizeLoadout`, the client in the Selection
picker and the race HUD's loan clock. Ranked is a ladder, and a ladder run on a rented ability measures
the shop rather than the player — trophies would be paid out for something that expires in ten minutes.
The tutorial runs on a fixed three (`TutorialConfig.AllowedAbilities`) and cannot take the offer
anyway. It tests `isRankedMode`, **not** `isRanked`: the latter answers no while the ranked feature is
dark, which would quietly let loans into ranked modes the moment they were switched on.

Every gate that asks *may this player put this ability on a kart* goes through
`AbilityService.hasAccess` (cast, `AbilityEquipRequest`, `normalizeLoadout`). Ownership questions —
buy paths, `Catalog`, analytics grants — stay on `AbilityService.ownsAbility`. Mixing the two is the
bug to avoid in both directions: a loan reaching a buy path makes a shelved ability unsellable to the
player it was advertised to, and ownership reaching the cast gate loses the trial entirely. When the
shelf turns over, `broadcast()` re-runs `normalizeLoadout` for everyone so a slot holding an expired
loan is repaired at once rather than rendering as a card that refuses to fire.

(Contrast `AdminLoan`, which *does* write to `OwnedAbilities`: an admin's temp grant has to survive a
server death, so it is ledgered and swept. The shelf is clock-derived and identical on every server,
so it needs neither.)

**Buying a skin does not require the item under it; equipping does.** A cosmetic is bought once and
worn on whatever the player owns now or later, so neither `Catalog` (no `requires` on `ModelSkins` /
`AbilitySkins`) nor the Volts doors ask for the kart or the ability. `equipModelSkin`, `equipSkin` and
`equipAbilitySkin` still refuse with `need-kart` / `need-ability` — there is nothing to put the look
on — and the garage says so rather than dropping the tap silently.

## Receipts

`Products.ProcessReceipt` is the most safety-critical function in the codebase. In order:

1. in-flight guard on `PurchaseId` (same server, concurrent deliveries)
2. wait for the purchaser's profile
3. **claim** the `PurchaseId` — atomically, inside one `DataService:Update`
4. gift hook (below)
5. run the handler against the **target** (recipient for a gift, purchaser otherwise)
6. mark the purchase on the recipient too, so a re-delivery on their side is a no-op
7. wait for the save, *then* return `PurchaseGranted`

Every failure path calls `releasePurchase` and returns `NotProcessedYet` so Roblox re-delivers.
An already-owned catalogue item pays back Volts rather than taking Robux for nothing — a developer
product is consumable and Roblox will sell the same one twice.

## Gifting Robux goods

A gift is prompted only after its record is **persisted and save-confirmed** (`savePendingGift`), so
a server dying mid-purchase can still resolve it. One gift may be in flight per player, and the
recipient is read from that server-side record — never from a client value or a mutable attribute, so
a gifter cannot re-target a purchase after paying.

### The inbox

A gift is owed to a **user id**, not to a `Player`. If the recipient isn't in the server when the
receipt lands, the gift goes to `GiftInbox` — its own DataStore, keyed by user id.

It has to be its own store: ProfileStore session-locks a profile to one server, so the purchaser's
server cannot write into the recipient's profile without fighting whoever holds it.

- **deposit** — `UpdateAsync` append, deduped on `PurchaseId`. Only once this returns true may the
  receipt settle. If it fails, `NotProcessedYet` is the correct answer, and the only place it is.
- **drain** — on `ProfileLoaded`, in any server, forever.

Delivery is **at least once**: entries are *leased* (a timestamp that expires) rather than cleared on
read, so a server dying mid-drain retries instead of eating the gift. What makes that safe is that
the grant claims the `PurchaseId` against the recipient's profile first, exactly as `ProcessReceipt`
does — so a replayed delivery grants nothing the second time. At-least-once delivery plus an
idempotent grant is exactly-once in effect.

Before the inbox, a recipient leaving mid-prompt left the receipt pending forever. The Robux was
already spent — Roblox charges at purchase and re-calls `ProcessReceipt` until it is granted — so the
gifter had paid for nothing and, because the pending record is what blocks a second gift, stayed
locked out of gifting across rejoins.

> The inbox also removes the reason gifting is restricted to players in your own server. The server
> half supports an absent recipient today; only the client picker still requires one.

## Dev-mode flags

`workspace.AbilityDevMode` and `workspace.KartDevMode` each drive a `grantAllForTesting` that runs on
**every** `ProfileLoaded` and tops up ownership with the whole catalogue. The top-up refuses
non-admins (`AdminAuth.isAdmin`, which passes in Studio) — the flags are server-wide and the grants
are permanent profile writes, so before that check every player who joined a server where an admin
had run `/unlock` kept the whole paid catalogue forever.

Both now default to **false**. This matters more than it looks: these are workspace attributes, so
toggling one in Studio **saves it into the place** and the code default never runs again.
`AbilityDevMode` shipped `true` and was giving every ability and every ability skin away on join,
which left the rotating ability shelf with nothing to sell. If the economy looks free, check these
first. `/unlock` and `/lock` flip both for a session.

Cleanup + backstop for a leak that already happened: `/purgescan` sweeps every profile that ever
played and repairs hits (version rollback via `DataService:RollbackAsync` first, catalogue strip
queued as the fallback); `/rollback` and `/purge` are the single-target twins; and the
`Economy/LeakGuard` service permanently strips any non-staff profile that LOADS owning the complete
catalogue — so even a future giveaway undoes itself on each victim's next join.

## Honeypot remotes

`Services/Core/Honeypot` arms decoy remotes in `ReplicatedStorage.Events`, named to match the real
ones because the thing being caught is someone dumping that folder and firing whatever looks
rewarding. No game code fires them, so a call is not evidence of exploiting — it *is* exploiting.

- A hit records user id, which trap and a timestamp to the `ExploitFlags_v1` store.
- **One durable write per user per server.** Without that, a script firing a trap in a loop turns the
  honeypot into a DataStore write-budget attack on ourselves. In-memory counters keep the real volume
  for `Honeypot.sessionFlags()`.
- **Log-only by default.** `workspace.HoneypotAction = "kick"` also disconnects. Deliberately no ban:
  a trap can be tripped by a scanner someone ran once, and an automatic permanent punishment on a
  signal nobody can appeal is how you lose a real player to a bad afternoon. Read the flags, then
  decide.
- Disabled in Studio, where the only person who could trip one is you.
- A decoy name must never collide with a real remote — a name that is real would flag every honest
  player instead. `armTrap` refuses rather than poisoning the data, so check the warning log after
  adding a remote.

`Honeypot.historyAsync(userId)` reads everything ever flagged for a user, for looking someone up.

## Adding an economy remote

1. `Network.getRemoteEvent` it in `Init`, connect in `Start`.
2. Type-check **every** argument, including nested payload fields. `type(x) ~= "string"` → return.
3. `RateLimit.New(n)` and `CheckRate(player)` before doing any work.
4. Re-check ownership and price server-side even when the UI already did. The client hides a button;
   it does not enforce anything.
5. Reply through the service's result remote so the UI can show the refusal reason.

A remote whose cost lands on *another* player — an invite, anything that broadcasts — needs a
tighter limit than one that only wastes our own time.

## Not currently enforced

- The whole profile replicates to its owner, including `PurchaseIdCache`, `GiftHistory`,
  `PendingGift`, `Onboarding` and `RobuxSpent`, which nothing client-side reads. Replicas are
  per-owner, so this is join **bandwidth**, not disclosure — nobody sees anyone else's data. Fixing
  it means a filtered mirror table and routing every `Set` to both; deliberate work, not a one-liner.
- A gift with no dashboard product is invisible rather than broken, by design — see
  `docs/monetization.md`. Never "fix" a hidden Robux button by hardcoding a price.
