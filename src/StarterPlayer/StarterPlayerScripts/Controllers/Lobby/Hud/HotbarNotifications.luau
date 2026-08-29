--@title: HotbarNotifications
--[[@description: Unread marks on the bottom-hotbar buttons (Garage / Backpack),
	drawn into each button's authored `Notification` badge. Layout lives in Studio -- this shows and
	animates it. The badge reads "!", never a count.

	Two kinds of unread, because "opening the tab reads it" is only true of one of them:
	  * SESSION -- a shelf rotated, an item came into reach, a quest completed. The EVENT is the unread
	    thing, so opening the tab is genuinely reading it and the badge clears.
	  * STICKY -- an owned cosmetic nobody has looked at (GarageNew). Walking into the garage and back
	    out does not read a spray buried two strips down, so these survive the open and go out one by
	    one as the tiles are actually clicked. ]]

local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")

local Controllers = script:FindFirstAncestor("Controllers")
local DataController = require(Controllers:WaitForChild("DataController"))
local Import = require(Controllers:WaitForChild("Shared"):WaitForChild("Import"))
local UI = Import("UI")
local UIAnim = Import("UIAnim")
local NewBadge = Import("NewBadge")
local MenuManager = Import("MenuManager")
local Network = Import("Scripts/Network")
local Notice = Import("Notice")
local IconConfig = Import("Config/IconConfig")
local NoticeConfig = Import("Config/NoticeConfig")
local CatalogKinds = Import("Config/CatalogKinds")
local GarageNew = Import("GarageNew")
local Log = Import("Scripts/Log")

local HotbarNotifications = {}

-- The hotbar button names, which are also the MenuManager ids they toggle. Shop and Quests are
-- deliberately absent: a rotating shelf and a quest that pays itself out are news, not a task waiting
-- for the player, and a mark that is always lit stops meaning anything. Their events still drive the
-- restock toast.
local TABS = { "Garage", "Backpack" }

-- The mark itself and the phone-size shrink both live in NewBadge (fitAuthored), so the hotbar and the
-- garage tiles cannot drift apart.

local RESTOCK_TOAST: { [string]: { text: string, icon: string } } = {
	Garage = { text = NoticeConfig.Say.KartsRestocked, icon = IconConfig.KART },
	Shop = { text = NoticeConfig.Say.AbilitiesRestocked, icon = IconConfig.ABILITY },
}

-- BOTH SHELVES AT ONCE IS THE NORMAL CASE, not an edge one: they rotate on the same hourly boundary,
-- so the two broadcasts land within a frame or two of each other and the player got two cards and two
-- identical thumps. One piece of news, one card. The window only has to outlast the gap between the
-- two packets — long enough to catch the pair, short enough that the notice still reads as a reaction
-- to the clock the player just watched run out.
-- The admin stock pin (AdminActions.holdStock). Read off Workspace rather than a remote, the same way
-- the admin panel's own row reads it -- the pin is already replicated, so an announcement needs nothing
-- new to travel on.
local STOCK_ID_ATTR = "StockPinId"
local STOCK_KIND_ATTR = "StockPinKind"
local STOCK_BY_ATTR = "StockPinBy"
local STOCK_KINDS: { [string]: string } = { kart = "Karts", ability = "Abilities" }
-- Twice the default toast. This one is NEWS -- a name the player is meant to read, remember and go
-- buy -- rather than an answer to something they just pressed, and three seconds is barely a glance.
local STOCK_NOTICE_SECONDS = 6

local RESTOCK_MERGE_WINDOW = 0.4
local MERGED_RESTOCK = { text = NoticeConfig.Say.ShelvesRestocked, icon = IconConfig.SHOP }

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
	Notice.ok(text.text, { icon = text.icon, ambient = true })
end

-- Somebody PUT something on the shelf, which is a restock with a name on it: same setting, same
-- ambient rule, one door. White with the thing's own tier ramp under its name rather than the usual
-- green -- this is news about an item, not an answer to something the player pressed.
--
-- Only fires on a CHANGE, so a player who joins into a running pin is not told about it: they were not
-- here for the news, and the shelf itself is where a pin belongs by then.
local function announceStockPin()
	local id = Workspace:GetAttribute(STOCK_ID_ATTR)
	local kind = Workspace:GetAttribute(STOCK_KIND_ATTR)
	local by = Workspace:GetAttribute(STOCK_BY_ATTR)
	if type(id) ~= "string" or type(by) ~= "string" or not STOCK_KINDS[tostring(kind)] then
		return -- unpinned, or a pin from a server that did not say what it was
	end
	if Players.LocalPlayer:GetAttribute("Setting_StockNotifications") == false then
		return
	end
	local look = CatalogKinds.look({ kind = STOCK_KINDS[kind :: string], id = id })
	Notice.ok(NoticeConfig.fill(NoticeConfig.Say.Stocked, { by = by, name = look.name, kind = kind }), {
		ambient = true,
		duration = STOCK_NOTICE_SECONDS,
		highlight = look.name,
		highlightRarity = look.rarity,
	})
end

local function queueRestockToast(tab: string)
	restockPending[tab] = true
	if not restockFlushQueued then
		restockFlushQueued = true
		task.delay(RESTOCK_MERGE_WINDOW, flushRestockToast)
	end
end

type Badge = { frame: GuiObject, shown: number }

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
local function scanUnseen()
	local set: { [string]: boolean } = {}
	for entry in GarageNew.unseen() do
		set[entry] = true
	end
	sticky[STICKY_TAB] = set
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
	if not affordSeen[tab] then
		return
	end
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
	local tracked: { [string]: boolean } = {}
	for _, tab in TABS do
		tracked[tab] = true
	end
	-- The badges are authored on every hotbar button, so an untracked one has to be turned off here or it
	-- ships lit.
	for _, button in hotbar:GetChildren() do
		local frame = not tracked[button.Name] and button:FindFirstChild("Notification")
		if frame and frame:IsA("GuiObject") then
			frame.Visible = false
		end
	end
	for _, tab in TABS do
		pending[tab] = {}
		sticky[tab] = {}
		affordSeen[tab] = {}
		local button = hotbar:FindFirstChild(tab)
		local frame = button and button:FindFirstChild("Notification")
		if frame and frame:IsA("GuiObject") then
			frame.Visible = false
			NewBadge.fitAuthored(frame)
			badges[tab] = { frame = frame, shown = 0 }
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
	-- ABOVE the badge guard on purpose: the announcement is not a hotbar mark, and a place with no
	-- authored hotbar (a match server) still has players who should hear that the shop changed.
	Workspace:GetAttributeChangedSignal(STOCK_ID_ATTR):Connect(announceStockPin)

	if not next(badges) then
		return
	end

	MenuManager.observe(function(id: string, open: boolean)
		if open and pending[id] then
			clear(id)
		end
	end)

	Network.onClient("KartShelfUpdate", function(payload)
		onShelf("Garage", "kartId", "OwnedKarts", payload)
	end)
	Network.onClient("StockShelfUpdate", function(payload)
		onShelf("Shop", "abilityId", "OwnedAbilities", payload)
	end)
	-- The first fetch stays on its own thread: a place with no stock service at all must leave the
	-- rest of the badges working rather than wait out the invoke.
	task.spawn(function()
		local ok, payload = Network.invoke("KartShelf")
		if ok then
			onShelf("Garage", "kartId", "OwnedKarts", payload)
		end
	end)
	task.spawn(function()
		local ok, payload = Network.invoke("StockShelf")
		if ok then
			onShelf("Shop", "abilityId", "OwnedAbilities", payload)
		end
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
		end)
	end)
end

return HotbarNotifications
