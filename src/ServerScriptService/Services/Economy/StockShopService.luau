--@title: StockShopService
--[[@description:
	The rotating ability shelf behind the StockShop panel: what is on sale this cycle. The shelf is
	clock-derived (StockShopConfig.shelfAt), so no cursor is stored and nothing is per-server -- the
	service publishes what the current instant implies and sleeps to the next boundary, which means a
	restart resumes mid-cycle instead of starting a fresh shelf, and every server is on the same one.

	Scarcity is the CLOCK, not a unit count: nothing runs out, so there is no per-server remainder to
	disagree about and no reason to hop servers looking for a fresh one. A shelved ability is buyable
	until the reset takes it away -- and, until then, LENT: isLoaned/loanedIds let anyone equip and cast
	it without owning it, in training and in matches alike. The loan is derived, never written to a
	profile, so the ability stays fully priced and buyable while it is on trial.

	One exception to "nothing is stored": the Robux RESTOCK (ShopConfig "Ability Restock"). It buys
	that player a private shelf -- the same draw with their restock count salted into the seed -- which
	lives on their profile until the cycle turns over and puts them back on the clock's shelf with
	everyone else. So every read here is per-player, and a Volts buy is checked against the shelf the
	buyer is actually looking at.

	Remotes:
		StockShelf       (RF)     -> { cycle, resetsAt, offers = { { slot, abilityId, volts, robux, rarity } } }
		StockShelfUpdate (S->C)   same payload, broadcast on a reset and to one player on a restock
		StockBuyRequest  (C->S)   slot
		StockBuyResult   (S->C)   ok, abilityId, reason
		AbilityLoanSwapped (S->C) { { lost, gained } } -- a reset took a lent ability out of the rack
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local RateLimit = require(Shared.RateLimit)
local StockShopConfig = require(Config.StockShopConfig)
local AbilityConfigs = require(Shared.Abilities)
local Zones = require(Shared.Zones)
local Import = require(script:FindFirstAncestor("Services").Import)

local StockShopService = {}

-- Buys per second. Every one of these writes to a profile, and a human presses a card once.
local BUY_RATE = 2

-- Fired with the { lost, gained } pairs when a reset takes a loaned ability out of someone's rack.
local SWAP_REMOTE = "AbilityLoanSwapped"

local pool: { string } = {}
-- Abilities the shelf must carry whatever the clock rolled, for as long as something holds them
-- there: the Disco Party event puts Dance Party on sale for its whole run, and an admin can hold one
-- by hand. Runtime, and deliberately not StockShopConfig.Pool.Pinned -- that one is authored and
-- permanent, these have to arrive and leave mid-cycle without redrawing anybody's shelf.
--
-- KEYED BY HOLDER, because there is more than one: a single slot meant a disco starting mid-session
-- silently replaced an admin's pin and then cleared it on the way out. Same lesson as the ability
-- slot-lock hooks, which had exactly this bug between football and the Force event.
local pinned: { [string]: string } = {}

local function pinnedIds(): { string }
	local out: { string } = {}
	for _, id in pinned do
		if not table.find(out, id) then
			table.insert(out, id)
		end
	end
	return out
end
local cycle = -1
local resetsAt = 0
local offers: { StockShopConfig.Offer } = {}

-- Forward-declared: broadcast has to send each player THEIR shelf, and the shelf a player is on is
-- decided by a restock stamp and the pin, both of which need the cycle this file sets up below.
local shelfFor: (player: Player) -> { StockShopConfig.Offer }

local function payload(shelf: { StockShopConfig.Offer }?): any
	local rows = {}
	for _, offer in (shelf or offers) do
		table.insert(rows, {
			slot = offer.slot,
			abilityId = offer.abilityId,
			volts = offer.volts,
			robux = offer.robux,
			rarity = offer.rarity,
		})
	end
	return { cycle = cycle, resetsAt = resetsAt, offers = rows }
end

-- Repair one player's rack against the shelf that just replaced theirs, and TELL THEM. The repair on
-- its own is silent, which is how a player standing in training found out by pressing a key that had
-- quietly become a different ability -- or, worse, read the swap as the game taking one away.
--
-- NEVER MID-RACE, for either half: see broadcast below.
local function reclaim(AbilityService: any, player: Player)
	local ok, _, swaps = pcall(AbilityService.normalizeLoadout, player)
	if ok and type(swaps) == "table" and #swaps > 0 then
		Network:FireClient(SWAP_REMOTE, player, swaps)
	end
end

-- Per player, because a paid restock and the event pin can both be live at once and the shelf they
-- imply is not the same for two people.
local function broadcast()
	-- The shelf that just left was LENDING what it carried (isLoaned), so anything a player had slotted
	-- on that loan is theirs no longer. Repaired here rather than at the next race, or it renders as a
	-- card that refuses to fire -- a broken HUD rather than something taken away.
	-- pcall'd around the Import too: the FIRST broadcast happens inside this service's own Start, which
	-- can be before AbilityService has loaded. A shelf that fails to publish because of that would be a
	-- shop that never opens.
	local okImport, AbilityService = pcall(Import, "AbilityService")
	for _, p in Players:GetPlayers() do
		Network:FireClient("StockShelfUpdate", p, payload(shelfFor(p)))
		-- NEVER MID-RACE. Repairing the rack here would swap the card out from under a player who is
		-- driving with it -- their loadout silently changing between corners. An expired loan KEEPS its
		-- slot for the rest of the match and simply stops firing (tryActivate gates on hasAccess); the
		-- HUD greys the card and says so. AbilityService repairs it on the way back out of the match.
		if okImport and p:GetAttribute(Zones.ATTR) ~= Zones.Zone.Match then
			reclaim(AbilityService, p)
		end
	end
end

-- THE LOAN LASTS THE RACE. A shelf the player STARTED a race on is theirs until that race ends:
-- an ability that dies between corners is a card that stops answering in the middle of the thing
-- it was lent for, and no amount of HUD can make that read as anything but the game taking it
-- away. Frozen per match id, so it lapses on its own the moment they are in a different race or
-- none -- there is nothing to expire and nothing to clean up on a normal exit.
local raceLoans: { [Player]: { matchId: string, ids: { string } } } = {}

local function matchIdOf(player: Player): string?
	local id = player:GetAttribute("MatchId")
	return if typeof(id) == "string" and id ~= "" then id else nil
end

-- Called with the OUTGOING shelf still in place: what it lends is exactly what a racer keeps.
local function freezeRaceLoans()
	for _, p in Players:GetPlayers() do
		local matchId = matchIdOf(p)
		if matchId and p:GetAttribute(Zones.ATTR) == Zones.Zone.Match then
			raceLoans[p] = { matchId = matchId, ids = StockShopService.loanedIds(p) }
		end
	end
end

-- Rebuilds the shelf if `now` belongs to a cycle we haven't drawn yet. Returns the seconds until the
-- next reset either way, so the caller can sleep to the boundary rather than poll.
local function refresh(): number
	local now = os.time()
	local current, endsAt = StockShopConfig.cycleAt(now)
	if current ~= cycle then
		freezeRaceLoans() -- before the shelf moves; after it, what they were racing with is gone
		cycle = current
		resetsAt = endsAt
		offers = StockShopConfig.shelfAt(cycle, pool)
		broadcast()
	end
	return math.max(1, resetsAt - now)
end

-- The restock this player has paid for THIS cycle, 0 for everyone else. A stamp from an older cycle
-- is not cleared anywhere: it simply stops matching, which is what expires the private shelf.
local function saltOf(player: Player): number
	local DataService = Import("DataService")
	if not DataService:GetProfile(player) then
		return 0
	end
	local row = DataService:Get(player, "StockShop")
	if type(row) ~= "table" or row.Cycle ~= cycle then
		return 0
	end
	return tonumber(row.Salt) or 0
end

local function isShelved(shelf: { StockShopConfig.Offer }, abilityId: string): boolean
	for _, offer in shelf do
		if offer.abilityId == abilityId then
			return true
		end
	end
	return false
end

-- A pinned ability REPLACES THE LAST slot; the clock's picks keep the slots they drew. Front-loading
-- it moved every card the shelf was already showing, so a pin changed the whole shelf instead of one
-- of it. Same shape as the Force event taking the LAST loadout slot.
--
-- Every row is rebuilt rather than renumbered in place: the drawn offers are shared with `offers`, and
-- writing a new slot number onto one of those would renumber the shelf everybody else is looking at.
local function withPin(shelf: { StockShopConfig.Offer }): { StockShopConfig.Offer }
	local ids = pinnedIds()
	if #ids == 0 then
		return shelf
	end
	local out: { StockShopConfig.Offer } = {}
	local isPinned: { [string]: boolean } = {}
	for _, id in ids do
		isPinned[id] = true
	end
	local room = math.max(0, StockShopConfig.Slots - #ids)
	for _, offer in shelf do
		if #out >= room then
			break
		end
		-- A pinned ability the clock ALSO rolled would otherwise appear twice, once in each half.
		if not isPinned[offer.abilityId] then
			table.insert(out, {
				slot = #out + 1,
				abilityId = offer.abilityId,
				volts = offer.volts,
				robux = offer.robux,
				rarity = offer.rarity,
			})
		end
	end
	for _, id in ids do
		if #out >= StockShopConfig.Slots then
			break
		end
		table.insert(out, {
			slot = #out + 1,
			abilityId = id,
			volts = StockShopConfig.voltsOf(id),
			robux = StockShopConfig.robuxOf(id),
			rarity = StockShopConfig.rarityOf(id),
		})
	end
	return out
end

-- What this player is actually being shown. Re-derived rather than cached: the draw is a handful of
-- weighted picks, and a cache would have to be invalidated on every reset anyway.
function shelfFor(player: Player): { StockShopConfig.Offer }
	local salt = saltOf(player)
	return withPin(if salt == 0 then offers else StockShopConfig.shelfAt(cycle, pool, salt))
end

local function offerAt(shelf: { StockShopConfig.Offer }, slot: number): StockShopConfig.Offer?
	for _, offer in shelf do
		if offer.slot == slot then
			return offer
		end
	end
	return nil
end

local function isSellable(abilityId: string): boolean
	for _, id in pool do
		if id == abilityId then
			return true
		end
	end
	return false
end

-- Whether `abilityId` can be bought with Volts right now, for the OTHER surfaces that sell the same
-- abilities (the garage's ability tab). Only an ability the shelf can carry is gated: a starter, an
-- excluded one or an empty pool answers true. Same shape as KartStockService.canBuy.
-- Hold `abilityId` on every shelf until `key` calls it off with nil. Each holder owns its own entry,
-- so an event and an admin can both pin without one clearing the other's.
function StockShopService.setPin(key: string, abilityId: string?)
	if pinned[key] == abilityId then
		return
	end
	if abilityId then
		pinned[key] = abilityId
	else
		-- Removed, not blanked: pinnedIds walks the table, and an empty string would shelve nothing
		-- under a real-looking slot.
		pinned[key] = nil
	end
	broadcast()
end

-- What is currently held, for anything that reports it.
function StockShopService.pinnedFor(key: string): string?
	return pinned[key]
end

function StockShopService.canBuy(player: Player, abilityId: string): boolean
	return not isSellable(abilityId) or isShelved(shelfFor(player), abilityId)
end

-- THE LOAN. A shelved ability may be equipped and cast without being owned, for as long as the shelf
-- carries it -- that is what the picker's "yours for a limited time" banner promises. Deliberately NOT
-- routed through OwnedAbilities: a loan that wrote to the profile would survive the reset, read as a
-- purchase to every buy path, and make the ability unsellable to the player it was advertised to.
-- (Same rule as an admin's temp grant: access is not ownership.)
function StockShopService.isLoaned(player: Player, abilityId: string): boolean
	if isShelved(shelfFor(player), abilityId) then
		return true
	end
	local held = raceLoans[player]
	return held ~= nil and held.matchId == matchIdOf(player)
		and table.find(held.ids, abilityId) ~= nil
end

function StockShopService.loanedIds(player: Player): { string }
	local out: { string } = {}
	for _, offer in shelfFor(player) do
		table.insert(out, offer.abilityId)
	end
	local held = raceLoans[player]
	if held and held.matchId == matchIdOf(player) then
		for _, id in held.ids do
			if not table.find(out, id) then
				table.insert(out, id)
			end
		end
	end
	return out
end

local function reply(player: Player, ok: boolean, abilityId: string, reason: string?)
	Network:FireClient("StockBuyResult", player, ok, abilityId, reason or "")
end

local function buyWithVolts(player: Player, slot: number)
	local offer = offerAt(shelfFor(player), slot)
	if not offer then
		return reply(player, false, "", "not-on-shelf")
	end
	local ok, reason = Import("AbilityService").BuyWithVolts(player, offer.abilityId)
	if not ok then
		return reply(player, false, offer.abilityId, reason)
	end
	-- The reason travels on a SUCCESS too: "token" is how the client knows a duplicate went to the
	-- backpack instead of flipping the card to owned.
	reply(player, true, offer.abilityId, reason)
end

-- Paid with Robux, so this is called from the RECEIPT (ShopConfig's "Ability Restock" grant) and never
-- from a client request: by the time it runs the purchase is done and there is nothing left to refuse.
-- Stamped and pushed in one step, so the count and the shelf it bought can never disagree.
function StockShopService.Restock(player: Player): boolean
	if #pool == 0 then
		warn(`[StockShopService] {player.Name} paid for a restock with no ability pool to draw from`)
		return false
	end
	local DataService = Import("DataService")
	if not DataService:GetProfile(player) then
		warn(`[StockShopService] {player.Name} paid for a restock with no profile loaded`)
		return false
	end
	DataService:Set(player, "StockShop", { Cycle = cycle, Salt = saltOf(player) + 1 })
	Network:FireClient("StockShelfUpdate", player, payload(shelfFor(player)))
	-- A private shelf replaces the one that was lending, so the same claw-back the cycle reset does.
	reclaim(Import("AbilityService"), player)
	return true
end

function StockShopService:Init()
	Network.getRemoteFunction("StockShelf")
	Network.getRemoteEvent("StockShelfUpdate")
	Network.getRemoteEvent(SWAP_REMOTE)
	Network.getRemoteEvent("StockBuyRequest")
	Network.getRemoteEvent("StockBuyResult")
end

function StockShopService:Start()
	pool = StockShopConfig.poolFrom(AbilityConfigs.playerIds())
	if #pool == 0 then
		warn("[StockShopService] no purchasable abilities to shelve; the stock shop stays empty")
		return
	end
	refresh()

	-- The frozen loan is keyed by a Player, so it would pin one for the life of the server.
	Players.PlayerRemoving:Connect(function(player)
		raceLoans[player] = nil
	end)

	Network.getRemoteFunction("StockShelf").OnServerInvoke = function(player)
		return payload(shelfFor(player))
	end

	local buyLimit = RateLimit.New(BUY_RATE)
	Network.OnServerEvent("StockBuyRequest"):Connect(function(player, slot)
		if type(slot) ~= "number" or slot ~= slot then return end
		if not buyLimit:CheckRate(player) then return end
		buyWithVolts(player, math.floor(slot))
	end)

	task.spawn(function()
		while true do
			task.wait(refresh())
		end
	end)
end

return StockShopService
