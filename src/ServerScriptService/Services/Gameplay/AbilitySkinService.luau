--@title: AbilitySkinService
--[[@description:
	Server side of the ability cosmetic skins (the garage's ability SKINS sub-tab). Buy a skin with
	Volts, grant one (crates / premium), and equip an owned skin onto an ability ("Default"/"" clears
	it). Owned GLOBALLY, equipped per ability. Writes EquippedAbilitySkins[abilityId]; the kart spawn
	stamps Skin_<abilityId> from it so ability VFX render the equipped variant. Mirrors KartShopService.

	BUYING does NOT require the ability under it; EQUIPPING does. A skin is bought once and worn on
	whatever you own now or later, so the shop can sell one for an ability still on the shelf -- what it
	must never do is put a look on an ability the player hasn't got.

	Remotes:
		AbilitySkinBuyRequest   (C->S) skinId              (Volts; the skin's own ability is not required)
		AbilitySkinEquipRequest (C->S) abilityId, skinId   ("Default"/"" restores the default look)
		AbilitySkinResult       (S->C) action, ok, id, reason
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Shared = ReplicatedStorage.Scripts
local Config = ReplicatedStorage.Config
local Network = require(Shared.Network)
local RateLimit = require(Shared.RateLimit)
local AbilityConfigs = require(Shared.Abilities)
local AbilitySkinConfig = require(Config.AbilitySkinConfig)
local AnalyticsConfig = require(Config.AnalyticsConfig)
local CatalogKinds = require(Config.CatalogKinds)
local PriceConfig = require(Config.PriceConfig)
local Import = require(script:FindFirstAncestor("Services").Import)
local DataService = Import("DataService")
local AdminAuth = Import("AdminAuth")
local Analytics = Import("Analytics")
local KartRegistry = require(game:GetService("ServerScriptService").Services.KartService.Registry)

local AbilitySkinService = {}

local function reply(player: Player, action: string, ok: boolean, id: string, reason: string?)
	Network:FireClient("AbilitySkinResult", player, action, ok, id, reason or "")
end

local function ownsAbility(player: Player, abilityId: string): boolean
	local owned = DataService:Get(player, "OwnedAbilities")
	if type(owned) == "table" then
		return table.find(owned, abilityId) ~= nil
	end
	return false
end

-- Owned GLOBALLY. Entries are either the bare skin id or the legacy "<AbilityId>:<SkinId>" format.
function AbilitySkinService.ownsAbilitySkin(player: Player, skinId: string): boolean
	local owned = DataService:Get(player, "OwnedAbilitySkins")
	if type(owned) == "table" then
		for _, k in owned do
			if k == skinId or (type(k) == "string" and k:match(":" .. skinId .. "$")) then
				return true
			end
		end
	end
	return false
end

-- Grant a skin into the global OwnedAbilitySkins set. Called on a crate drop / premium unlock.
-- `source` is an AnalyticsConfig.RewardSource. Returns true if it was newly granted.
function AbilitySkinService.GrantAbilitySkin(player: Player, skinId: string, source: string?): boolean
	local _, abilityId = AbilitySkinConfig.findSkin(skinId)
	if not abilityId then
		return false
	end
	if AbilitySkinService.ownsAbilitySkin(player, skinId) then
		return false
	end
	DataService:Update(player, "OwnedAbilitySkins", function(list)
		list = if type(list) == "table" then table.clone(list) else {}
		table.insert(list, skinId)
		return list
	end)
	Analytics.reward(player, AnalyticsConfig.RewardKind.AbilitySkin, skinId, source or AnalyticsConfig.RewardSource.Crate)
	-- A first copy is WORN straight away -- the wheel that pays out a look you never see is the whole
	-- reason this exists. Later copies arrive as tokens and never reach here.
	DataService:Update(player, "EquippedAbilitySkins", function(map)
		local copy = if type(map) == "table" then table.clone(map) else {}
		copy[abilityId] = skinId
		return copy
	end)
	return true
end

-- Take one back (the admin gift panel). The equip row goes with it: the spawn path dresses an ability
-- from EquippedAbilitySkins without re-checking ownership, so leaving it would keep the skin on.
function AbilitySkinService.RevokeAbilitySkin(player: Player, skinId: string): boolean
	local kept, removed = CatalogKinds.listWithout(DataService:Get(player, "OwnedAbilitySkins"), "AbilitySkins", skinId)
	if not removed then
		return false
	end
	DataService:Set(player, "OwnedAbilitySkins", kept)
	Analytics.resource(player, AnalyticsConfig.RewardKind.AbilitySkin, skinId, -1, AnalyticsConfig.RewardSource.Admin)
	DataService:Update(player, "EquippedAbilitySkins", function(map)
		if type(map) ~= "table" then
			return map
		end
		local copy = table.clone(map)
		for abilityId, worn in map do
			if worn == skinId then
				copy[abilityId] = nil
			end
		end
		return copy
	end)
	return true
end

-- Testing crutch (mirrors AbilityService's own top-up, same AbilityDevMode flag): without this
-- OwnedAbilitySkins never fills, so EVERY ability skin sits locked in the garage — the skins tab
-- refuses to sell them and nothing else grants them. Only adds ids, never strips purchases.
local function grantAllForTesting(player: Player)
	if workspace:GetAttribute("AbilityDevMode") ~= true then
		return
	end
	-- ADMINS ONLY: the flag is server-wide (/unlock flips it), and these Sets are permanent — without
	-- this check every player who joined that server kept every paid skin forever.
	if not AdminAuth.isAdmin(player) then
		return
	end
	if not DataService:GetProfile(player) then
		return
	end
	local owned = DataService:Get(player, "OwnedAbilitySkins")
	local list = if type(owned) == "table" then table.clone(owned) else {}
	local isAdmin = AdminAuth.isAdmin(player)
	local added = false
	for _, skins in AbilitySkinConfig.Skins do
		for _, skin in skins do
			if skin.AdminOnly and not isAdmin then
				continue -- admin-exclusive: never auto-granted to normal players
			end
			if not AbilitySkinService.ownsAbilitySkin(player, skin.Id) and not table.find(list, skin.Id) then
				table.insert(list, skin.Id)
				added = true
			end
		end
	end
	if added then
		DataService:Set(player, "OwnedAbilitySkins", list)
	end
end

-- The Volts door. Shaped after Catalog.canBuy / KartShopService.buySkin, which is the reference for
-- rule 2: PRICED means sellable. Gating on affordability alone would hand over every skin the config
-- prices at 0 -- the admin-only and crate-only ones -- because `volts < 0` is never true.
local function buyAbilitySkin(player: Player, skinId: string)
	if not DataService:GetProfile(player) then
		return reply(player, "buyAbilitySkin", false, skinId, "no-profile")
	end
	local skin, abilityId = AbilitySkinConfig.findSkin(skinId)
	if not (skin and abilityId) then
		return reply(player, "buyAbilitySkin", false, skinId, "unknown")
	end
	-- Not "not-for-sale": an admin skin shouldn't confirm what it is to whoever fires the remote.
	if skin.AdminOnly then
		return reply(player, "buyAbilitySkin", false, skinId, "unknown")
	end
	-- Owning it buys a spare TOKEN instead, to gift or trade (AbilityService.BuyWithVolts).
	local spare = AbilitySkinService.ownsAbilitySkin(player, skinId)
	local price = PriceConfig.voltsOr("AbilitySkins", skinId)
	if price <= 0 then
		return reply(player, "buyAbilitySkin", false, skinId, "not-for-sale")
	end
	local volts = tonumber(DataService:Get(player, "Coins")) or 0
	if volts < price then
		return reply(player, "buyAbilitySkin", false, skinId, "not-enough-volts")
	end
	DataService:Increment(player, "Coins", -price)
	if spare then
		-- The mint is what they paid for, so a full backpack is a refund rather than a lost purchase.
		if not Import("InventoryService"):AddToken(player, "AbilitySkins", skinId, AnalyticsConfig.RewardSource.Purchase) then
			DataService:Increment(player, "Coins", price)
			return reply(player, "buyAbilitySkin", false, skinId, "inventory-full")
		end
		Analytics.spentVolts(player, price, AnalyticsConfig.Transaction.SkinPurchase, skinId)
		return reply(player, "buyAbilitySkin", true, skinId, "token")
	end
	Analytics.spentVolts(player, price, AnalyticsConfig.Transaction.SkinPurchase, skinId)
	-- Through the grant rather than writing the list here, so a purchase and a crate drop land the
	-- skin exactly the same way -- including wearing the first copy.
	AbilitySkinService.GrantAbilitySkin(player, skinId, AnalyticsConfig.RewardSource.Purchase)
	reply(player, "buyAbilitySkin", true, skinId)
end

function AbilitySkinService.equipAbilitySkin(player: Player, abilityId: string, skinId: string)
	if not DataService:GetProfile(player) then
		return reply(player, "equipAbilitySkin", false, skinId, "no-profile")
	end
	if not AbilityConfigs.get(abilityId) then
		return reply(player, "equipAbilitySkin", false, skinId, "unknown-ability")
	end
	if not ownsAbility(player, abilityId) then
		return reply(player, "equipAbilitySkin", false, skinId, "need-ability")
	end
	local restore = skinId == "Default" or skinId == ""
	-- The skin must exist AND belong to this ability (its id is offered under abilityId in the config).
	local skin = if restore then nil else AbilitySkinConfig.skinById(abilityId, skinId)
	if not restore and not skin then
		return reply(player, "equipAbilitySkin", false, skinId, "unknown")
	end
	if skin and skin.AdminOnly and not AdminAuth.isAdmin(player) then
		return reply(player, "equipAbilitySkin", false, skinId, "admin-only")
	end
	if not restore and not AbilitySkinService.ownsAbilitySkin(player, skinId) then
		return reply(player, "equipAbilitySkin", false, skinId, "not-owned")
	end
	DataService:Update(player, "EquippedAbilitySkins", function(map)
		map = if type(map) == "table" then table.clone(map) else {}
		map[abilityId] = if restore then nil else skinId
		return map
	end)
	-- Spawn stamps Skin_<abilityId> once, so a kart that's ALREADY out (training / free roam) would keep
	-- casting the old look until it respawned. Re-stamp the live one.
	local inst = KartRegistry.instByUserId(player.UserId)
	if inst and inst.kartModel then
		inst.kartModel:SetAttribute("Skin_" .. abilityId, if restore then nil else skinId)
	end
	reply(player, "equipAbilitySkin", true, if restore then "Default" else skinId)
end

function AbilitySkinService:Init()
	Network.getRemoteEvent("AbilitySkinBuyRequest")
	Network.getRemoteEvent("AbilitySkinEquipRequest")
	Network.getRemoteEvent("AbilitySkinResult")
end

function AbilitySkinService:Start()
	DataService.ProfileLoaded:Connect(grantAllForTesting)
	-- Catch-up: profiles that finished loading before this service started.
	for _, player in game:GetService("Players"):GetPlayers() do
		grantAllForTesting(player)
	end

	-- Per second. Equipping writes to the profile, so this is the only economy remote that was
	-- unthrottled; 8 matches the ability loadout's own equip limit.
	local equipLimit = RateLimit.New(8)
	-- Tighter than equip: a buy spends currency, so it matches the kart shop's own BUY_RATE.
	local buyLimit = RateLimit.New(3)
	Network.OnServerEvent("AbilitySkinBuyRequest"):Connect(function(player, skinId)
		if type(skinId) == "string" and buyLimit:CheckRate(player) then
			buyAbilitySkin(player, skinId)
		end
	end)
	Network.OnServerEvent("AbilitySkinEquipRequest"):Connect(function(player, abilityId, skinId)
		if type(abilityId) == "string" and type(skinId) == "string" and equipLimit:CheckRate(player) then
			AbilitySkinService.equipAbilitySkin(player, abilityId, skinId)
		end
	end)
end

return AbilitySkinService
