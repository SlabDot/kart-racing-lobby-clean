--@title: HotbarNotifications
--[[@description: Unread counts on the bottom-hotbar buttons (Shop / Quests / Garage / Backpack),
	drawn into each button's authored `Notification` badge. Layout lives in Studio -- this fills, shows
	and animates it.

	Two kinds of unread, because "opening the tab reads it" is only true of one of them:
	  * SESSION -- a shelf rotated, an item came into reach, a quest completed. The EVENT is the unread
	    thing, so opening the tab is genuinely reading it and the badge clears.
	  * STICKY -- an owned cosmetic nobody has looked at (GarageNew). Walking into the garage and back
	    out does not read a spray buried two strips down, so these survive the open and go out one by
	    one as the tiles are actually clicked. ]]

local Players = game:GetService("Players")

local Controllers = script:FindFirstAncestor("Controllers")
local DataController = require(Controllers:WaitForChild("DataController"))
local Import = require(Controllers:WaitForChild("Shared"):WaitForChild("Import"))
local UI = Import("UI")
local UIAnim = Import("UIAnim")
local MenuManager = Import("MenuManager")
local Network = Import("Scripts/Network")
local Notice = Import("Notice")
local IconConfig = Import("Config/IconConfig")
local GarageNew = Import("GarageNew")
local Log = Import("Scripts/Log")

local HotbarNotifications = {}

-- The hotbar button names, which are also the MenuManager ids they toggle.
local TABS = { "Shop", "Quests", "Garage", "Backpack" }

local MAX_SHOWN = 9

local RESTOCK_TOAST: { [string]: { title: string, body: string, icon: string } } = {
	Garage = { title = "Karts restocked", body = "New karts on the garage shelf", icon = IconConfig.KART },
	Shop = { title = "Shop restocked", body = "New abilities in stock", icon = IconConfig.ABILITY },
}

-- BOTH SHELVES AT ONCE IS THE NORMAL CASE, not an edge one: they rotate on the same hourly boundary,
-- so the two broadcasts land within a frame or two of each other and the player got two cards and two
-- identical thumps. One piece of news, one card. The window only has to outlast the gap between the
-- two packets — long enough to catch the pair, short enough that the notice still reads as a reaction
-- to the clock the player just watched run out.
local RESTOCK_MERGE_WINDOW = 0.4
local MERGED_RESTOCK = { title = "Shelves restocked", body = "New karts and abilities in stock", icon = IconConfig.SHOP }

local restockPending: { [string]: boolean } = {}
local restockFlushQueued = false

local function flushRestockToast()
	restockFlushQueued = false
	local tabs = {}
	for tab in restockPending do
		table.insert(tabs, tab)
	end
	table.clear(restockPending)
	if #tabs == 0 then
		return
	end
	local text = if #tabs > 1 then MERGED_RESTOCK else RESTOCK_TOAST[tabs[1]]
	if not text then
		return
	end
	-- Re-read at FLUSH time rather than at queue time: the toggle is a live attribute and the player
	-- may have turned it off in the window.
	if Players.LocalPlayer:GetAttribute("Setting_StockNotifications") == false then
		return
	end
	-- `ambient`: background news, so Notice drops it outright in a match or while spectating.
	Notice.ok(text.title, text.body, { icon = text.icon, ambient = true })
end

local function queueRestockToast(tab: string)
	restockPending[tab] = true
	if not restockFlushQueued then
		restockFlushQueued = true
		task.delay(RESTOCK_MERGE_WINDOW, flushRestockToast)
	end
end

type Badge = { frame: GuiObject, amount: TextLabel?, shown: number }

local badges: { [string]: Badge } = {}

-- Per tab, the set of SESSION events waiting behind it. A SET, not a counter: the same crate landing
-- twice in one frame (profile write + inventory replica) must not read as two unread items, and a tab
-- opened mid-arrival must clear exactly what it showed.
local pending: { [string]: { [string]: boolean } } = {}

-- Per tab, the STICKY set: derived from the profile, never marked or cleared here. Opening the tab
-- does not touch it — only actually viewing the item does, which is what GarageNew records.
local sticky: { [string]: { [string]: boolean } } = {}

local inventorySeen: { [string]: number } = {}
-- Items already inside the wallet's reach when we started watching. "Became affordable" is a one-time
-- event per item per session, so an id lands here the first time it is seen affordable and never fires
-- again -- otherwise every Volts payout re-announces the same shelf.
local affordSeen: { [string]: { [string]: boolean } } = {}
local affordSeeded: { [string]: boolean } = {}
local shelves: { [string]: any } = {}
local toastedCycle: { [string]: number } = {}

-- OWNED LISTS ---------------------------------------------------------------

-- Every list GarageNew tracks (karts, sprays, model skins, abilities, ability skins) is a garage tile,
-- so all unseen cosmetics land on the one tab.
local STICKY_TAB = "Garage"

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

-- COUNTS --------------------------------------------------------------------

local function countFor(tab: string): number
	local n = 0
	for _ in pending[tab] do
		n += 1
	end
	for _ in sticky[tab] do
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

-- SESSION only. The sticky set is deliberately untouched: opening the garage is not reading the spray
-- sitting two strips inside it, and a badge that clears on the doorway is the reason a player never
-- found what they were being told about.
local function clear(tab: string)
	pending[tab] = {}
	render(tab)
end

-- The whole sticky set is re-derived rather than diffed. It is small (owned minus seen), and the two
-- things that move it — a grant arriving and a tile being clicked — both change it by an unknown
-- amount, so recomputing is both simpler and the only version that cannot drift.
local lastBadgeTrace: string? = nil

local function scanUnseen()
	local set: { [string]: boolean } = {}
	local n = 0
	for entry in GarageNew.unseen() do
		set[entry] = true
		n += 1
	end
	sticky[STICKY_TAB] = set
	local session = 0
	for _ in pending[STICKY_TAB] or {} do
		session += 1
	end
	-- Runs on every GarageNew change, and most of those move nothing here.
	local trace = string.format("[NewDots] hotbar %s badge: sticky=%d session=%d total=%d",
		STICKY_TAB, n, session, n + session)
	if trace ~= lastBadgeTrace then
		lastBadgeTrace = trace
		Log.print(trace)
	end
	render(STICKY_TAB)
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
		if RESTOCK_TOAST[tab] and cycle and cycle > (toastedCycle[tab] or 0) then
			toastedCycle[tab] = cycle
			queueRestockToast(tab)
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
		sticky[tab] = {}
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
			local session, stuck = 0, 0
			for _ in pending[id] do
				session += 1
			end
			for _ in sticky[id] or {} do
				stuck += 1
			end
			Log.printf("[NewDots] %s opened: clearing %d session marks, KEEPING %d unseen items", id, session, stuck)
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

	-- Fires on a grant landing, on the server confirming a read, and on the optimistic mark a tile click
	-- makes — which is what drops the count the instant the player clicks, rather than a round trip
	-- later. GarageNew answers "nothing" until the profile is ready, so this is safe before OnReady and
	-- is re-fired by GarageNew itself once the data lands.
	GarageNew.onChanged(scanUnseen)
	scanUnseen()

	DataController:OnReady(function()
		scanInventory(true)

		-- Wrapped: OnChange hands the listener (new, old), and a truthy `new` landing in `silent` would
		-- make every scan after the seed record without ever counting.
		DataController:OnChange("Inventory", function()
			scanInventory()
		end)
		DataController:OnChange("Coins", function()
			scanAfford("Garage", "kartId", "OwnedKarts")
			scanAfford("Shop", "abilityId", "OwnedAbilities")
		end)
	end)
end

return HotbarNotifications
