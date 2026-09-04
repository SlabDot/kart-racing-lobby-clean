--@title: KartShopService
--[[@description:
	Server side of the Kart showcase. Buy a locked kart (deduct Coins → grant kart) and buy/equip
	skins. A PAINT is held per kart, the same as one out of a crate or a quest; a MODEL skin is held
	globally and equipped per kart. Both can also be dropped from crates (InventoryService calls
	GrantSkin). Kart equip itself stays on the existing KartEquipRequest (KartService).

	Remotes:
		KartBuyRequest            (C->S) kartId
		KartSkinBuyRequest        (C->S) kartId, skinId    (paint; deduct Coins → unlock on that kart)
		KartModelSkinBuyRequest   (C->S) kartId, skinId    (model swap; needs the kart owned)
		KartSkinEquipRequest      (C->S) kartId, skinId   (paint recolour; "Default" = original)
		KartModelSkinEquipRequest (C->S) kartId, skinId   (model swap; "Default" = the kart's own model)
		KartShopResult            (S->C) action, ok, id, reason
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local RateLimit = require(Shared.RateLimit)
local Zones = require(Shared.Zones)
local KartConfigs = require(Shared.Kart.Config.KartConfigs)
local KartShopConfig = require(Config.KartShopConfig)
local KartSkinConfig = require(Config.KartSkinConfig)
local ShopConfig = require(Config.ShopConfig)
local AnalyticsConfig = require(Config.AnalyticsConfig)
local CatalogKinds = require(Config.CatalogKinds)
local Import = require(script:FindFirstAncestor("Services").Import)
local DataService = Import("DataService")
local Analytics = Import("Analytics")

-- Both funnels move together on a garage purchase: Purchase measures the money, Garage measures
-- the customisation flow that led to it.
local function logPurchase(player: Player, kind: string, id: string, price: number, transaction: string)
	Analytics.funnel(player, "Purchase", "PromptShown", {
		currency = AnalyticsConfig.CURRENCY_SOFT,
		itemKind = kind,
		itemId = id,
	})
	Analytics.funnel(player, "Garage", "PurchasePrompted", { skinId = id, currency = AnalyticsConfig.CURRENCY_SOFT })
	Analytics.spentVolts(player, price, transaction, id)
	Analytics.funnel(player, "Purchase", "PaymentFinished")
	Analytics.funnel(player, "Purchase", "ItemGranted")
	Analytics.reward(player, kind, id, AnalyticsConfig.RewardSource.Purchase)
end

local KartShopService = {}

-- Per second. Equipping is browsing (a player really does flick through skins); buying moves money.
local BUY_RATE = 3
local EQUIP_RATE = 8

-- Paint and model skins are only read at SPAWN, so equipping while already sitting in a kart (the
-- garage is reachable from training, where you keep your kart) changed the profile and nothing else
-- -- the skin appeared to do nothing until the next spawn. Rebuild the live kart instead.
-- Never in a match: respawning there is a free reposition, and the garage isn't reachable from one.
local function refreshLiveKart(player: Player)
	if player:GetAttribute(Zones.ATTR) == Zones.Zone.Match then
		return
	end
	-- Lazy: KartService owns the kart lifecycle and loads after the economy services.
	local KartService = require(ServerScriptService.Services.KartService.Main)
	if not KartService:GetKartModel(player) then
		-- On foot in the lobby this is the normal case (the equip just persists), but a training player
		-- with no live kart means the skin visibly did nothing and no one would know why.
		if player:GetAttribute(Zones.ATTR) == Zones.Zone.Training then
			warn(`[KartShopService] {player.Name} equipped a skin in training with no live kart to rebuild`)
		end
		return
	end
	-- A training player is standing in the training area, but a plain respawn claims a LOBBY pad --
	-- that teleported them out of training on every skin equip. Training rebuilds under the kart.
	if Import("TrainingService").respawnInPlace(player) then
		return
	end
	KartService.RespawnKart(player)
end

-- A skin is equipped per kart, so equipping one for a kart you aren't currently on only ever meant
-- "wear this next time you pick Kart7" -- the rebuild below resolved the still-equipped kart and the
-- press looked like it did nothing. Equipping a skin equips its kart.
local function equipKart(player: Player, kartId: string)
	if DataService:Get(player, "EquippedKart") ~= kartId then
		DataService:Set(player, "EquippedKart", kartId)
	end
end

-- Clear a revoked skin out of a per-kart equip map. The SPAWN path reads these maps without asking
-- whether the skin is still owned (Lifecycle/Spawn), so a take-back that only touched the owned list
-- would keep dressing the kart in the skin it just removed.
local function unwear(player: Player, field: string, skinId: string)
	DataService:Update(player, field, function(map)
		if type(map) ~= "table" then
			return map
		end
		local copy = table.clone(map)
		for kartId, worn in map do
			if worn == skinId then
				copy[kartId] = nil
			end
		end
		return copy
	end)
end

-- Starters every profile owns for free (matches DataTemplate). Existing profiles that predate these
-- defaults kept an empty OwnedKarts (ProfileService only backfills MISSING keys, not an existing []),
-- which left an owned kart rendering as a locked shadow — grantStarterKarts repairs them on load.
local STARTER_KARTS = { "Kart5", "Default" }
local DEFAULT_EQUIPPED = "Kart5"

local function reply(player: Player, action: string, ok: boolean, id: string, reason: string?)
	Network:FireClient("KartShopResult", player, action, ok, id, reason or "")
end

local function grantStarterKarts(player: Player)
	if not DataService:GetProfile(player) then
		return
	end
	local owned = DataService:Get(player, "OwnedKarts")
	local list = if type(owned) == "table" then table.clone(owned) else {}
	local added = false
	for _, id in STARTER_KARTS do
		if not table.find(list, id) then
			table.insert(list, id)
			added = true
		end
	end
	if added then
		DataService:Set(player, "OwnedKarts", list)
	end
	local equipped = DataService:Get(player, "EquippedKart")
	if type(equipped) ~= "string" or #equipped == 0 then
		DataService:Set(player, "EquippedKart", DEFAULT_EQUIPPED)
	end
end

-- Testing crutch (mirrors AbilityService's AbilityDevMode): while KartDevMode is on, top up every
-- ownership set with the whole catalog so each kart, paint and model skin is equippable without
-- buying or waiting on a crate drop. Only adds ids, never strips purchases; flip off
-- workspace.KartDevMode to stop granting.
local function grantAllForTesting(player: Player)
	if workspace:GetAttribute("KartDevMode") ~= true then
		return
	end
	-- ADMINS ONLY: the flag is server-wide (/unlock flips it), and these Sets are permanent — without
	-- this check every player who joined that server kept the whole paid catalogue forever.
	if not Import("AdminAuth").isAdmin(player) then
		return
	end
	if not DataService:GetProfile(player) then
		return
	end

	local function topUp(field: string, ids: { string })
		local owned = DataService:Get(player, field)
		local list = if type(owned) == "table" then table.clone(owned) else {}
		local added = false
		for _, id in ids do
			if not table.find(list, id) then
				table.insert(list, id)
				added = true
			end
		end
		if added then
			DataService:Set(player, field, list)
		end
	end

	-- Only karts that actually have a model. The stat presets are already off the roster
	-- (KartConfigs.PRESET_IDS), so this now catches the other case: a roster kart whose template is
	-- missing. Where the place ships no KartTemplates at all (lobby-only), we can't tell, so grant
	-- everything rather than nothing.
	local templates = ReplicatedStorage:FindFirstChild("KartTemplates")
	local kartIds: { string } = {}
	for _, id in KartConfigs.allKartIds() do
		-- Special karts (Tank/Skate) stay out unless this player is one of their owners: they are
		-- the kart-side twin of an AdminOnly skin, and dev mode must not hand them out.
		if KartShopConfig.isSpecialKart(id) and not KartShopConfig.isInnateKart(id, player.UserId) then
			continue
		end
		if not templates or KartSkinConfig.findTemplate(templates, id) then
			table.insert(kartIds, id)
		end
	end
	topUp("OwnedKarts", kartIds)

	local paints: { string } = {}
	for _, skin in KartShopConfig.Skins do
		table.insert(paints, skin.Id)
	end
	topUp("OwnedKartSkins", paints)

	local modelSkins: { string } = {}
	for _, list in KartSkinConfig.Skins do
		for _, skin in list do
			if KartSkinConfig.isInnate(skin, player.UserId) then
				table.insert(modelSkins, skin.Id)
			end
		end
	end
	topUp("OwnedKartModelSkins", modelSkins)
end

-- A dev starts every session owning their own kart, dev mode or not — "sunder has his car from the
-- start" is the rule, and re-granting on load means a profile wipe can't quietly take it away.
-- Deliberately not part of grantAllForTesting: that one is gated on KartDevMode and switching it off
-- for a live build must not strip a personal kart.
local function grantPersonalSkins(player: Player)
	if not DataService:GetProfile(player) then
		return
	end
	for _, skinId in KartSkinConfig.innateSkinIds(player.UserId) do
		KartShopService.GrantModelSkin(player, skinId, AnalyticsConfig.RewardSource.Innate)
	end
end

-- The skins a gamepass carries. Spawned: HasGamepass falls through to a blocking MarketplaceService
-- call for a profile that hasn't recorded the pass yet, and nothing about joining should wait on it.
local function grantGamepassSkins(player: Player)
	if not DataService:GetProfile(player) then
		return
	end
	task.spawn(function()
		local Monetization = Import("MonetizationService")
		for _, entry in KartSkinConfig.gamepassSkins() do
			if
				not KartShopService.ownsModelSkin(player, entry.Id)
				and Monetization:HasGamepass(player, entry.Gamepass)
			then
				KartShopService.GrantModelSkin(player, entry.Id, AnalyticsConfig.RewardSource.Purchase)
			end
		end
	end)
end

-- Kart-side twin of the above, for the SPECIAL karts (Tank/Skate). Same rule and same reasons: the
-- owners start every session with them, re-granted on load so a profile wipe can't take one away,
-- and deliberately outside grantAllForTesting so turning dev mode off for a live build doesn't
-- strip them.
local function grantPersonalKarts(player: Player)
	if not DataService:GetProfile(player) then
		return
	end
	for _, kartId in KartShopConfig.innateKartIds(player.UserId) do
		KartShopService.GrantKart(player, kartId, AnalyticsConfig.RewardSource.Innate)
	end
end

function KartShopService.ownsKart(player: Player, kartId: string): boolean
	local owned = DataService:Get(player, "OwnedKarts")
	if type(owned) == "table" then
		for _, id in owned do
			if id == kartId then
				return true
			end
		end
	end
	return false
end

-- A paint is held one of two ways, and the entry format is the difference: "<kartId>:<skinId>" is that
-- kart alone — what every door that sells or pays out a paint now writes — while a BARE id is the whole
-- garage, kept for the Robux catalogue and for profiles from before the buy was scoped.
--
-- The two questions callers ask are different, so the argument picks one. Omit `kartId` for "do they own
-- this outright?", which is what the Robux door wants — holding it on one kart must not block buying it
-- everywhere. Pass one for "is it theirs HERE?": the equip door, and the per-kart buy.
function KartShopService.ownsSkin(player: Player, skinId: string, kartId: string?): boolean
	local owned = DataService:Get(player, "OwnedKartSkins")
	if type(owned) ~= "table" then
		return false
	end
	local scoped = if kartId then `{kartId}:{skinId}` else nil
	for _, k in owned do
		if k == skinId or (scoped and k == scoped) then
			return true
		end
	end
	return false
end

-- The karts a per-kart unlock may land on. OwnedKarts is NOT a list of karts you can drive: every
-- profile also carries the stat preset `Default` (the spawn backup, which answers to the display name
-- "Standard"), and staff carry the admin shells (Tank, Skate) nobody else will ever drive. Narrowing
-- to the catalogue roster is what stops a wheel announcing a spray "for Standard".
function KartShopService.ownedDrivableKarts(player: Player): { string }
	local owned = DataService:Get(player, "OwnedKarts")
	if type(owned) ~= "table" then
		return {}
	end
	local roster: { [string]: boolean } = {}
	for _, id in CatalogKinds.Kinds.Karts.ids() do
		roster[id] = true
	end
	local out: { string } = {}
	for _, id in owned do
		if type(id) == "string" and roster[id] then
			table.insert(out, id)
		end
	end
	return out
end

-- How much likelier a crate spray is to land on the kart you are DRIVING than on any other one you
-- own. 3 makes the equipped kart the odds-on outcome in a small garage without ever being certain, so
-- a collection still spreads instead of piling onto whatever is parked under you.
local SPRAY_EQUIPPED_WEIGHT = 3

-- Karts the player owns that do NOT wear this spray yet. Empty means there is nowhere left to put it,
-- which is what makes a spare of it dead (Grants converts one rather than minting it). Tell that apart
-- from owning no kart at all with `ownedDrivableKarts`: a Paints grant with no kart is the OUTRIGHT
-- unlock, not a no-op.
function KartShopService.spraySpots(player: Player, skinId: string): { string }
	local out: { string } = {}
	for _, kartId in KartShopService.ownedDrivableKarts(player) do
		if not KartShopService.ownsSkin(player, skinId, kartId) then
			table.insert(out, kartId)
		end
	end
	return out
end

-- Which kart a crate-rolled spray unlocks for. Only karts they OWN are candidates: a paint for a kart
-- you cannot drive is a pull with nothing to show for it.
--
-- DELIBERATELY BLIND to what is already painted, and the WHEEL must keep calling it that way. A kart
-- that already has this spray keeps its full share of the roll, so a duplicate stays possible at the
-- same odds -- steering around painted karts would quietly make the wheel generous, delete the
-- duplicate refund it is supposed to pay, and hand over the whole spray catalogue in a fraction of the
-- pulls it is priced for.
--
-- `skinId` is the REDEEM path only: a token is already in the player's hands and unlocking is the one
-- thing it does, so rolling it onto a kart that is already painted is a USE that does nothing. Passing
-- it narrows the roll to `spraySpots`, and nil then means NO SPOT LEFT -- never fall through to a
-- nil-kart grant on it, that one unlocks the spray outright.
function KartShopService.rollSprayKart(player: Player, skinId: string?): string?
	local candidates = if skinId
		then KartShopService.spraySpots(player, skinId)
		else KartShopService.ownedDrivableKarts(player)
	if #candidates == 0 then
		return nil
	end
	local equipped = DataService:Get(player, "EquippedKart")
	local total = 0
	for _, id in candidates do
		total += if id == equipped then SPRAY_EQUIPPED_WEIGHT else 1
	end
	local roll = math.random() * total
	for _, id in candidates do
		roll -= if id == equipped then SPRAY_EQUIPPED_WEIGHT else 1
		if roll <= 0 then
			return id
		end
	end
	return candidates[#candidates]
end

-- Grant a skin. `source` is an AnalyticsConfig.RewardSource -- a free unlock is still economy inflow.
-- Returns true if it was newly granted.
--
-- `kartId` scopes it to ONE kart (`"<kartId>:<skinId>"`), which is what a crate, a quest ladder and the
-- hourly card pay out; omit it for the outright unlock the Robux catalogue and admin grants hand over.
-- Already holding it globally makes a scoped grant a duplicate -- ownsSkin answers that -- so an outright
-- unlock can never be undone by rolling one.
function KartShopService.GrantSkin(player: Player, skinId: string, source: string?, kartId: string?): boolean
	if not KartShopConfig.skinById(skinId) then
		return false
	end
	if KartShopService.ownsSkin(player, skinId, kartId) then
		return false
	end
	local entry = if kartId then `{kartId}:{skinId}` else skinId
	DataService:Update(player, "OwnedKartSkins", function(list)
		list = if type(list) == "table" then table.clone(list) else {}
		table.insert(list, entry)
		return list
	end)
	Analytics.reward(player, AnalyticsConfig.RewardKind.KartSkin, skinId, source or AnalyticsConfig.RewardSource.Crate)
	return true
end

-- Take a paint back (the admin gift panel). False means they didn't have it.
function KartShopService.RevokeSkin(player: Player, skinId: string): boolean
	local kept, removed = CatalogKinds.listWithout(DataService:Get(player, "OwnedKartSkins"), "Paints", skinId)
	if not removed then
		return false
	end
	DataService:Set(player, "OwnedKartSkins", kept)
	Analytics.resource(player, AnalyticsConfig.RewardKind.KartSkin, skinId, -1, AnalyticsConfig.RewardSource.Admin)
	unwear(player, "EquippedKartSkins", skinId)
	refreshLiveKart(player)
	return true
end

-- Grant a kart outright, for the paths that don't spend Volts (a Robux product, a bundle, an admin
-- grant). True if it was newly granted.
function KartShopService.GrantKart(player: Player, kartId: string, source: string?): boolean
	if not KartConfigs.exists(kartId) then
		return false
	end
	if KartShopService.ownsKart(player, kartId) then
		return false
	end
	DataService:Update(player, "OwnedKarts", function(list)
		list = if type(list) == "table" then table.clone(list) else {}
		table.insert(list, kartId)
		return list
	end)
	Analytics.reward(player, AnalyticsConfig.RewardKind.Kart, kartId, source or AnalyticsConfig.RewardSource.Purchase)
	return true
end

-- Take a kart back (the admin gift panel). EquippedKart pointing at a kart they no longer own spawns
-- nothing at all, so this re-seats them on one they do -- the stat preset "Default" is not a kart you
-- can be put in, which is why the fallback matches on the numbered ones.
function KartShopService.RevokeKart(player: Player, kartId: string): boolean
	local kept, removed = CatalogKinds.listWithout(DataService:Get(player, "OwnedKarts"), "Karts", kartId)
	if not removed then
		return false
	end
	DataService:Set(player, "OwnedKarts", kept)
	Analytics.resource(player, AnalyticsConfig.RewardKind.Kart, kartId, -1, AnalyticsConfig.RewardSource.Admin)
	if DataService:Get(player, "EquippedKart") == kartId then
		local fallback = DEFAULT_EQUIPPED
		for _, id in kept do
			if type(id) == "string" and id:match("^Kart%d+$") then
				fallback = id
				break
			end
		end
		equipKart(player, fallback)
		refreshLiveKart(player)
	end
	return true
end

local function buyKart(player: Player, kartId: string)
	if not DataService:GetProfile(player) then
		return reply(player, "buyKart", false, kartId, "no-profile")
	end
	if not KartConfigs.exists(kartId) then
		return reply(player, "buyKart", false, kartId, "unknown")
	end
	-- Owning it is not a refusal: the second one is bought as a spare TOKEN to gift or trade, the same
	-- deal every duplicate gets (AbilityService.BuyWithVolts). A kart held on ADMIN LOAN (/forcekart, a
	-- vehicle swap) is in the owned list without having been bought, so that one still buys the kart.
	local loaned = Import("AdminLoan").holds(player, "OwnedKarts", kartId)
	local spare = KartShopService.ownsKart(player, kartId) and not loaned
	local price = KartShopConfig.priceOf(kartId)
	if not price then
		return reply(player, "buyKart", false, kartId, "not-for-sale")
	end
	local coins = tonumber(DataService:Get(player, "Coins")) or 0
	if coins < price then
		return reply(player, "buyKart", false, kartId, "not-enough")
	end
	-- Lazy: the stock shelf is a sibling economy service, and only this branch needs it.
	if not Import("KartStockService").canBuy(kartId) then
		return reply(player, "buyKart", false, kartId, "not-on-shelf")
	end
	DataService:Increment(player, "Coins", -price)
	if spare then
		-- The mint is what they paid for, so a full backpack is a refund rather than a lost purchase.
		if not Import("InventoryService"):AddToken(player, "Karts", kartId, AnalyticsConfig.RewardSource.Purchase) then
			DataService:Increment(player, "Coins", price)
			return reply(player, "buyKart", false, kartId, "inventory-full")
		end
		logPurchase(player, AnalyticsConfig.RewardKind.Kart, kartId, price, AnalyticsConfig.Transaction.KartPurchase)
		return reply(player, "buyKart", true, kartId, "token")
	end
	-- Paid for: the loan settles into real ownership rather than a second row in the same list, so the
	-- event's own revoke leaves it alone when it ends.
	if loaned then
		Import("AdminLoan").settle(player, "OwnedKarts", kartId)
	else
		DataService:Update(player, "OwnedKarts", function(list)
			list = if type(list) == "table" then table.clone(list) else {}
			table.insert(list, kartId)
			return list
		end)
	end
	logPurchase(player, AnalyticsConfig.RewardKind.Kart, kartId, price, AnalyticsConfig.Transaction.KartPurchase)
	-- Those writes can yield, and a player who leaves inside that window never receives the kart.
	if not DataService:GetProfile(player) then
		return
	end
	reply(player, "buyKart", true, kartId)
end

-- Buy a paint skin with Coins, ON ONE KART -- the kart the garage was showing when the button was
-- pressed. Every other way in (crate roll, quest ladder, hourly card) already unlocks a paint for a
-- single kart, and a Volts buy that unlocked it for the whole garage at the same tier price made the
-- other three the expensive route. Owning that kart is NOT required, for the reason buyModelSkin gives.
local function buySkin(player: Player, kartId: string, skinId: string)
	if not DataService:GetProfile(player) then
		return reply(player, "buySkin", false, skinId, "no-profile")
	end
	local skin = KartShopConfig.skinById(skinId)
	if not skin then
		return reply(player, "buySkin", false, skinId, "unknown")
	end
	-- The catalogue roster, not KartConfigs: the stat preset "Default" and the admin shells answer to
	-- KartConfigs.exists, and scoping a paint to one of those writes an entry nothing can ever wear.
	if not table.find(CatalogKinds.Kinds.Karts.ids(), kartId) then
		return reply(player, "buySkin", false, skinId, "unknown-kart")
	end
	-- Already wearing it on THIS kart buys a spare token instead; see buyKart.
	local spare = KartShopService.ownsSkin(player, skinId, kartId)
	-- PRICED means sellable, which is the same rule the Robux door enforces (Catalog.canBuy). Without
	-- it `coins < 0` is never true, so a crate-only skin — and any id with no PriceConfig row, since
	-- the default is 0 — could be claimed for nothing by firing the remote straight at the server.
	local price = skin.Price or 0
	if price <= 0 then
		return reply(player, "buySkin", false, skinId, "not-for-sale")
	end
	-- BUNDLE CONTENT IS NOT FOR VOLTS. Sprays are priced by TIER (PriceConfig.VoltsByRarity stamps every
	-- one of them), so a spray that only exists inside a Robux bundle still carries a number -- and this
	-- is the only thing standing between that number and a 100-Volt copy of the Slime bundle's spray.
	-- The garage already says "Buy Bundle" over these; the remote is what had to agree.
	local pass = ShopConfig.passGranting("Paints", skinId)
	if pass then
		return reply(player, "buySkin", false, skinId, "not-for-sale")
	end
	-- THE SHELF IS THE OFFER. A spray is sold for Volts only while the hourly shelf is carrying it; off
	-- it the ways in are a Wheel, a quest or a bundle. The garage's button has always said so (it reads
	-- the same shelf and shows "Buy Wheel" when there is no offer) -- this is the server agreeing, and
	-- without it the remote sold every spray in the game at its tier price, all hour, every hour.
	local offer = Import("HourlyShopService").offerFor(player, "Paints", skinId)
	if not offer then
		return reply(player, "buySkin", false, skinId, "not-on-shelf")
	end
	-- What the CARD said, not what the tier table says. They agree today; if they ever stop, the number
	-- the player was shown is the number they pay.
	price = tonumber(offer.volts) or 0
	if price <= 0 then
		return reply(player, "buySkin", false, skinId, "not-for-sale")
	end
	local coins = tonumber(DataService:Get(player, "Coins")) or 0
	if coins < price then
		return reply(player, "buySkin", false, skinId, "not-enough")
	end
	DataService:Increment(player, "Coins", -price)
	if spare then
		if not Import("InventoryService"):AddToken(player, "Paints", skinId, AnalyticsConfig.RewardSource.Purchase) then
			DataService:Increment(player, "Coins", price)
			return reply(player, "buySkin", false, skinId, "inventory-full")
		end
		logPurchase(player, AnalyticsConfig.RewardKind.KartSkin, skinId, price, AnalyticsConfig.Transaction.SkinPurchase)
		return reply(player, "buySkin", true, skinId, "token")
	end
	DataService:Update(player, "OwnedKartSkins", function(list)
		list = if type(list) == "table" then table.clone(list) else {}
		table.insert(list, `{kartId}:{skinId}`)
		return list
	end)
	logPurchase(player, AnalyticsConfig.RewardKind.KartSkin, skinId, price, AnalyticsConfig.Transaction.SkinPurchase)
	reply(player, "buySkin", true, skinId)
end

local function equipSkin(player: Player, kartId: string, skinId: string)
	if not DataService:GetProfile(player) then
		return reply(player, "equipSkin", false, skinId, "no-profile")
	end
	if not KartShopService.ownsKart(player, kartId) then
		return reply(player, "equipSkin", false, skinId, "need-kart")
	end
	local restore = skinId == "Default" or skinId == ""
	-- Scoped to THIS kart: a paint won for one kart cannot be worn on another.
	if not restore and not KartShopService.ownsSkin(player, skinId, kartId) then
		return reply(player, "equipSkin", false, skinId, "not-owned")
	end
	DataService:Update(player, "EquippedKartSkins", function(map)
		map = if type(map) == "table" then table.clone(map) else {}
		map[kartId] = if restore then nil else skinId
		return map
	end)
	Analytics.funnel(player, "Garage", "Equipped", { kartId = kartId, skinId = skinId })
	equipKart(player, kartId)
	refreshLiveKart(player)
	reply(player, "equipSkin", true, if restore then "Default" else skinId)
end

-- MODEL skins (full model swap) — mirror the paint flow: owned globally, equipped per kart.
-- Pure profile membership, deliberately with no Owners check on top: a personal skin won off its
-- dev in a 1v1 is owned by the winner as fully as any crate drop, and an allowlist here would let
-- them win it and never wear it. Personal skins are instead gated where they ENTER the profile
-- (GrantModelSkin), which is the one place that can tell a duel prize from a crate roll.
function KartShopService.ownsModelSkin(player: Player, skinId: string): boolean
	local owned = DataService:Get(player, "OwnedKartModelSkins")
	if type(owned) == "table" then
		for _, k in owned do
			if k == skinId then
				return true
			end
		end
	end
	return false
end

-- The one `source` that may put a PERSONAL skin into a stranger's profile: won off its dev in a 1v1.
KartShopService.DUEL_SOURCE = AnalyticsConfig.RewardSource.Duel

-- Grant a model skin into the global set. For crate drops / premium unlocks. True if newly granted.
function KartShopService.GrantModelSkin(player: Player, skinId: string, source: string?): boolean
	local skin = KartSkinConfig.findSkin(skinId)
	if not skin then
		return false
	end
	-- DataService:Update is a silent no-op without a profile, so returning true here would report a
	-- grant that never landed — and the duel path announces a prize off the back of that `true`.
	if not DataService:GetProfile(player) then
		return false
	end
	-- Every other caller (crate roll, product, gamepass, dev top-up) is generic and would happily
	-- hand out a dev's kart, so the refusal lives here rather than in each of them. Only two things
	-- get past it: the owner themselves, a duel prize, and an admin deliberately handing one over.
	if KartSkinConfig.isPersonal(skin)
		and not KartSkinConfig.isInnate(skin, player.UserId)
		and source ~= KartShopService.DUEL_SOURCE
		and source ~= AnalyticsConfig.RewardSource.Admin then
		return false
	end
	if KartShopService.ownsModelSkin(player, skinId) then
		return false
	end
	DataService:Update(player, "OwnedKartModelSkins", function(list)
		list = if type(list) == "table" then table.clone(list) else {}
		table.insert(list, skinId)
		return list
	end)
	Analytics.reward(player, AnalyticsConfig.RewardKind.KartModelSkin, skinId, source or AnalyticsConfig.RewardSource.Crate)
	-- A first copy is WORN, as an ability skin's is: a look you never see is no prize. Only on a kart
	-- they already own -- there is nothing to put it on otherwise -- and later copies are tokens that
	-- never reach here.
	local _, kartId = KartSkinConfig.findSkin(skinId)
	if kartId and KartShopService.ownsKart(player, kartId) then
		DataService:Update(player, "EquippedKartModelSkins", function(map)
			map = if type(map) == "table" then table.clone(map) else {}
			map[kartId] = skinId
			return map
		end)
		refreshLiveKart(player)
	end
	return true
end

-- Take a model skin back (the admin gift panel). False means they didn't have it.
function KartShopService.RevokeModelSkin(player: Player, skinId: string): boolean
	local kept, removed = CatalogKinds.listWithout(DataService:Get(player, "OwnedKartModelSkins"), "ModelSkins", skinId)
	if not removed then
		return false
	end
	DataService:Set(player, "OwnedKartModelSkins", kept)
	Analytics.resource(player, AnalyticsConfig.RewardKind.KartModelSkin, skinId, -1, AnalyticsConfig.RewardSource.Admin)
	unwear(player, "EquippedKartModelSkins", skinId)
	refreshLiveKart(player)
	return true
end

-- Buy a MODEL skin with Coins. Model skins are offered per-kart (their id belongs to one kart in the
-- config), but owning that kart is NOT required to buy one: the look is bought once and worn whenever
-- the kart lands, and refusing the sale only turned "I'll take that for the kart I'm saving for" into
-- a dead button. Equipping still needs the kart — there is nothing to put it on.
local function buyModelSkin(player: Player, kartId: string, skinId: string)
	if not DataService:GetProfile(player) then
		return reply(player, "buyModelSkin", false, skinId, "no-profile")
	end
	local skin = KartSkinConfig.skinById(kartId, skinId)
	if not skin then
		return reply(player, "buyModelSkin", false, skinId, "unknown")
	end
	-- "unknown", not "not-for-sale": a personal skin shouldn't confirm it exists to anyone else, and
	-- it has no price to its owner either — the only way one changes hands is a duel.
	if KartSkinConfig.isPersonal(skin) then
		return reply(player, "buyModelSkin", false, skinId, "unknown")
	end
	local spare = KartShopService.ownsModelSkin(player, skinId) -- a second copy is a token; see buyKart
	local price = skin.Price or 0
	if price <= 0 then
		return reply(player, "buyModelSkin", false, skinId, "not-for-sale") -- see buySkin
	end
	local coins = tonumber(DataService:Get(player, "Coins")) or 0
	if coins < price then
		return reply(player, "buyModelSkin", false, skinId, "not-enough")
	end
	DataService:Increment(player, "Coins", -price)
	if spare then
		if not Import("InventoryService"):AddToken(player, "ModelSkins", skinId, AnalyticsConfig.RewardSource.Purchase) then
			DataService:Increment(player, "Coins", price)
			return reply(player, "buyModelSkin", false, skinId, "inventory-full")
		end
		logPurchase(player, AnalyticsConfig.RewardKind.KartModelSkin, skinId, price, AnalyticsConfig.Transaction.SkinPurchase)
		return reply(player, "buyModelSkin", true, skinId, "token")
	end
	if not KartShopService.GrantModelSkin(player, skinId, AnalyticsConfig.RewardSource.Purchase) then
		DataService:Increment(player, "Coins", price)
		return reply(player, "buyModelSkin", false, skinId, "refused")
	end
	logPurchase(player, AnalyticsConfig.RewardKind.KartModelSkin, skinId, price, AnalyticsConfig.Transaction.SkinPurchase)
	reply(player, "buyModelSkin", true, skinId)
end

local function equipModelSkin(player: Player, kartId: string, skinId: string)
	if not DataService:GetProfile(player) then
		return reply(player, "equipModelSkin", false, skinId, "no-profile")
	end
	if not KartShopService.ownsKart(player, kartId) then
		return reply(player, "equipModelSkin", false, skinId, "need-kart")
	end
	local restore = skinId == "Default" or skinId == ""
	-- The skin must exist AND belong to this kart (its id is offered under kartId in the config).
	if not restore and not KartSkinConfig.skinById(kartId, skinId) then
		return reply(player, "equipModelSkin", false, skinId, "unknown")
	end
	if not restore and not KartShopService.ownsModelSkin(player, skinId) then
		return reply(player, "equipModelSkin", false, skinId, "not-owned")
	end
	DataService:Update(player, "EquippedKartModelSkins", function(map)
		map = if type(map) == "table" then table.clone(map) else {}
		map[kartId] = if restore then nil else skinId
		return map
	end)
	Analytics.funnel(player, "Garage", "Equipped", { kartId = kartId, skinId = skinId })
	equipKart(player, kartId)
	refreshLiveKart(player)
	reply(player, "equipModelSkin", true, if restore then "Default" else skinId)
end

function KartShopService:Init()
	Network.getRemoteEvent("KartBuyRequest")
	Network.getRemoteEvent("KartSkinBuyRequest")
	Network.getRemoteEvent("KartModelSkinBuyRequest")
	Network.getRemoteEvent("KartSkinEquipRequest")
	Network.getRemoteEvent("KartModelSkinEquipRequest")
	Network.getRemoteEvent("KartShopResult")
	-- OFF: real ownership gating, which is what makes the kart shelf (KartStockService) mean anything --
	-- granting every kart on join leaves nothing to buy and no stock to run out. /unlock turns it back
	-- on for a session when the whole roster needs trying, /lock turns it off again.
	if workspace:GetAttribute("KartDevMode") == nil then
		workspace:SetAttribute("KartDevMode", false)
	end
end

function KartShopService:Start()
	DataService.ProfileLoaded:Connect(function(player)
		grantStarterKarts(player)
		grantPersonalKarts(player)
		grantPersonalSkins(player)
		grantGamepassSkins(player)
		grantAllForTesting(player)
	end)
	-- Catch-up: profiles that finished loading before this service started.
	for _, player in game:GetService("Players"):GetPlayers() do
		grantStarterKarts(player)
		grantPersonalKarts(player)
		grantPersonalSkins(player)
		grantGamepassSkins(player)
		grantAllForTesting(player)
	end

	local buyLimit = RateLimit.New(BUY_RATE)
	local equipLimit = RateLimit.New(EQUIP_RATE)

	Network.OnServerEvent("KartBuyRequest"):Connect(function(player, kartId)
		if type(kartId) == "string" and buyLimit:CheckRate(player) then
			buyKart(player, kartId)
		end
	end)
	Network.OnServerEvent("KartSkinBuyRequest"):Connect(function(player, kartId, skinId)
		if type(kartId) == "string" and type(skinId) == "string" and buyLimit:CheckRate(player) then
			buySkin(player, kartId, skinId)
		end
	end)
	Network.OnServerEvent("KartModelSkinBuyRequest"):Connect(function(player, kartId, skinId)
		if type(kartId) == "string" and type(skinId) == "string" and buyLimit:CheckRate(player) then
			buyModelSkin(player, kartId, skinId)
		end
	end)
	Network.OnServerEvent("KartSkinEquipRequest"):Connect(function(player, kartId, skinId)
		if type(kartId) == "string" and type(skinId) == "string" and equipLimit:CheckRate(player) then
			equipSkin(player, kartId, skinId)
		end
	end)
	Network.OnServerEvent("KartModelSkinEquipRequest"):Connect(function(player, kartId, skinId)
		if type(kartId) == "string" and type(skinId) == "string" and equipLimit:CheckRate(player) then
			equipModelSkin(player, kartId, skinId)
		end
	end)
end

return KartShopService
