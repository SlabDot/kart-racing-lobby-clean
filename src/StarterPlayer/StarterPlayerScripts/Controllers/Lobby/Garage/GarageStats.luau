--!nonstrict
--@title: GarageStats
--[[@description:
	The garage's STATS sheet: the authored StatsPanel (imported from the old KartUI "Overview" design)
	filled with the focused kart's or ability's lifetime numbers. Rows and their formatting are
	Config.ItemStatsConfig; the values come from the profile maps ItemStatsService writes.

	Layers OVER the garage on its own MenuManager id rather than joining the "panel" group, so closing
	it hands the showroom back instead of shutting it.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local ItemStatsConfig = require(ReplicatedStorage.Config.ItemStatsConfig)
local Progression = require(ReplicatedStorage.Config.Progression)
local Controllers = script:FindFirstAncestor("Controllers")
local DataController = require(Controllers.DataController)
local SharedUI = Controllers:WaitForChild("Shared")
local MenuManager = require(SharedUI:WaitForChild("MenuManager"))
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local IconBadge = require(SharedUI:WaitForChild("IconBadge"))
local S = require(script.Parent:WaitForChild("GarageState"))
local AbilitySkins = require(script.Parent:WaitForChild("GarageAbilitySkins"))
local Data = require(script.Parent:WaitForChild("GarageData"))

local GarageStats = {}

local MENU_ID = "KartStats"

local panel: Frame? = nil
local scroll: ScrollingFrame? = nil
local template: Frame? = nil
local headerTitles: { TextLabel } = {}
local rows: { Frame } = {}

-- What the sheet is currently about. Set on open and left alone while it's up: the garage keeps
-- animating underneath (the rail is still live), and a repaint has to stay on the item you opened.
local scope, focusedId = "kart", nil :: string?

local function mapRow(field: string, id: string): { [string]: number }
	local map = DataController:Get(field)
	local row = if type(map) == "table" then map[id] else nil
	return if type(row) == "table" then row else {}
end

local function num(t: { [string]: number }, key: string): number
	return tonumber(t[key]) or 0
end

-- Every number the sheet can show for one item, keyed exactly as ItemStatsConfig's rows are.
function GarageStats.values(forScope: string, id: string): { [string]: number }
	if forScope == "ability" then
		local s = mapRow("AbilityStats", id)
		local races = math.max(Data.mapGet("AbilityPlays", id), num(s, "races"))
		local casts, hits = num(s, "casts"), num(s, "hits")
		return {
			races = races,
			wins = num(s, "wins"),
			winRate = if races > 0 then num(s, "wins") / races else 0,
			casts = casts,
			hits = hits,
			hitRate = if casts > 0 then math.min(hits / casts, 1) else 0,
			hitsTaken = num(s, "hitsTaken"),
		}
	end

	local s = mapRow("KartStats", id)
	local level = Data.kartLevelOf(id)
	-- KartPlays predates this sheet and both count the same thing, so the higher of the two is the one
	-- with the history: a profile from before ItemStatsService has races but no KartStats.races.
	local races = math.max(Data.kartPlaysOf(id), num(s, "races"))
	local wins = num(s, "wins")
	return {
		level = level,
		xp = Data.kartXpOf(id),
		xpNext = Progression.xpToNext(level),
		races = races,
		wins = wins,
		winRate = if races > 0 then wins / races else 0,
		podiums = num(s, "podiums"),
		-- Stored negated (the flush only knows how to keep the LARGER of two numbers), so a best
		-- finish comes back the right way up here. 0 stays 0 and formats as "—".
		bestPos = -num(s, "bestPos"),
		laps = num(s, "laps"),
		distance = num(s, "distance"),
		topSpeed = num(s, "topSpeed"),
		driveTime = num(s, "driveTime"),
		driftTime = num(s, "driftTime"),
		airTime = num(s, "airTime"),
		bumps = num(s, "bumps"),
		casts = num(s, "casts"),
		hits = num(s, "hits"),
		hitsTaken = num(s, "hitsTaken"),
		volts = num(s, "volts"),
	}
end

local function displayOf(row, values: { [string]: number }): string
	if row.key == "xp" then
		return `{ItemStatsConfig.format("count", values.xp)} / {ItemStatsConfig.format("count", values.xpNext)}`
	end
	return ItemStatsConfig.format(row.unit, values[row.key] or 0)
end

-- The design ships its icon slot as a CanvasGroup around an empty ViewportFrame (it was drawn for 3D
-- previews). The rows are 2D marks, so the viewport stands down and a label takes the slot —
-- IconBadge then paints the row's uploaded art into it, or its glyph when there is none.
local function setIcon(holder: Instance?, row)
	if not (holder and holder:IsA("GuiObject")) then
		return
	end
	local viewport = holder:FindFirstChildOfClass("ViewportFrame")
	if viewport then
		viewport.Visible = false
	end
	local label = holder:FindFirstChild("Glyph") :: TextLabel?
	if not label then
		label = Instance.new("TextLabel")
		label.Name = "Glyph"
		label.Size = UDim2.fromScale(1, 1)
		label.BackgroundTransparency = 1
		label.TextScaled = true
		label.Parent = holder
	end
	IconBadge.apply(label, row.image, row.icon)
end

local function itemName(): string
	if scope == "ability" then
		return if focusedId then AbilitySkins.displayFor(focusedId).name else "Ability"
	end
	local desc = S.currentKart()
	return if desc and desc.Name then desc.Name else "Kart"
end

local function repaint()
	local id, sf, tpl = focusedId, scroll, template
	if not (id and sf and tpl) then
		return
	end
	for _, label in headerTitles do
		label.Text = itemName()
	end

	local values = GarageStats.values(scope, id)
	local defs = ItemStatsConfig.rows(scope)
	-- Reuse the clones already on screen; only the tail is created or dropped. The two sheets are
	-- different lengths, so switching tabs with the panel up would otherwise rebuild the whole list.
	for i, def in defs do
		local card = rows[i]
		if not card then
			card = tpl:Clone()
			card.Name = "Stat"
			card.Visible = true
			card.Parent = sf
			rows[i] = card
		end
		card.LayoutOrder = i
		local title = card:FindFirstChild("Title") :: TextLabel?
		local measure = card:FindFirstChild("Measure") :: TextLabel?
		if title then
			title.Text = def.title
		end
		if measure then
			measure.Text = displayOf(def, values)
		end
		setIcon(card:FindFirstChild("IconHolder"), def)
	end
	for i = #defs + 1, #rows do
		rows[i]:Destroy()
		rows[i] = nil
	end
end

-- The garage's own 2D chrome, out of the way while the sheet is up — the same clean-view an ability
-- preview makes. Visible is the half setCinematic doesn't do: a tree faded to invisible still takes
-- clicks, so every button behind the card would stay live.
local function setGarageChrome(shown: boolean)
	-- Lazy: GarageHud requires this module to bind the Stats button, so a require at the top would
	-- close the cycle.
	local GarageHud = require(script.Parent:WaitForChild("GarageHud"))
	local group = S.group
	if shown and group then
		group.Visible = true
	end
	GarageHud.setCinematic(not shown, if shown then nil else function()
		if group and MenuManager.isOpen(MENU_ID) then
			group.Visible = false
		end
	end)
end

-- Open the sheet on whatever the garage is focused on right now.
function GarageStats.open()
	if not panel then
		return
	end
	scope = if S.mode == "abilities" then "ability" else "kart"
	local id = if scope == "ability" then S.currentAbility() else (S.currentKart() and S.currentKart().Id)
	if not id then
		return
	end
	focusedId = id
	MenuManager.open(MENU_ID)
end

function GarageStats.close()
	MenuManager.close(MENU_ID)
end

-- `screen` is the authored KartsGarage ScreenGui. Called once from GarageHud.build.
function GarageStats.init(screen: ScreenGui)
	local found = screen:FindFirstChild("StatsPanel")
	if not (found and found:IsA("Frame")) then
		warn("[KartShowcase] KartsGarage.StatsPanel missing — the Stats button is disabled")
		return
	end
	panel = found :: Frame
	panel.Visible = false

	local holder = panel:FindFirstChild("Holder") or panel
	local header = holder:FindFirstChild("Header")
	if header then
		for _, c in header:GetChildren() do
			-- Title and TitleShadow: the design draws the heading twice, and both halves carry the
			-- item's name or the shadow shows "Overview" through it.
			if c:IsA("TextLabel") and string.find(c.Name, "Title", 1, true) then
				table.insert(headerTitles, c)
			end
		end
		local close = header:FindFirstChild("Close")
		if close and close:IsA("GuiButton") then
			close.Active = true
			UIAnim.bindButton(close)
			close.Activated:Connect(GarageStats.close)
		end
	end

	local scrollHolder = holder:FindFirstChild("ScrollHolder")
	scroll = (scrollHolder and scrollHolder:FindFirstChildOfClass("ScrollingFrame")) :: ScrollingFrame?
	if not scroll then
		warn("[KartShowcase] StatsPanel has no ScrollingFrame — the Stats sheet is disabled")
		panel = nil
		return
	end
	-- The design ships a handful of sample rows. The first is the master this clones from; the rest go.
	for _, c in scroll:GetChildren() do
		if c:IsA("Frame") and c.Name:sub(1, 7) ~= "Padding" then
			if template then
				c:Destroy()
			else
				template = c
				c.Parent = nil
			end
		end
	end
	if not template then
		warn("[KartShowcase] StatsPanel ships no row template — the Stats sheet is disabled")
		panel = nil
		return
	end

	MenuManager.register(MENU_ID, {
		roots = { panel :: Instance },
		layered = true, -- over the garage, not instead of it
		freeze = false, -- the garage already froze us on its way in
		-- The world blur + the lobby chrome (the Volts pill) are MenuManager's to raise: it refcounts
		-- them across every modal, which is the one thing a panel can't get right on its own. The
		-- garage's OWN chrome is not managed there, so setGarageChrome below takes that half.
		modal = true,
		backdrop = false, -- the sheet reads over the showcase; a full-bleed backdrop hides the kart
		setOpen = function(on)
			local p = panel
			if not p then
				return
			end
			setGarageChrome(not on)
			if on then
				repaint()
				p.Visible = true
				UIAnim.riseIn(p)
			else
				UIAnim.sinkOut(p, nil, function()
					if not MenuManager.isOpen(MENU_ID) then
						p.Visible = false
					end
				end)
			end
		end,
	})

	-- A race finishing while the sheet is up (rejoining the garage mid-session, an arena race ending
	-- behind it) should move the numbers rather than leave a stale card.
	DataController:OnReady(function()
		local function onChange()
			if MenuManager.isOpen(MENU_ID) then
				repaint()
			end
		end
		for _, field in { "KartStats", "AbilityStats", "KartPlays", "AbilityPlays", "KartLevels", "KartXP" } do
			DataController:OnChange(field, onChange)
		end
	end)
end

return GarageStats
