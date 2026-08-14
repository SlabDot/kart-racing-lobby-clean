--@title: HourlyShopService
--[[@description:
	The shop's hourly shelf: two rows of five (paid skins + abilities on top, sprays below), and the
	paid skip-ahead. Clock-derived like StockShopService, with one difference -- a player can pay
	`HourlyShopConfig.RerollCost` Volts to jump their own shelf to the next draw before the hour is up.

	That makes the shelf PER PLAYER, so unlike the other two stock services this one publishes to one
	client at a time rather than broadcasting.

	And unlike them it is STORED (DataTemplate.HourlyShop) rather than re-derived on demand, because the
	draw is weighted by what the player owns -- so re-deriving it hands back a different five the moment
	they buy anything, which is not a rotation, it is the shelf moving under their hands. Rolled once,
	saved, and re-rolled by exactly two things: the hour turning over, and the paid skip. The record
	carries the cycle it was rolled for, so a stale one expires by simply not matching.

	Robux offers (kart + ability skins) are NOT bought here. Those are dashboard products and the
	client prompts them straight through MonetizationController; this service only ever moves Volts,
	which is also what keeps the rate limit meaningful.

	Remotes:
		HourlyShelf        (RF)   -> { cycle, resetsAt, rerolls, rerollCost, paid = { Offer }, sprays = { Offer } }
		HourlyShelfUpdate  (S->C) same payload, sent to one player on a reset or a reroll
		HourlyBuyRequest   (C->S) row, slot
		HourlyRerollRequest(C->S) --
		HourlyShopResult   (S->C) ok, action, id, reason
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local RateLimit = require(Shared.RateLimit)
local HourlyShopConfig = require(Config.HourlyShopConfig)
local KartShopConfig = require(Config.KartShopConfig)
local AnalyticsConfig = require(Config.AnalyticsConfig)
local Log = require(Shared.Log)
local Catalog = require(script.Parent.MonetizationService.Catalog)
local Import = require(script:FindFirstAncestor("Services").Import)

local HourlyShopService = {}

-- Buys per second. Every one writes a profile, and a human presses a card once.
local BUY_RATE = 2
-- Shelf reads per second. Higher than a buy because the panel legitimately asks on every open, and a
-- player can open and close the shop faster than they can buy from it.
local SHELF_READ_RATE = 5

local cycle = -1
local resetsAt = 0
-- How many skips this player has paid for INSIDE the current cycle. Read off the saved shelf rather
-- than a table here: the count and the shelf it bought have to expire together, and two places
-- remembering the same hour is how one of them ends up a cycle behind.
local function rerollsOf(player: Player): number
	local saved = Import("DataService"):Get(player, "HourlyShop")
	if type(saved) ~= "table" or saved.Cycle ~= cycle then
		return 0
	end
	return tonumber(saved.Rerolls) or 0
end

-- THE DRAW, FROZEN. The rolled shelf lives on the PROFILE (DataTemplate.HourlyShop); this is only a
-- per-server cache of the rehydrated offers so a repaint is not a pool walk. userId -> the five-and-five
-- this player was actually shown, plus the (cycle, rerolls) it was drawn for.
--
-- This exists because the draw is WEIGHTED BY OWNERSHIP (ownershipWeight below), which means it is not
-- a pure function of the clock the way the config's other shelves are -- it is a function of the clock
-- AND of what the player owns at the instant it runs. Re-running it to answer a buy therefore rolled a
-- different five as soon as anything they owned had changed, and the thing that changes what they own
-- is buying from this very shelf.
--
-- So: buy slot 3, and the next press resolves against a shelf nobody has ever seen. The server grants
-- whatever now sits at that index and replies with its id; the client finds that id on a DIFFERENT card
-- and stamps that one OWNED. "I bought slot 3 and slot 4 went owned" is exactly this, and it needs no
-- race -- two presses in a row are enough.
--
-- Drawn once and kept, so the shelf a player is looking at is the shelf their press is answered
-- against. Dropped when the cycle rolls or they pay to skip ahead, which are the only two things that
-- are SUPPOSED to change it.
type Shelf = { cycle: number, rerolls: number, paid: { any }, sprays: { any } }
local shelves: { [number]: Shelf } = {}

-- A shop spray unlocks on ONE KART, the same as one out of a crate -- buying the whole garage's worth
-- is what the garage's own shelf is for. Which kart is decided HERE rather than in the config: it has
-- to be a kart the player actually owns, and the config draw is a pure function of the clock that
-- knows nothing about who is looking at it.
--
-- Rolled per slot off the same cycle+reroll seed, so the row is stable while the shelf is: a card that
-- named a different kart every repaint would be advertising something the buy could not honour.
local function ownedKarts(player: Player): { string }
	local DataService = Import("DataService")
	local owned = DataService:Get(player, "OwnedKarts")
	local out = {}
	if type(owned) == "table" then
		for _, id in owned do
			-- MATCHED BY SHAPE, the same rule CatalogKinds.Karts.ids() uses, because a profile's
			-- OwnedKarts is not a list of karts you can drive. It also holds the STAT PRESETS
			-- (`Default`, `Heavy`) that real configs clone their tuning from -- and those resolve
			-- through descriptorOf perfectly happily, `Default` even answering to the name "Standard".
			-- So the shelf was selling sprays "for Standard" and "for Heavy", which are not karts.
			--
			-- The pattern also drops Tank and Skate, an admin allowlist rather than anyone's garage.
			if type(id) == "string" and string.match(id, "^Kart%d+$") and not KartShopConfig.isSpecialKart(id) then
				table.insert(out, id)
			end
		end
	end
	table.sort(out) -- the profile's order is not promised; the draw has to be
	return out
end

local function kartForSlot(player: Player, spray: string, slot: number, spins: number): string?
	local karts = ownedKarts(player)
	if #karts == 0 then
		return nil
	end
	local rng = Random.new(cycle * 31 + spins * 977 + slot)
	local start = rng:NextInteger(1, #karts)
	-- Walk from a rolled start and take the first kart that does NOT already have this spray, so the
	-- shelf offers something buyable rather than five cards the player has already paid for. Falls back
	-- to the rolled kart when they own it on all of them -- the card then reads OWNED, which is true.
	local KartShopService = Import("KartShopService")
	for step = 0, #karts - 1 do
		local kart = karts[((start - 1 + step) % #karts) + 1]
		if not KartShopService.ownsSkin(player, spray, kart) then
			return kart
		end
	end
	return karts[start]
end

-- Bends the paid draw toward what this player has already unlocked: a skin for an ability or kart they
-- own is worth several times one for something they cannot use yet. Built once per shelf rather than
-- per candidate -- the draw asks for a weight repeatedly, and a profile read inside that loop would be
-- hundreds of reads to lay out five cards.
local function ownershipWeight(player: Player): (HourlyShopConfig.Offer) -> number
	local DataService = Import("DataService")
	-- Two questions per candidate: do they own the thing it goes ON, and do they already have the skin
	-- ITSELF. Read once per shelf rather than per candidate -- the draw asks for a weight repeatedly,
	-- and a profile read inside that loop is hundreds of reads to lay out five cards.
	local function setOf(field: string): { [string]: boolean }
		local set = {}
		local list = DataService:Get(player, field)
		if type(list) == "table" then
			for _, id in list do
				if type(id) == "string" then
					set[id] = true
				end
			end
		end
		return set
	end
	local parents: { [string]: { [string]: boolean } } = {
		Abilities = setOf("OwnedAbilities"),
		Karts = setOf("OwnedKarts"),
	}
	local skins: { [string]: { [string]: boolean } } = {
		AbilitySkins = setOf("OwnedAbilitySkins"),
		ModelSkins = setOf("OwnedKartModelSkins"),
	}
	-- Sprays are held PER KART, as "<kartId>:<skinId>" beside the bare id that means the whole garage.
	-- So "already have it" is only true once every kart they own has it -- while one is still missing,
	-- there is something here to sell them.
	local paints = setOf("OwnedKartSkins")
	local myKarts = ownedKarts(player)
	local function sprayFullyHeld(id: string): boolean
		if paints[id] then
			return true -- owned outright; no kart is missing it
		end
		if #myKarts == 0 then
			return false
		end
		for _, kart in myKarts do
			if not paints[`{kart}:{id}`] then
				return false
			end
		end
		return true
	end

	return function(entry)
		local base = HourlyShopConfig.weightOf(entry)
		-- LOCKED IS THE POINT. A cosmetic they already hold can only draw a card reading OWNED, so it
		-- drops to near nothing whatever it goes on.
		if entry.kind == "Paints" then
			return base * (if sprayFullyHeld(entry.id) then HourlyShopConfig.AlreadyOwnedShare else 1)
		end
		local held = skins[entry.kind]
		if held and held[entry.id] then
			return base * HourlyShopConfig.AlreadyOwnedShare
		end
		local kind, parent = HourlyShopConfig.parentOf(entry)
		-- UNLOCKED PARENT + LOCKED SKIN is the card worth a slot, and it is the one that gets the
		-- weight. No parent (or one we cannot resolve) counts as usable rather than as a stranger: an
		-- offer nothing vouches for should sit at the top rate, not the bottom of the shelf.
		if not (kind and parent) or (parents[kind] and parents[kind][parent]) then
			return base * HourlyShopConfig.OwnedParentBoost
		end
		return base * HourlyShopConfig.UnownedParentShare
	end
end

local SAVE_FIELD = "HourlyShop"

-- id -> Offer for a row, so a stored shelf can be turned back into offers without re-drawing.
local function poolIndex(row: string): { [string]: any }
	local byId = {}
	for _, offer in HourlyShopConfig.poolFor(row) do
		byId[offer.id] = offer
	end
	return byId
end

-- A spray carries the kart it unlocks on, so it stores as "<kartId>:<skinId>". A player who owned no
-- kart when it was rolled has no kart on the card and stores the bare id.
local function packSpray(offer: any): string
	return if offer.kart then `{offer.kart}:{offer.id}` else offer.id
end

-- Stored ids -> offers, or nil if ANY of them no longer exists. A whole-row answer on purpose: a
-- config edit that retires a skin mid-hour would otherwise leave a four-card row with a hole in it,
-- and re-rolling the row is both simpler to reason about and what the player sees anyway.
local function unpack(row: string, stored: { string }?): { any }?
	if type(stored) ~= "table" or #stored == 0 then
		return nil
	end
	local byId = poolIndex(row)
	local out = {}
	for i, entry in stored do
		local kart, id = string.match(entry, "^(.-):(.*)$")
		if not id then
			id = entry
		end
		local offer = byId[id]
		if not offer then
			return nil -- retired from the pool since it was rolled; the row has to be re-drawn
		end
		-- A COPY: poolFor hands back freshly built offers, but `owned` and `kart` are stamped per player
		-- and this must not write them onto anything another player's payload might share.
		local copy = table.clone(offer)
		copy.kart = if kart ~= "" then kart else nil
		out[i] = copy
	end
	return out
end

-- Declared here, defined below: drawFor falls through to it, and it is written after the reader it
-- serves. Kept a local rather than a service method -- rolling a shelf is not something another service
-- may ask for, and the two callers are both in this file.
local roll: (Player, number) -> ({ any }, { any })

-- The frozen draw for this player: read from the profile if it was rolled for this cycle and reroll
-- count, otherwise rolled now and SAVED. See `shelves` above for why re-rolling per request is the bug.
local function drawFor(player: Player): ({ any }, { any })
	local DataService = Import("DataService")
	local saved = DataService:Get(player, SAVE_FIELD)
	local n = if type(saved) == "table" and saved.Cycle == cycle then (tonumber(saved.Rerolls) or 0) else 0

	local held = shelves[player.UserId]
	if held and held.cycle == cycle and held.rerolls == n then
		return held.paid, held.sprays
	end
	if type(saved) == "table" and saved.Cycle == cycle then
		local paid, sprays = unpack(HourlyShopConfig.PAID, saved.Paid), unpack(HourlyShopConfig.SPRAYS, saved.Sprays)
		if paid and sprays then
			shelves[player.UserId] = { cycle = cycle, rerolls = n, paid = paid, sprays = sprays }
			return paid, sprays
		end
	end
	return roll(player, n)
end

-- Roll a fresh shelf for `n` skips and commit it. The ONLY thing that may call this is a cycle rollover
-- (n = 0) or a paid reroll (n + 1) -- a buy must never reach it, which is the whole bug this fixes.
function roll(player: Player, n: number): ({ any }, { any })
	-- One weight function for BOTH rows, built once: it reads five owned-lists off the profile, and
	-- building it twice would double that for a shelf that is one thing.
	local weigh = ownershipWeight(player)
	local paid = HourlyShopConfig.shelfFor(HourlyShopConfig.PAID, cycle, n, weigh)
	local sprays = HourlyShopConfig.shelfFor(HourlyShopConfig.SPRAYS, cycle, n, weigh)
	-- The kart a spray unlocks on is part of the DRAW, not of the stamp: kartForSlot walks to the first
	-- kart that does not already have this spray, so re-running it after a purchase silently re-points
	-- the same card at a different kart -- a second way for a card to stop meaning what it showed.
	for slot, offer in sprays do
		offer.kart = kartForSlot(player, offer.id, slot, n)
	end

	local paidIds, sprayIds = {}, {}
	for i, offer in paid do
		paidIds[i] = offer.id
	end
	for i, offer in sprays do
		sprayIds[i] = packSpray(offer)
	end
	-- CACHED ONLY IF IT COULD BE SAVED, and both happen together. A profile loads asynchronously, so a
	-- player who reaches the shop before theirs lands rolls against EMPTY owned-lists -- every weight
	-- reads as "owns nothing", which is not their shelf. Caching that would have pinned the wrong five
	-- for the rest of the session (the cache hit would beat the profile arriving) and, having never been
	-- written, it would differ again on their next join. Unsaved means uncached, so the next ask -- a
	-- second later, with the profile in -- rolls the real one.
	local DataService = Import("DataService")
	if DataService:GetProfile(player) then
		shelves[player.UserId] = { cycle = cycle, rerolls = n, paid = paid, sprays = sprays }
		DataService:Set(player, SAVE_FIELD, { Cycle = cycle, Rerolls = n, Paid = paidIds, Sprays = sprayIds })
	end
	return paid, sprays
end

local function shelfFor(player: Player)
	local paid, sprays = drawFor(player)
	-- OWNERSHIP IS STAMPED HERE, not worked out again on the client. The client was re-deriving it from
	-- the owned-lists, which meant two implementations of one rule and a card that could disagree with
	-- the server that answers the buy -- exactly the "it says I own it but the card doesn't" case. A
	-- spray is the hard one: it is held per kart, so whether THIS card is owned depends on the kart the
	-- server picked for it, which the client has only just been told about.
	local KartShopService = Import("KartShopService")
	for _, offer in paid do
		local verbs = Catalog.Kinds[offer.kind]
		offer.owned = verbs ~= nil and verbs.owns(player, offer.id)
	end
	for _, offer in sprays do
		offer.owned = KartShopService.ownsSkin(player, offer.id, offer.kart)
	end
	return paid, sprays
end

-- Is this on the player's CURRENT shelf, and what does it cost there? Asked by the garage's own buy
-- handler (KartShopService.buySkin), which sells sprays off this very shelf and has to answer against
-- the same five cards -- otherwise the rotation is decoration to anyone who fires that remote directly.
--
-- Deliberately the WHOLE shelf, both rows: the caller names the kind it means.
function HourlyShopService.offerFor(player: Player, kind: string, id: string): HourlyShopConfig.Offer?
	local paid, sprays = shelfFor(player)
	for _, list in { sprays, paid } do
		for _, offer in list do
			if offer.id == id and offer.kind == kind then
				return offer
			end
		end
	end
	return nil
end

local function payload(player: Player): any
	-- shelfFor FIRST: it is what rolls and saves a shelf for a new cycle, and asking for the count
	-- before that would read the previous hour's record and price the next skip off a dead ladder.
	local paid, sprays = shelfFor(player)
	local done = rerollsOf(player)
	return {
		cycle = cycle,
		resetsAt = resetsAt,
		rerolls = done,
		-- The price of the NEXT one, not the ladder: the button shows one number, and sending the whole
		-- table would let the client pick the rung rather than read it.
		rerollCost = HourlyShopConfig.rerollCost(done),
		paid = paid,
		sprays = sprays,
	}
end

local function push(player: Player)
	Network:FireClient("HourlyShelfUpdate", player, payload(player))
end

local function reply(player: Player, ok: boolean, action: string, id: string, reason: string?)
	Network:FireClient("HourlyShopResult", player, ok, action, id, reason or "")
end

-- Every refusal says so in the log, with enough to act on: who, which row and slot, what they were
-- reaching for and the reason the code gave. A buy that silently does nothing is the one bug report
-- that cannot be chased, and the client only ever sees the reason CODE.
local function refuse(player: Player, action: string, id: string, reason: string, detail: string?)
	Log.printf(
		"[HourlyShop] %s cannot %s %s: %s%s",
		player.Name,
		action,
		if id ~= "" then id else "(nothing)",
		reason,
		if detail then ` — {detail}` else ""
	)
	reply(player, false, action, id, reason)
end

-- Rebuild if `now` belongs to a cycle we haven't drawn. Returns seconds to the next boundary so the
-- caller sleeps to it rather than polling.
local function refresh(): number
	local now = os.time()
	local current, endsAt = HourlyShopConfig.cycleAt(now)
	if current ~= cycle then
		cycle = current
		resetsAt = endsAt
		-- Everyone's skips die with the cycle they were bought in, and the saved shelf with them: the
		-- record carries the hour it was rolled for, so a stale one simply stops matching and the push
		-- below rolls each player a fresh shelf against the new cycle. Nothing has to be expired by hand.
		--
		-- The per-server cache IS cleared, so a server up for days is not holding a shelf for every player
		-- who ever opened the shop.
		table.clear(shelves)
		for _, player in Players:GetPlayers() do
			push(player)
		end
	end
	return math.max(1, resetsAt - now)
end

local function offerAt(player: Player, row: string, slot: number): HourlyShopConfig.Offer?
	local paid, sprays = shelfFor(player)
	local list = if row == HourlyShopConfig.SPRAYS then sprays else paid
	return list[slot]
end

local function buy(player: Player, row: string, slot: number)
	local offer = offerAt(player, row, slot)
	if not offer then
		return refuse(player, "buy", "", "not-on-shelf", `row={row} slot={slot}`)
	end
	-- A Robux offer has no Volts price, and charging the converted one would sell a 799-Robux skin for
	-- Volts the economy never meant to accept. The client prompts those as products instead.
	if offer.volts <= 0 then
		return refuse(player, "buy", offer.id, "not-for-volts", `{offer.kind} is Robux-or-crate`)
	end
	local allowed, why = Catalog.canBuy(player, offer.kind, offer.id)
	if not allowed then
		-- `owned` here is the WHOLE-GARAGE unlock, which a per-kart sale cannot narrow. Worth spelling
		-- out: a dev top-up grants sprays outright, and every spray card is then unbuyable forever with
		-- nothing on screen saying why.
		return refuse(player, "buy", offer.id, why or "refused",
			`{offer.kind}{if offer.kart then " for " .. offer.kart else ""}`)
	end

	local DataService = Import("DataService")
	if not DataService:GetProfile(player) then
		return refuse(player, "buy", offer.id, "no-profile")
	end
	local volts = tonumber(DataService:Get(player, "Coins")) or 0
	if volts < offer.volts then
		return refuse(player, "buy", offer.id, "not-enough-volts", `has {volts}, needs {offer.volts}`)
	end
	-- Charged only once the grant lands. Catalog.grant returns false when the player already owned it,
	-- and taking the Volts first would leave them paying for nothing on a race between two presses.
	--
	-- `scope` is the kart a spray unlocks on. Only Paints reads it; every other kind ignores it. The
	-- kart comes off the OFFER rather than being re-rolled here, so what was on the card is what is
	-- bought -- re-deciding at buy time is how a player ends up with a spray on a kart they were not
	-- looking at.
	if not Catalog.grant(player, offer.kind, offer.id, AnalyticsConfig.RewardSource.Purchase, offer.kart) then
		return refuse(player, "buy", offer.id, "owned", "the grant refused it; nothing was charged")
	end
	DataService:Increment(player, "Coins", -offer.volts)
	Import("Analytics").spentVolts(player, offer.volts, AnalyticsConfig.Transaction.ShopPurchase, offer.id)
	Import("ChatAnnounce").bought(player, offer.kind, offer.id)
	-- No push. The shelf has NOT changed -- the same five things are still on it, one of them is now
	-- yours -- and re-sending it would make the client crossfade the whole row for a single card. The
	-- reply is enough: the client stamps that one card OWNED off it.
	reply(player, true, "buy", offer.id)
end

local function reroll(player: Player)
	local DataService = Import("DataService")
	if not DataService:GetProfile(player) then
		return refuse(player, "reroll", "", "no-profile")
	end
	-- The current shelf has to exist before it can be skipped: a player whose first press this cycle is
	-- Restock would otherwise be charged rung one to roll from nothing, and the roll below would then be
	-- their FIRST shelf rather than their second.
	shelfFor(player)
	-- Priced off the count the SERVER holds, never off anything the client sent: the whole ladder is
	-- worth nothing if a player can ask to pay rung one forever.
	local done = rerollsOf(player)
	local cost = HourlyShopConfig.rerollCost(done)
	local volts = tonumber(DataService:Get(player, "Coins")) or 0
	if volts < cost then
		return refuse(player, "reroll", "", "not-enough-volts", `has {volts}, needs {cost}`)
	end
	DataService:Increment(player, "Coins", -cost)
	Import("Analytics").spentVolts(player, cost, AnalyticsConfig.Transaction.ShopPurchase, "hourly_reroll")
	-- The skip IS the next roll, committed to the profile in one step -- so the count and the shelf it
	-- bought can never disagree, and a rejoin lands back on the shelf that was paid for.
	roll(player, done + 1)
	reply(player, true, "reroll", "")
	push(player)
end

function HourlyShopService:Init()
	Network.getRemoteFunction("HourlyShelf")
	Network.getRemoteEvent("HourlyShelfUpdate")
	Network.getRemoteEvent("HourlyBuyRequest")
	Network.getRemoteEvent("HourlyRerollRequest")
	Network.getRemoteEvent("HourlyShopResult")
end

function HourlyShopService:Start()
	refresh()

	-- Throttled like the writes, though it only reads: a RemoteFunction yields a server thread per
	-- invoke, and an unthrottled one is a free way to make the server do work on demand. A refused read
	-- answers nil, which the client already handles as "the shelf did not answer".
	local readLimit = RateLimit.New(SHELF_READ_RATE)
	Network.getRemoteFunction("HourlyShelf").OnServerInvoke = function(player)
		if not readLimit:CheckRate(player) then
			return nil
		end
		return payload(player)
	end

	local buyLimit = RateLimit.New(BUY_RATE)
	Network.OnServerEvent("HourlyBuyRequest"):Connect(function(player, row, slot)
		if type(row) ~= "string" or type(slot) ~= "number" or slot ~= slot then
			return
		end
		-- The row is an ALLOWLIST, not a passed-through string. It used to be compared against SPRAYS and
		-- fall through to the paid row on anything else, so a client sending "" or a 10kB string still got
		-- served -- harmless in outcome, but it means an unrecognised row was indistinguishable from a
		-- real one in the log, which is the wrong way round for the one surface that moves currency.
		if row ~= HourlyShopConfig.SPRAYS and row ~= HourlyShopConfig.PAID then
			return
		end
		if not buyLimit:CheckRate(player) then
			return
		end
		buy(player, row, math.clamp(math.floor(slot), 1, HourlyShopConfig.Slots))
	end)

	local rerollLimit = RateLimit.New(BUY_RATE)
	Network.OnServerEvent("HourlyRerollRequest"):Connect(function(player)
		if rerollLimit:CheckRate(player) then
			reroll(player)
		end
	end)

	Players.PlayerRemoving:Connect(function(player)
		-- Only the cache. The shelf itself is on the profile now, which is the point: they come back to
		-- the one they left, on this server or any other.
		shelves[player.UserId] = nil
	end)

	task.spawn(function()
		while true do
			task.wait(refresh())
		end
	end)
end

return HourlyShopService
