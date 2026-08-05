--@title: HotbarNotifications
--[[@description: Unread counts on the bottom-hotbar buttons (Shop / Quests / Garage / Backpack),
	drawn into each button's authored `Notification` badge. A count is whatever is waiting behind that
	tab; opening the tab reads it and the badge clears. Layout lives in Studio -- this fills, shows and
	animates it. ]]

local Players = game:GetService("Players")

local Controllers = script:FindFirstAncestor("Controllers")
local DataController = require(Controllers:WaitForChild("DataController"))
local Import = require(Controllers:WaitForChild("Shared"):WaitForChild("Import"))
local UI = Import("UI")
local UIAnim = Import("UIAnim")
local MenuManager = Import("MenuManager")
local Network = Import("Scripts/Network")
local Notice = Import("Notice")

local HotbarNotifications = {}

-- The hotbar button names, which are also the MenuManager ids they toggle.
local TABS = { "Shop", "Quests", "Garage", "Backpack" }

local MAX_SHOWN = 9

local RESTOCK_TOAST: { [string]: { title: string, body: string } } = {
	Garage = { title = "Karts restocked", body = "New karts on the garage shelf" },
	Shop = { title = "Shop restocked", body = "New abilities in stock" },
}

type Badge = { frame: GuiObject, amount: TextLabel?, shown: number }

local badges: { [string]: Badge } = {}

-- Per tab, the set of things waiting behind it. A SET, not a counter: the same crate landing twice in
-- one frame (profile write + inventory replica) must not read as two unread items, and a tab opened
-- mid-arrival must clear exactly what it showed.
local pending: { [string]: { [string]: boolean } } = {}

local inventorySeen: { [string]: number } = {}
local ownedSeen: { [string]: { [string]: boolean } } = {}
-- Items already inside the wallet's reach when we started watching. "Became affordable" is a one-time
-- event per item per session, so an id lands here the first time it is seen affordable and never fires
-- again -- otherwise every Volts payout re-announces the same shelf.
local affordSeen: { [string]: { [string]: boolean } } = {}
local affordSeeded: { [string]: boolean } = {}
local shelves: { [string]: any } = {}
local toastedCycle: { [string]: number } = {}

-- OWNED LISTS ---------------------------------------------------------------

-- Which profile lists feed which tab. A gain in any of them is one unread item on that tab.
local OWNED_KEYS: { [string]: string } = {
	OwnedKarts = "Garage",
	OwnedKartSkins = "Garage",
	OwnedKartModelSkins = "Garage",
	OwnedAbilities = "Garage",
	OwnedAbilitySkins = "Garage",
}

local function listSet(key: string): { [string]: boolean }
	local out: { [string]: boolean } = {}
	local list = DataController:Get(key)
	if type(list) == "table" then
		for _, id in list do
			if type(id) == "string" then
				out[id] = true
			end
		end
	end
	return out
end

local function owns(key: string, id: string): boolean
	return listSet(key)[id] == true
end

-- COUNTS --------------------------------------------------------------------

local function countFor(tab: string): number
	local n = 0
	for _ in pending[tab] do
		n += 1
	end
	return n
end

local function render(tab: string)
	local badge = badges[tab]
	if not badge then
		return
	end
	local n = countFor(tab)
	if badge.amount then
		badge.amount.Text = if n > MAX_SHOWN then `{MAX_SHOWN}+` else tostring(n)
	end
	if n == 0 then
		if badge.shown > 0 then
			UIAnim.popOut(badge.frame)
		end
		badge.shown = 0
		return
	end
	-- popIn springs from nothing, so it is the ARRIVAL. A count that climbs while already on screen
	-- punches instead: re-running popIn would drop the badge to zero scale and read as it leaving.
	if badge.shown == 0 then
		UIAnim.popIn(badge.frame)
	elseif n > badge.shown then
		UIAnim.punch(badge.frame, 1.3)
	end
	badge.shown = n
end

local function mark(tab: string, reason: string)
	local set = pending[tab]
	if not set or set[reason] then
		return
	end
	set[reason] = true
	render(tab)
end

local function clear(tab: string)
	pending[tab] = {}
	render(tab)
end

-- SOURCES -------------------------------------------------------------------

-- `silent` is the seed pass: everything the player already had when we started watching is by
-- definition already read, so it is recorded without counting. Without it a join reads the whole
-- inventory as having just arrived and every badge opens at "9+".
local function scanInventory(silent: boolean?)
	local inv = DataController:Get("Inventory")
	if type(inv) ~= "table" then
		return
	end
	for id, count in inv do
		local have = tonumber(count) or 0
		if have > (inventorySeen[id] or 0) and not silent then
			mark("Backpack", "item:" .. tostring(id))
		end
		inventorySeen[id] = have
	end
end

local function scanOwned(silent: boolean?)
	for key, tab in OWNED_KEYS do
		local now = listSet(key)
		local before = ownedSeen[key]
		for id in now do
			if not (before and before[id]) and not silent then
				mark(tab, key .. ":" .. id)
			end
		end
		ownedSeen[key] = now
	end
end

-- A shelf the wallet can now reach. Only ever ADDS to affordSeen: an item that goes out of reach again
-- (you spent the Volts) must not re-announce itself the moment the balance recovers.
local function scanAfford(tab: string, idField: string, ownedKey: string)
	local shelf = shelves[tab]
	if type(shelf) ~= "table" or type(shelf.offers) ~= "table" then
		return
	end
	local coins = tonumber(DataController:Get("Coins")) or 0
	local owned = listSet(ownedKey)
	local first = not affordSeeded[tab]
	affordSeeded[tab] = true
	for _, offer in shelf.offers do
		local id = offer[idField]
		local volts = tonumber(offer.volts) or 0
		if type(id) == "string" and volts > 0 and volts <= coins and not owned[id] and not affordSeen[tab][id] then
			affordSeen[tab][id] = true
			if not first then
				mark(tab, "afford:" .. id)
			end
		end
	end
end

local function onShelf(tab: string, idField: string, ownedKey: string, payload: any)
	if type(payload) ~= "table" then
		return
	end
	local previous = shelves[tab]
	shelves[tab] = payload
	if not previous then
		toastedCycle[tab] = tonumber(payload.cycle) or 0
	end
	-- A rotation is one unread item ("the shelf changed"), keyed by cycle so the fetch that lands right
	-- after the broadcast doesn't count the same rotation twice.
	if previous and previous.cycle ~= payload.cycle then
		mark(tab, "stock:" .. tostring(payload.cycle))
		-- Keyed on the cycle NUMBER, not on `previous`: the join-time fetch and the broadcast can land in
		-- either order, and the stale one reads as a rotation that never happened. A badge counted twice
		-- is invisible (it is a set); a toast fired twice is not.
		local cycle = tonumber(payload.cycle)
		local text = RESTOCK_TOAST[tab]
		if text and cycle and cycle > (toastedCycle[tab] or 0) then
			toastedCycle[tab] = cycle
			if Players.LocalPlayer:GetAttribute("Setting_StockNotifications") ~= false then
				Notice.ok(text.title, text.body)
			end
		end
	end
	scanAfford(tab, idField, ownedKey)
end

-- LIFECYCLE -----------------------------------------------------------------

local function bind()
	local hotbar = UI.wait("BottomHotbar", 10) :: Frame?
	if not hotbar then
		warn("[HotbarNotifications] BottomHotbar never resolved; unread counts off")
		return false
	end
	for _, tab in TABS do
		pending[tab] = {}
		affordSeen[tab] = {}
		local button = hotbar:FindFirstChild(tab)
		local frame = button and button:FindFirstChild("Notification")
		if frame and frame:IsA("GuiObject") then
			local amount = frame:FindFirstChild("Amount")
			frame.Visible = false
			badges[tab] = {
				frame = frame,
				amount = if amount and amount:IsA("TextLabel") then amount else nil,
				shown = 0,
			}
		else
			warn("[HotbarNotifications] no Notification badge on hotbar button: " .. tab)
		end
	end
	return true
end

function HotbarNotifications:Init()
	bind()
end

function HotbarNotifications:Start()
	if not next(badges) then
		return
	end

	MenuManager.observe(function(id: string, open: boolean)
		if open and pending[id] then
			clear(id)
		end
	end)

	-- The shelves arrive on their own threads: both remotes resolve through a WaitForChild, and a place
	-- with no stock service at all must leave the rest of the badges working rather than stall Start.
	task.spawn(function()
		Network.OnClientEvent("KartShelfUpdate"):Connect(function(payload)
			onShelf("Garage", "kartId", "OwnedKarts", payload)
		end)
	end)
	task.spawn(function()
		Network.OnClientEvent("StockShelfUpdate"):Connect(function(payload)
			onShelf("Shop", "abilityId", "OwnedAbilities", payload)
		end)
	end)
	task.spawn(function()
		local ok, payload = pcall(function()
			return Network:InvokeServer("KartShelf")
		end)
		if ok then
			onShelf("Garage", "kartId", "OwnedKarts", payload)
		end
	end)
	task.spawn(function()
		local ok, payload = pcall(function()
			return Network:InvokeServer("StockShelf")
		end)
		if ok then
			onShelf("Shop", "abilityId", "OwnedAbilities", payload)
		end
	end)

	-- The quest system pays out the instant a target is hit (QuestService auto-claims), so there is no
	-- unclaimed state on the profile to count -- the completion EVENT is the unread item, and it clears
	-- when the tab is opened.
	local anonymousQuests = 0
	Network.OnClientEvent("QuestCompleted"):Connect(function(data)
		local id = if type(data) == "table" then data.id else nil
		if type(id) ~= "string" then
			anonymousQuests += 1
			id = "#" .. anonymousQuests
		end
		mark("Quests", "done:" .. id)
	end)

	DataController:OnReady(function()
		scanInventory(true)
		scanOwned(true)

		-- Wrapped: OnChange hands the listener (new, old), and a truthy `new` landing in `silent` would
		-- make every scan after the seed record without ever counting.
		DataController:OnChange("Inventory", function()
			scanInventory()
		end)
		for key in OWNED_KEYS do
			DataController:OnChange(key, function()
				scanOwned()
			end)
		end
		DataController:OnChange("Coins", function()
			scanAfford("Garage", "kartId", "OwnedKarts")
			scanAfford("Shop", "abilityId", "OwnedAbilities")
		end)
	end)
end

return HotbarNotifications
