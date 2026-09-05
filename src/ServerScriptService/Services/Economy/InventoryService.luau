--@title: InventoryService
--[[@description:
	Owns the player Inventory profile field (itemId -> quantity). Provides add/remove/count
	plus crate opening (weighted roll from CrateConfig) and consumable use (a consumable
	grants its ItemConfig `value` in Volts). All writes go through DataService, so the
	client sees inventory changes via its replica (DataController:Get("Inventory")).

	Remotes:
		CrateOpenRequest (C->S) crateId, qty        -- qty crates in ONE request, clamped to MAX_OPEN
		ItemUseRequest   (C->S) itemId
		ItemGiftRequest  (C->S) itemId, targetUserId
		InventoryResult  (S->C) action, ok, reason, extra   -- extra={crateId,opens} on crate open
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local RateLimit = require(Shared.RateLimit)
local ItemConfig = require(Config.ItemConfig)
local CrateConfig = require(Config.CrateConfig)
local CatalogKinds = require(Config.CatalogKinds)
local TokenConfig = require(Config.TokenConfig)
local KartSkinConfig = require(Config.KartSkinConfig)
local RarityConfig = require(Config.RarityConfig)
local AnalyticsConfig = require(Config.AnalyticsConfig)

local Import = require(script:FindFirstAncestor("Services").Import)
local DataService = Import("DataService")
local Analytics = Import("Analytics")
local QuestService = Import("QuestService")
-- Sibling of the monetization modules rather than a service: a crate drop and a product purchase
-- hand over the same shape, so they run through the same executor.
local Grants = require(script.Parent.MonetizationService.Grants)
local Catalog = require(script.Parent.MonetizationService.Catalog)

local InventoryService = {}

-- Per second. Each crate open is a weighted roll plus a profile write, so it is the one remote here
-- worth being strict about; using a consumable is cheaper and players do spam it.
local OPEN_RATE = 2
-- The biggest bulk chip on the item card. A request asking for more is clamped, not refused: the art
-- and this number are allowed to disagree without costing the player their press.
local MAX_OPEN = 10
local USE_RATE = 5
local GIFT_RATE = 1 -- two profile writes and a notice on someone else's screen

local function reply(player: Player, action: string, ok: boolean, reason: string?, extra: any?)
	Network:FireClient("InventoryResult", player, action, ok, reason or "", extra)
end

-- Volts paid when a roll can't actually be granted (duplicate skin, full stack). Returns what was
-- paid so the reveal can show it.
-- Which open the server SPEAKS for -- the one wheel watchers see and the one line chat announces.
-- Rarest first, so a ten-open is remembered by its best pull rather than by whatever came out first.
local function bestOpen(opens: { { [string]: any } }): { [string]: any }
	local best, bestRank = opens[1], -1
	for _, open in opens do
		local headline = open.rewards[1]
		local rank = if headline then RarityConfig.rank(CatalogKinds.look(headline).rarity) else -1
		if rank > bestRank then
			best, bestRank = open, rank
		end
	end
	return best
end

local function payRefund(player: Player, amount: number, sku: string): number
	if amount <= 0 then
		return 0
	end
	DataService:Increment(player, "Coins", amount)
	Analytics.earnedVolts(player, amount, AnalyticsConfig.Transaction.DuplicateRefund, sku)
	return amount
end

function InventoryService:GetCount(player: Player, itemId: string): number
	local inv = DataService:Get(player, "Inventory")
	return if type(inv) == "table" then tonumber(inv[itemId]) or 0 else 0
end

-- `source` is an AnalyticsConfig.RewardSource: an item arriving is inflow whether it was bought,
-- rolled out of a crate, or handed over by an admin, and the ledger can only separate them if the
-- caller says which.
-- Returns how many were ACTUALLY added, which is less than `qty` at the stack cap and zero for a
-- maxStack-1 cosmetic already owned. Callers that paid for the item have to handle the shortfall --
-- silently clamping is how a crate reward disappears.
function InventoryService:AddItem(player: Player, itemId: string, qty: number?, source: string?): number
	local item = ItemConfig.get(itemId)
	if not item then
		return 0
	end
	local n = math.floor(qty or 1)
	if n <= 0 then
		return 0
	end
	local added = 0
	DataService:Update(player, "Inventory", function(inv)
		local copy = table.clone(inv or {})
		local before = copy[itemId] or 0
		local after = math.min(item.maxStack, before + n)
		added = after - before
		copy[itemId] = after
		return copy
	end)
	if added <= 0 then
		return 0
	end
	Analytics.reward(player, AnalyticsConfig.RewardKind.Item, itemId, source or AnalyticsConfig.RewardSource.Crate)
	if CrateConfig.dropsFor(itemId) then
		Analytics.funnel(player, "Crate", "CrateObtained", { crateId = itemId })
	end
	return added
end

function InventoryService:RemoveItem(player: Player, itemId: string, qty: number?): boolean
	local n = math.floor(qty or 1)
	if n <= 0 or self:GetCount(player, itemId) < n then
		return false
	end
	DataService:Update(player, "Inventory", function(inv)
		local copy = table.clone(inv or {})
		local left = (copy[itemId] or 0) - n
		copy[itemId] = if left > 0 then left else nil
		return copy
	end)
	return true
end

-- Mint a spare copy of something the player already owns. Every duplicate lands here -- a wheel roll,
-- a bundle, a second buy off the stock shelf -- so a duplicate is one tradeable object rather than a
-- refund rule per path. Returns false only when the token could not be stored (stack cap, no profile).
function InventoryService:AddToken(player: Player, kind: string, id: string, source: string?): boolean
	return self:AddItem(player, TokenConfig.idFor(kind, id), 1, source or AnalyticsConfig.RewardSource.Crate) > 0
end

-- A RENTAL as an object: 15m / 30m / 1h of an ability, sitting in the inventory until it is used. The
-- clock only starts at USE, so one can be held indefinitely or handed to someone else first.
function InventoryService:AddTempAbility(player: Player, abilityId: string, seconds: number, source: string?): boolean
	local itemId = TokenConfig.tempIdFor(abilityId, seconds)
	if not itemId then
		warn(`[Inventory] {seconds}s is not one of the rental lengths; see TokenConfig.Durations`)
		return false
	end
	return self:AddItem(player, itemId, 1, source or AnalyticsConfig.RewardSource.Token) > 0
end

-- Cash a token in. Refuses -- WITHOUT spending it -- when the player already owns the thing: the
-- token stays tradeable rather than being burnt on something they can't use.
--
-- The copy is taken BEFORE the grant, so a grant that yields can't be run twice off one token; a
-- grant that then refuses puts it back, the same way a failed gift does.
function InventoryService:RedeemToken(player: Player, itemId: string, token: TokenConfig.Token): (boolean, string?, any?)
	local seconds = token.seconds
	if seconds then
		if Catalog.ownsOutright(player, "Abilities", token.id) then
			return false, "already-owned"
		end
		if not self:RemoveItem(player, itemId, 1) then
			return false, "none-owned"
		end
		local ok, why = Import("TempAbilityService").grant(player, token.id, seconds, AnalyticsConfig.RewardSource.Token)
		if not ok then
			self:AddItem(player, itemId, 1, AnalyticsConfig.RewardSource.Token)
			return false, why
		end
		return true, nil, { kind = token.kind, id = token.id, seconds = seconds }
	end

	-- OUTRIGHT: an ability the player is only holding through a Disco Party or a forced loadout is not
	-- one they own, and refusing the token for the length of the event would strand it. Redeeming it
	-- settles the loan into ownership, which is the whole point of spending it.
	if Catalog.ownsOutright(player, token.kind, token.id) then
		return false, "already-owned"
	end
	-- A spray unlocks on ONE kart, exactly as it does out of the wheel that minted the token: the shop
	-- is still the only place that paints the whole garage. Unlike the wheel this one steers AWAY from
	-- karts that already wear it -- the token is in hand and unlocking is all it does, so rolling onto a
	-- painted kart is a USE that does nothing. No spot left is refused here rather than at the grant: a
	-- Paints grant with no kart unlocks the spray outright.
	local kart: string? = nil
	if token.kind == "Paints" then
		local KartShop = Import("KartShopService")
		if #KartShop.ownedDrivableKarts(player) > 0 then
			kart = KartShop.rollSprayKart(player, token.id)
			if not kart then
				return false, "already-owned"
			end
		end
	end
	if not self:RemoveItem(player, itemId, 1) then
		return false, "none-owned"
	end
	if not Catalog.grant(player, token.kind, token.id, AnalyticsConfig.RewardSource.Token, kart) then
		self:AddItem(player, itemId, 1, AnalyticsConfig.RewardSource.Token)
		return false, "already-owned"
	end
	return true, nil, { kind = token.kind, id = token.id, kart = kart }
end

-- Consume one item: a token is cashed in, a consumable pays its Volt value. The reason is the
-- client's to show -- "you already have that skin" is the whole point of pressing USE on a spare.
function InventoryService:UseItem(player: Player, itemId: string): (boolean, string?, any?)
	local token = TokenConfig.parse(itemId)
	if token then
		return self:RedeemToken(player, itemId, token)
	end
	local item = ItemConfig.get(itemId)
	if not item or item.kind ~= "consumable" then
		return false, "not-usable"
	end
	if not self:RemoveItem(player, itemId, 1) then
		return false, "none-owned"
	end
	if item.value > 0 then
		DataService:Increment(player, "Coins", item.value)
		Analytics.earnedVolts(player, item.value, AnalyticsConfig.Transaction.ItemUsed, itemId)
	end
	return true
end

-- Hand one item to another player in this server. The recipient's headroom is checked BEFORE the
-- sender's copy is taken: taking first and rolling back on a clamped add logs a reward that never
-- happened, and any rollback that itself fails loses the item outright.
function InventoryService:GiftItem(sender: Player, target: Player, itemId: string): (boolean, string?)
	local item = ItemConfig.get(itemId)
	if not item or not ItemConfig.giftable(itemId) then
		return false, "not-giftable"
	end
	if target == sender then
		return false, "not-yourself"
	end
	if self:GetCount(sender, itemId) < 1 then
		return false, "none-owned"
	end
	if self:GetCount(target, itemId) >= item.maxStack then
		return false, "recipient-full"
	end
	if not self:RemoveItem(sender, itemId, 1) then
		return false, "none-owned"
	end
	-- RemoveItem yields (a profile write), so the headroom checked above can be gone by now and the
	-- recipient's profile can have been released outright. AddItem reports 0 for both — unchecked,
	-- that is the sender's item deleted rather than moved. Put it back and fail the gift instead.
	if self:AddItem(target, itemId, 1, AnalyticsConfig.RewardSource.Gift) < 1 then
		self:AddItem(sender, itemId, 1, AnalyticsConfig.RewardSource.Gift)
		return false, "recipient-full"
	end
	return true
end

local function skinWearable(player: Player, skinId: string): boolean
	local _, kartId = KartSkinConfig.findSkin(skinId)
	return kartId ~= nil and Import("KartShopService").ownsKart(player, kartId)
end

-- A drop with nothing left to give. Costs it `CrateConfig.OwnedWeight` of its pull rather than taking
-- it off the table -- owning things tilts the wheel toward what you don't have without ever making a
-- duplicate impossible.
--
-- A drop holding a SPRAY is never counted, whoever owns what: a spray out of a wheel unlocks on one
-- kart (see the `perKartPaints` grant below), so owning it says nothing about whether this pull can
-- still land somewhere new.
local function ownsDrop(player: Player, drop: CrateConfig.Drop): boolean
	if (drop :: any).paints then
		return false
	end
	local held = false
	for _, kind in CatalogKinds.List do
		for _, id in ((drop :: any)[CatalogKinds.Kinds[kind].grantField] or {}) do
			if not Catalog.owns(player, kind, id) then
				return false
			end
			held = true
		end
	end
	return held
end

-- Point a kart-skin drop at a kart in the GARAGE. What the table decides is the rarity of the pull;
-- which skin that rarity lands on is decided by what the player can actually wear, the same way a
-- spray's kart is (KartShopService.rollSprayKart). Without it the commonest outcome of the skin tail
-- is a look for a kart they don't own -- rare, and invisible.
--
-- WEARABILITY ONLY. Whether the skin is already owned is not this function's business: a duplicate is
-- a pull you can still have (it pays the refund), while a look for a kart you don't own is a pull you
-- cannot see. Own no kart the tail covers and the original stands rather than being forced somewhere.
local function redirectModelSkin(player: Player, drops, drop: CrateConfig.Drop, owns): CrateConfig.Drop
	local ids = (drop :: any).modelSkins
	if not ids or #ids ~= 1 or skinWearable(player, ids[1]) then
		return drop
	end
	return CrateConfig.rollWhere(drops, function(candidate)
		local other = (candidate :: any).modelSkins
		return other ~= nil and #other == 1 and skinWearable(player, other[1])
	end, nil, owns) or drop
end

-- Roll ONE drop off an already-paid-for crate and hand it over. The drop is a GRANT, so a crate can
-- pay out anything a shop product can and this needs no per-reward branch. Returns nil only when the
-- crate is misconfigured (every weight <= 0), which is the caller's cue to give that crate back.
local function rollOne(self, player: Player, crateId: string, drops): { [string]: any }?
	local owns = function(candidate: CrateConfig.Drop): boolean
		return ownsDrop(player, candidate)
	end
	-- THE ONBOARDING WHEEL PAYS A SPRAY. One open, while the lobby guide is standing on its wheel beat:
	-- the beat after it points at the garage and asks them to wear what came out, and every other row in
	-- the table is a fine pull with nothing to put on a kart. Falls through to the real table if the
	-- crate somehow holds no paint row at all.
	local drop = if Import("LobbyGuideService").guaranteedSpray(player)
		then CrateConfig.rollWhere(drops, function(candidate)
			return (candidate :: any).paints ~= nil
		end, nil, owns)
		else nil
	drop = drop or CrateConfig.roll(drops, nil, owns)
	drop = drop and redirectModelSkin(player, drops, drop, owns)
	if not drop then
		return nil
	end

	-- `true`: a spray out of a wheel unlocks on ONE of your karts, not the whole garage. Buying it in
	-- the shop is still what covers every kart -- that split is what keeps the shop worth using.
	local report = Grants.apply(player, drop, crateId, AnalyticsConfig.Transaction.CratePayout, true)

	-- Anything the grant couldn't land -- an item at its stack cap, a spray already on the kart it
	-- rolled -- is paid back, or the roll is simply lost and the reveal celebrates nothing. A skin
	-- already owned is no longer one of those: it mints a spare in the backpack (Grants), which is the
	-- payout. A spray never does, so a duplicate one is worth exactly this refund.
	local refund = 0
	for _, _missed in report.missed do
		refund += CrateConfig.refundFor(crateId)
	end
	refund = payRefund(player, refund, crateId)

	local rewards = {}
	if report.volts > 0 then
		table.insert(rewards, { kind = "Volts", id = "Volts", qty = report.volts })
	end
	for _, entry in report.given do
		table.insert(rewards, entry)
	end
	-- A missed reward is still what the crate rolled, so the card names it and says it was a
	-- duplicate rather than showing an empty box.
	for _, entry in report.missed do
		table.insert(rewards, { kind = entry.kind, id = entry.id, qty = entry.qty, kart = entry.kart, duplicate = true })
	end
	return { rewards = rewards, refund = refund }
end

-- Consume `qty` crates and roll each one. Bulk is ONE request, not N: the open rate limit would eat a
-- ten-tap loop, and ten separate debits are ten profile writes for one player decision.
--
-- Returns (ok, reason, extra) where extra is what the client reveal draws: one entry per crate opened,
-- each { rewards = { { kind, id, qty } ... }, refund = n } -- kind is "Volts" / "Items" / a
-- CatalogKinds kind. A partial batch never happens: the crates are taken up front or nothing is.
function InventoryService:OpenCrate(player: Player, crateId: string, qty: number?): (boolean, string?, { [string]: any }?)
	local drops = CrateConfig.dropsFor(crateId)
	if not drops or #drops == 0 then
		return false, "not-a-crate"
	end
	local count = math.clamp(math.floor(tonumber(qty) or 1), 1, MAX_OPEN)
	if not self:RemoveItem(player, crateId, count) then
		return false, "none-owned"
	end
	-- A crate carried in from an earlier session was never obtained on this server, so step 1 never
	-- opened a session -- and a step above 1 without one is dropped, taking RewardShown with it. Opening
	-- one here lets Roblox backfill the obtain it didn't see.
	if not Analytics.sessionId(player, "Crate") then
		Analytics.beginSession(player, "Crate")
	end
	Analytics.funnel(player, "Crate", "OpenPressed", { crateId = crateId, qty = count })

	local opens = {}
	for _ = 1, count do
		local open = rollOne(self, player, crateId, drops)
		if not open then
			-- Misconfigured crate. Give back whatever is left unrolled rather than eating it.
			self:AddItem(player, crateId, count - #opens, AnalyticsConfig.RewardSource.Crate)
			warn(`[Inventory] {crateId} has no rollable drops`)
			break
		end
		table.insert(opens, open)
	end
	if #opens == 0 then
		return false, "not-a-crate"
	end

	-- The payoff is a WHEEL thrown in the world, so the people standing around see it too. Watchers are
	-- told straight away; the OWNER's copy rides the InventoryResult reply below instead, because that
	-- is the message carrying the duplicate and the refund, and it is the one path that can fall back to
	-- a flat card if the world reveal refuses to play. Told what the SERVER granted, never asked.
	-- Watchers are told WHICH wheel it was so they see the same shell the opener does; the duplicate
	-- and the refund are deliberately left out, being nobody else's business.
	--
	-- ONE wheel for the batch, its best pull: a ten-open is one player decision, and throwing ten
	-- wheels onto every other screen in the server turns somebody else's spending spree into everyone
	-- else's problem. The opener still gets all ten -- those are theirs to watch.
	local best = bestOpen(opens)
	local headline = best.rewards[1]
	if headline then
		for _, other in Players:GetPlayers() do
			if other ~= player then
				Network:FireClient("WheelReveal", other, headline, player, { crate = crateId })
			end
		end
	end

	Analytics.funnel(player, "Crate", "RewardShown", { crateId = crateId, rarity = headline and headline.id })
	Import("ChatAnnounce").unboxed(player, best.rewards, crateId)
	QuestService.AddProgress(player, "crates", #opens)
	return true, nil, { crateId = crateId, opens = opens }
end

function InventoryService:Init()
	Network.getRemoteEvent("CrateOpenRequest")
	Network.getRemoteEvent("ItemUseRequest")
	Network.getRemoteEvent("ItemGiftRequest")
	Network.getRemoteEvent("InventoryResult")
	-- Also created by AdminCommands for /wheel. Declared here too so a crate open never depends on the
	-- admin module having loaded first.
	Network.getRemoteEvent("WheelReveal")
end

function InventoryService:Start()
	local openLimit = RateLimit.New(OPEN_RATE)
	local useLimit = RateLimit.New(USE_RATE)
	local giftLimit = RateLimit.New(GIFT_RATE)

	Network.OnServerEvent("CrateOpenRequest"):Connect(function(player, crateId, qty)
		if type(crateId) ~= "string" or not openLimit:CheckRate(player) then
			return
		end
		local ok, reasonOrNil, extra = self:OpenCrate(player, crateId, if type(qty) == "number" then qty else 1)
		if ok then
			reply(player, "open", true, nil, extra)
		else
			reply(player, "open", false, reasonOrNil)
		end
	end)

	Network.OnServerEvent("ItemUseRequest"):Connect(function(player, itemId)
		if type(itemId) ~= "string" or not useLimit:CheckRate(player) then
			return
		end
		local ok, why, got = self:UseItem(player, itemId)
		local extra = if type(got) == "table" then table.clone(got) else {}
		extra.itemId = itemId
		reply(player, "use", ok, why, extra)
	end)

	Network.OnServerEvent("ItemGiftRequest"):Connect(function(player, itemId, targetUserId)
		if type(itemId) ~= "string" or type(targetUserId) ~= "number" or not giftLimit:CheckRate(player) then
			return
		end
		local target = Players:GetPlayerByUserId(targetUserId)
		if not target then
			return reply(player, "gift", false, "player-left")
		end
		local ok, why = self:GiftItem(player, target, itemId)
		reply(player, "gift", ok, why, { itemId = itemId, to = target.DisplayName })
		if ok then
			-- The recipient is told by name: an item appearing in the backpack with no sender reads as
			-- a bug, and the thank-you is half the reason to gift.
			reply(target, "gifted", true, nil, { itemId = itemId, from = player.DisplayName })
			Import("ChatAnnounce").gifted(player, target, "Items", itemId, 1)
		end
	end)
end

return InventoryService
