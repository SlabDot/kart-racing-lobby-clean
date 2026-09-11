--!strict
--@title: DriftTuning
--[[@description:
	Studio-only live tuning for the drift block (Settings > Drift), built the way KartTuning builds the
	Karts tab: one dropdown row per DriftTune field, each mapping a Setting_Drift* player attribute onto
	the workspace attribute the sim reads. A change lands on the next tick -- no remote, no rejoin.

	Client-local by construction: a workspace attribute set on a client never replicates, so these only
	change what YOUR kart does. Bots sim on the server and keep the config.

	The tab's art is CLONED, not authored (materialize): a bench with a row per field is 30-odd rows
	nobody should be drawing by hand while the field list is still moving.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local DriftTune = Import("Scripts/Kart/Config/DriftTune")

local DriftTuning = {}

local player = Players.LocalPlayer
local ATTR_PREFIX = "Setting_"
-- Clears the attribute instead of writing a number: absent is how DriftTune spells "use the config",
-- and it is the only value that keeps a kart with its own tuning honest.
local DEFAULT = "default"

type Field = { key: string, attr: string, label: string, values: { number }, deg: boolean?, bool: boolean? }

local function show(field: Field, value: number): string
	if field.bool then
		return if value >= 0.5 then "On" else "Off"
	end
	if field.deg then
		return string.format("%d deg", math.round(math.deg(value)))
	end
	if value >= 10 or value == math.floor(value) then
		return string.format("%d", math.round(value))
	end
	return (string.format("%.2f", value):gsub("0+$", ""):gsub("%.$", ""))
end

-- Rows are the field list, in its order, so adding a knob to DriftTune adds a row here and a reader in
-- the sim with nothing to keep in step by hand. Values are stringified: the dropdown stores what it is
-- given, and a saved number would come back indistinguishable from the DEFAULT sentinel's absence.
local ROWS: { any } = { { kind = "header", inst = "Header" } }
for _, field in DriftTune.FIELDS :: { Field } do
	local options: { any } = { { label = "Default", value = DEFAULT } }
	for _, v in field.values do
		table.insert(options, { label = show(field, v), value = tostring(v) })
	end
	table.insert(ROWS, {
		kind = "dropdown",
		inst = field.attr, -- the cloned row is named for the attribute, so the two can't drift apart
		pref = "Drift_" .. field.attr,
		title = field.label,
		default = DEFAULT,
		options = options,
	})
end
DriftTuning.ROWS = ROWS

-- Studio alone. DriftTune.num ignores every one of these attributes in a real server, so the tab would
-- be a page of dials wired to nothing.
function DriftTuning.visible(): boolean
	return RunService:IsStudio()
end

local function setKnob(name: string, value: any)
	if workspace:GetAttribute(name) ~= value then
		workspace:SetAttribute(name, value)
	end
end

function DriftTuning.apply()
	if not DriftTuning.visible() then
		return
	end
	for _, field in DriftTune.FIELDS :: { Field } do
		local saved = player:GetAttribute(ATTR_PREFIX .. "Drift_" .. field.attr)
		-- An UNSET pref leaves the knob alone rather than stamping a default over it: the admin panel's
		-- Drift bench and the console reach the same attributes, and a panel that re-applied on every
		-- change would undo them.
		if saved == nil then
			continue
		end
		if saved == DEFAULT then
			setKnob(field.attr, nil)
		else
			local n = tonumber(saved)
			if n ~= nil then
				setKnob(field.attr, if field.bool then n >= 0.5 else n)
			end
		end
	end
end

local function titleLabel(row: Instance): TextLabel?
	local node = row:FindFirstChild("Title")
	if node and node:IsA("TextLabel") then
		return node
	end
	return if node then node:FindFirstChildWhichIsA("TextLabel") else nil
end

-- Six authored tabs already fill the strip exactly (6 x 0.1435 + 5 x 0.0289 padding = 1.0), so a
-- seventh pushes the two end tabs off both edges. Re-fit every button to the new count instead.
local function refitTabs(tabStrip: Instance)
	local tabs: { GuiObject } = {}
	for _, child in tabStrip:GetChildren() do
		if child:IsA("GuiObject") and child.Name:match("^Tab_") then
			table.insert(tabs, child)
		end
	end
	local layout = tabStrip:FindFirstChildOfClass("UIListLayout")
	local pad = if layout then layout.Padding.Scale else 0
	local width = (1 - pad * (#tabs - 1)) / math.max(#tabs, 1)
	for _, tab in tabs do
		tab.Size = UDim2.new(width, 0, tab.Size.Y.Scale, tab.Size.Y.Offset)
	end
end

-- The bench's ROWS, cloned off the Karts tab, which already ships the dropdown art this needs.
local function buildGroup(content: Instance)
	local source = content:FindFirstChild("Karts")
	if not (source and source:IsA("Frame")) then
		warn("[DriftTuning] Content.Karts missing; the Drift tab has no art to clone")
		return
	end
	local proto = source:FindFirstChild("Extrapolate") :: Frame?
	local group = source:Clone()
	group.Name = "Drift"
	group.Visible = false
	for _, child in group:GetChildren() do
		if child:IsA("GuiObject") and child.Name ~= "Header" then
			child:Destroy()
		end
	end
	local head = group:FindFirstChild("Header")
	if head then
		local label = titleLabel(head)
		if label then
			label.Text = "DRIFT BENCH (STUDIO)"
		end
	end
	if proto then
		local order = 1
		for _, row in ROWS do
			if row.kind == "header" then
				continue
			end
			order += 1
			local copy = proto:Clone()
			copy.Name = row.inst
			copy.LayoutOrder = order
			local label = titleLabel(copy)
			if label then
				label.Text = row.title
			end
			local desc = copy:FindFirstChild("Description")
			if desc and desc:IsA("TextLabel") then
				desc.Text = ""
			end
			copy.Parent = group
		end
	end
	group.Parent = content
end

-- Builds Content.Drift and its tab button. Called before bindRows/buildTabs, which then treat both as
-- authored.
--
-- THE TWO HALVES GET THEIR OWN GUARDS. They used to share one ("is the group there yet?"), and
-- SettingsLayout.build makes a group for every TABS entry including this one -- so the group was always
-- already there by the time this ran, the early return fired, and the tab button below was never
-- reached. The bench existed with nothing to open it by, which is the warning buildTabs prints.
function DriftTuning.materialize(content: Instance, tabStrip: Instance?)
	if not DriftTuning.visible() then
		return
	end
	if not content:FindFirstChild("Drift") then
		buildGroup(content)
	end

	if tabStrip and not tabStrip:FindFirstChild("Tab_Drift") then
		local btn = tabStrip:FindFirstChild("Tab_Karts")
		if btn and btn:IsA("Frame") then
			local copy = btn:Clone()
			copy.Name = "Tab_Drift"
			copy.LayoutOrder = 99
			local label = titleLabel(copy)
			if label then
				label.Text = "Drift"
			end
			copy.Parent = tabStrip
			refitTabs(tabStrip)
		end
	end
end

return DriftTuning
