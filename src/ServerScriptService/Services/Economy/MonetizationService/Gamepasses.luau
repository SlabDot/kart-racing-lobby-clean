--!strict

--@title: Gamepasses
--@author: wharkk
--@date: 04/22/26
--[[@description:
	Internal MonetizationService module: gamepass ownership lookups (profile
	cache + Roblox API fallback), purchase prompts, award dispatch, and the
	join-time SyncAll that catches passes owned on Roblox but not yet awarded.
	Do not require directly; MonetizationService:Init wires up its deps.
]]

local MarketplaceService = game:GetService("MarketplaceService")

type Entry = {
	Id: number,
	GiftProductId: number?,
	Replaces: string?,
}

local Gamepasses = {}

local data: any
local list: { [string]: Entry }
local awards: { [string]: (Player) -> () }
local nameById: { [string]: string }
local nameByGiftProductId: { [string]: string }
-- Old pass name -> the newer passes that stand in for it (ShopConfig `replaces`).
local standInsFor: { [string]: { [string]: boolean } } = {}
local awardLocks: { [string]: boolean } = {}
-- A gamepass receipt carries no price, so the Robux sink and the storefront both have to ask the
-- catalog. Cached per pass -- neither caller should pay for a web call every time -- and re-read on
-- the storefront's refresh tick so a dashboard reprice reaches a live server.
local priceById: { [number]: number } = {}

function Gamepasses.Init(dataService: any, gamepassList: { [string]: Entry }, gamepassAwards: { [string]: (Player) -> () })
	data = dataService
	list = gamepassList
	awards = gamepassAwards
	nameById = {}
	nameByGiftProductId = {}
	awardLocks = {}
	standInsFor = {}
	for name, entry in list do
		nameById[tostring(entry.Id)] = name
		if entry.GiftProductId then
			nameByGiftProductId[tostring(entry.GiftProductId)] = name
		end
		if entry.Replaces then
			local set = standInsFor[entry.Replaces] or {}
			set[name] = true
			standInsFor[entry.Replaces] = set
		end
	end
end

function Gamepasses.GetIdByName(name: string): number?
	local entry = list[name]
	return if entry then entry.Id else nil
end

function Gamepasses.GetGiftProductIdByName(name: string): number?
	local entry = list[name]
	return if entry then entry.GiftProductId else nil
end

function Gamepasses.GetNameById(id: number | string): string?
	return nameById[tostring(id)]
end

function Gamepasses.GetNameByGiftProductId(id: number | string): string?
	return nameByGiftProductId[tostring(id)]
end

function Gamepasses.GetPriceById(passId: number): number
	local cached = priceById[passId]
	if cached then
		return cached
	end
	local ok, info = pcall(MarketplaceService.GetProductInfo, MarketplaceService, passId, Enum.InfoType.GamePass)
	local price = if ok and type(info) == "table" then tonumber(info.PriceInRobux) or 0 else 0
	priceById[passId] = price
	return price
end

-- Re-read every listed pass. True when one moved. A failed lookup keeps the cached price rather than
-- reporting 0 -- a pass is never free, and publishing a 0 would put "FREE" on the card.
function Gamepasses.RefreshPrices(): boolean
	local changed = false
	for _, entry in list do
		local ok, info = pcall(MarketplaceService.GetProductInfo, MarketplaceService, entry.Id, Enum.InfoType.GamePass)
		local price = if ok and type(info) == "table" then tonumber(info.PriceInRobux) else nil
		if price and priceById[entry.Id] ~= price then
			priceById[entry.Id] = price
			changed = true
		end
	end
	return changed
end

function Gamepasses.SetOwnedInProfile(player: Player, name: string, owned: boolean)
	local profile = data:GetProfile(player)
	if not profile then return end
	if profile.Data.OwnedGamepasses == nil then
		profile.Data.OwnedGamepasses = {}
	end
	if profile.Data.OwnedGamepasses[name] == nil then
		profile.Data.OwnedGamepasses[name] = { owned = false, awarded = false }
	end
	data:Set(player, { "OwnedGamepasses", name, "owned" }, owned)
end

local function markAwarded(player: Player, name: string)
	local profile = data:GetProfile(player)
	if not profile then return end
	if profile.Data.OwnedGamepasses == nil then
		profile.Data.OwnedGamepasses = {}
	end
	if profile.Data.OwnedGamepasses[name] == nil then
		profile.Data.OwnedGamepasses[name] = { owned = false, awarded = false }
	end
	data:Set(player, { "OwnedGamepasses", name, "awarded" }, true)
end

-- Admin only (AdminGifts). Clearing the flag is what lets a pass be handed back after it was taken:
-- the award runs once per profile, so a re-grant with `awarded` still set would mark them an owner
-- and give them nothing.
function Gamepasses.SetAwardedInProfile(player: Player, name: string, awarded: boolean)
	local profile = data:GetProfile(player)
	if not profile then return end
	if profile.Data.OwnedGamepasses == nil then
		profile.Data.OwnedGamepasses = {}
	end
	if profile.Data.OwnedGamepasses[name] == nil then
		profile.Data.OwnedGamepasses[name] = { owned = false, awarded = false }
	end
	data:Set(player, { "OwnedGamepasses", name, "awarded" }, awarded)
end

local function isAwarded(player: Player, name: string): boolean
	local profile = data:GetProfile(player)
	if not profile then return false end
	local record = profile.Data.OwnedGamepasses and profile.Data.OwnedGamepasses[name]
	return record ~= nil and record.awarded == true
end

local function ownsPass(player: Player, name: string): boolean
	local id = Gamepasses.GetIdByName(name)
	if not id then return false end

	local profile = data:GetProfile(player)
	if profile then
		local record = profile.Data.OwnedGamepasses and profile.Data.OwnedGamepasses[name]
		if record and record.owned then return true end
	end

	local ok, owned = pcall(MarketplaceService.UserOwnsGamePassAsync, MarketplaceService, player.UserId, id)
	if ok and owned then
		Gamepasses.SetOwnedInProfile(player, name, true)
		return true
	end
	return false
end

-- A superseded pass answers for its replacement as well, so a perk written against the old name keeps
-- reading true after the pass it names is taken off sale. ONE level deep on purpose: a chain of
-- replacements is a config mistake, not a feature, and recursing would make a cycle hang a join.
function Gamepasses.HasGamepass(player: Player, name: string): boolean
	if ownsPass(player, name) then
		return true
	end
	for standIn in standInsFor[name] or {} do
		if ownsPass(player, standIn) then
			return true
		end
	end
	return false
end

function Gamepasses.AwardIfNotAwarded(player: Player, name: string): boolean
	if isAwarded(player, name) then return true end
	local key = `{player.UserId}:{name}`
	if awardLocks[key] then
		while awardLocks[key] and player.Parent do
			task.wait()
		end
		return isAwarded(player, name)
	end
	awardLocks[key] = true
	if isAwarded(player, name) then
		awardLocks[key] = nil
		return true
	end
	local fn = awards[name]
	if fn then
		local ok, err = pcall(fn, player)
		if not ok then
			awardLocks[key] = nil
			warn(`[Monetization] Award function for "{name}" errored: {err}`)
			return false
		end
	end
	markAwarded(player, name)
	awardLocks[key] = nil
	return true
end

function Gamepasses.PromptPurchase(player: Player, name: string): (boolean, string?)
	local id = Gamepasses.GetIdByName(name)
	if not id then return false, `Unknown gamepass "{name}"` end

	if Gamepasses.HasGamepass(player, name) then
		Gamepasses.AwardIfNotAwarded(player, name)
		return true, "already_owned"
	end

	MarketplaceService:PromptGamePassPurchase(player, id)
	return true, nil
end

function Gamepasses.OnPurchaseFinished(player: Player, gamepassId: number, wasPurchased: boolean): (boolean, string?)
	local name = Gamepasses.GetNameById(gamepassId)
	if not name then return false, nil end
	if not wasPurchased then return false, name end

	Gamepasses.SetOwnedInProfile(player, name, true)
	local ok = Gamepasses.AwardIfNotAwarded(player, name)
	return ok, name
end

function Gamepasses.SyncAll(player: Player)
	for name in list do
		local profile = data:GetProfile(player)
		if not profile then return end
		local record = profile.Data.OwnedGamepasses and profile.Data.OwnedGamepasses[name]
		if record and record.owned and record.awarded then continue end

		if Gamepasses.HasGamepass(player, name) then
			Gamepasses.AwardIfNotAwarded(player, name)
		end
	end
end

return Gamepasses
