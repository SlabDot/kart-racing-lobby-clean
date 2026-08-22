--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: StatsMenu
--[[@description: Runtime "Stats / Tuning" dev menu (key O, Studio only). Live-edits only the dev Workspace attributes the codebase already reads at runtime; spawn-frozen kart/Tuning numbers are shown as a note, not faked as live controls. ]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local MenuManager = Import("MenuManager")

local StatsMenu = {}

local MENU_ID = "Stats"
local TOGGLE_KEY = Enum.KeyCode.O

local BG = Color3.fromRGB(15, 16, 23)
local PANEL = Color3.fromRGB(21, 23, 33)
local CARD = Color3.fromRGB(31, 34, 48)
local STROKE = Color3.fromRGB(46, 50, 68)
local TEXT = Color3.fromRGB(231, 234, 243)
local SUBTLE = Color3.fromRGB(143, 150, 170)
local GREEN = Color3.fromRGB(74, 222, 128)
local RED = Color3.fromRGB(248, 96, 96)
local CYAN = Color3.fromRGB(56, 189, 248)

local function makeRounded(parent: Instance, radius: number)
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, radius)
	c.Parent = parent
end

local function makeStroke(parent: Instance, thickness: number, color: Color3): UIStroke
	local s = Instance.new("UIStroke")
	s.Thickness = thickness
	s.Color = color
	s.Parent = parent
	return s
end

-- defaultOn models "absent means ON" attributes (e.g. Kart_PoseBroadcast reads `~= false`). Set it to
-- match the READER, not the intent: a pill that disagrees with its gate is worse than no pill.
local function readBool(name: string, defaultOn: boolean): boolean
	local v = Workspace:GetAttribute(name)
	if typeof(v) == "boolean" then
		return v
	end
	return defaultOn
end

local function readNumber(name: string, default: number): number
	local v = Workspace:GetAttribute(name)
	if typeof(v) == "number" then
		return v
	end
	return default
end

type ToggleSpec = {
	kind: "toggle",
	attr: string,
	label: string,
	help: string,
	defaultOn: boolean,
}
type NumberSpec = {
	kind: "number",
	attr: string,
	label: string,
	help: string,
	default: number,
	step: number,
	min: number,
	max: number,
	decimals: number,
}
type NoteSpec = { kind: "note", label: string, help: string }
type HeaderSpec = { kind: "header", label: string }
type RowSpec = ToggleSpec | NumberSpec | NoteSpec | HeaderSpec

local ROWS: { RowSpec } = {
	{ kind = "header", label = "ABILITIES" },
	{
		kind = "toggle",
		attr = "AbilityDevMode",
		label = "Ability Dev Mode",
		help = "Gates the dev equip swap (server). Default ON while iterating.",
		defaultOn = true,
	},

	{ kind = "header", label = "HUD" },
	{
		kind = "toggle",
		attr = "MobileHudForce",
		label = "Force Mobile HUD",
		help = "Show the touch HUD on any device (live; off = device default).",
		defaultOn = false,
	},

	{ kind = "header", label = "KART VIZ" },
	{
		kind = "toggle",
		attr = "Kart_HitboxViz",
		label = "Hitbox Viz",
		help = "Green OBB = the contact box the integrator uses (own kart only). [H]",
		defaultOn = false,
	},
	{
		kind = "toggle",
		attr = "Kart_GroundY",
		label = "Ground-Y Debug",
		help = "Raw vs smoothed resting Y, filter err/tau, kart Y. [P]",
		defaultOn = false,
	},
	{
		kind = "toggle",
		attr = "Kart_Viz",
		label = "Contact Viz (arrows)",
		help = "3D wall arrows + classified contact spheres. [X]",
		defaultOn = false,
	},
	{
		kind = "toggle",
		attr = "Kart_WallViz",
		label = "Solver Viz (sweep box)",
		help = "Collide-and-slide: swept wall volume, motion (x10), hit normals (green=walkable red=wall cyan=ceiling), orange=depenetration.",
		defaultOn = false,
	},

	{ kind = "header", label = "KART LOGS" },
	{
		kind = "toggle",
		attr = "Kart_STOP_LOG",
		label = "Stop Log",
		help = "Logs when velocity drops >0.5/tick + reason. THE stuck-kart one.",
		defaultOn = false,
	},
	{
		kind = "toggle",
		attr = "Kart_WALL_LOG",
		label = "Wall Log",
		help = "Per-tick wall-contact diagnostics in the integrator.",
		defaultOn = false,
	},
	{
		kind = "toggle",
		attr = "Kart_OVERLAP_LOG",
		label = "Overlap Log",
		help = "Overlap-stuck warnings (integrator + wallcast).",
		defaultOn = false,
	},
	{
		kind = "toggle",
		attr = "Kart_WALLHIT_LOG",
		label = "Wall-Hit Log",
		help = "Wallcast.sweep hit prints (full path + class) and red-highlights the blocker with a nameplate. THE one for invisible walls.",
		defaultOn = false,
	},
	{
		kind = "toggle",
		attr = "Kart_COLLIDE_LOG",
		label = "Collision Debug",
		help = "One line per NEW thing you hit (wall or kart) with its group/anchored/transparency, plus a red outline on it. Same toggle as the admin panel's Kart > Collision Debug; needs no LogVerbose.",
		defaultOn = false,
	},
	{
		kind = "toggle",
		attr = "Kart_AIR_LOG",
		label = "Air Log",
		help = "Airborne momentum trace: takeoff/landing/wall re-aims + loud [AIR-FLIP] warns on direction changes. THE one for mid-air direction switches.",
		defaultOn = false,
	},
	{
		kind = "toggle",
		attr = "Kart_CollisionLog",
		label = "Collision Log",
		help = "Kart-vs-kart collision prints (server + client views).",
		defaultOn = false,
	},
	{
		kind = "toggle",
		attr = "Kart_BounceLog",
		label = "Bounce Log",
		help = "Wall-bounce impulse prints (WallBounce / KartContact).",
		defaultOn = false,
	},
	{
		kind = "toggle",
		attr = "Kart_ContactLog",
		label = "Contact Log",
		help = "Remote contact provider trigger prints.",
		defaultOn = false,
	},
	{
		kind = "toggle",
		attr = "Kart_DriftLog",
		label = "Drift Log",
		help = "Throttled drift-state prints in KartFX.",
		defaultOn = false,
	},
	{
		kind = "toggle",
		attr = "Kart_WallRideLog",
		label = "Wall-Ride Log",
		help = "Wall-ride state prints (KartStepShared).",
		defaultOn = false,
	},

	{ kind = "header", label = "NETCODE" },
	{
		kind = "toggle",
		attr = "Kart_ServerWriteBody",
		label = "Server Writes Body",
		help = "Server authoritatively writes kart Body CFrame. Absent/OFF = default.",
		defaultOn = false,
	},

	{ kind = "header", label = "TUNING NUMBERS" },
	{
		kind = "note",
		label = "Kart stats are spawn-frozen",
		help = "Kart/Tuning.luau + KartConfigs are table.freeze()d and baked into each "
			.. "kart at spawn (resolveForModel). Editing a kart/physics number can only "
			.. "apply on the NEXT spawn -- there's no live override, so it's not exposed "
			.. "here. Edit the source + respawn.",
	},
}

local ROW_H = 46
local SECTION_H = 26

local function buildToggleRow(parent: Instance, spec: ToggleSpec, order: number)
	local row = Instance.new("Frame")
	row.Name = "Row_" .. spec.attr
	row.Size = UDim2.new(1, 0, 0, ROW_H)
	row.BackgroundColor3 = CARD
	row.BackgroundTransparency = 0.2
	row.BorderSizePixel = 0
	row.LayoutOrder = order
	row.Parent = parent
	makeRounded(row, 8)

	local label = Instance.new("TextLabel")
	label.Size = UDim2.new(1, -96, 0, 20)
	label.Position = UDim2.new(0, 12, 0, 5)
	label.BackgroundTransparency = 1
	label.Text = spec.label
	label.Font = Enum.Font.GothamBold
	label.TextSize = 14
	label.TextXAlignment = Enum.TextXAlignment.Left
	label.TextColor3 = TEXT
	label.Parent = row

	local help = Instance.new("TextLabel")
	help.Size = UDim2.new(1, -96, 0, 16)
	help.Position = UDim2.new(0, 12, 0, 25)
	help.BackgroundTransparency = 1
	help.Text = spec.help
	help.Font = Enum.Font.Gotham
	help.TextSize = 11
	help.TextXAlignment = Enum.TextXAlignment.Left
	help.TextTruncate = Enum.TextTruncate.AtEnd
	help.TextColor3 = SUBTLE
	help.Parent = row

	local pill = Instance.new("TextButton")
	pill.Name = "Toggle"
	pill.AnchorPoint = Vector2.new(1, 0.5)
	pill.Position = UDim2.new(1, -12, 0.5, 0)
	pill.Size = UDim2.new(0, 64, 0, 28)
	pill.BorderSizePixel = 0
	pill.Font = Enum.Font.GothamBold
	pill.TextSize = 13
	pill.AutoButtonColor = false
	pill.Parent = row
	makeRounded(pill, 7)

	local function paint(on: boolean)
		pill.Text = if on then "ON" else "OFF"
		pill.BackgroundColor3 = if on then GREEN else Color3.fromRGB(45, 48, 64)
		pill.TextColor3 = if on then Color3.fromRGB(10, 24, 14) else SUBTLE
	end

	paint(readBool(spec.attr, spec.defaultOn))
	pill.Activated:Connect(function()
		local nextOn = not readBool(spec.attr, spec.defaultOn)
		Workspace:SetAttribute(spec.attr, nextOn)
		paint(nextOn)
	end)

	-- Keep in sync if something else flips the attribute (e.g. the H/P/X hotkeys).
	Workspace:GetAttributeChangedSignal(spec.attr):Connect(function()
		paint(readBool(spec.attr, spec.defaultOn))
	end)
end

local function buildNumberRow(parent: Instance, spec: NumberSpec, order: number)
	local row = Instance.new("Frame")
	row.Name = "Row_" .. spec.attr
	row.Size = UDim2.new(1, 0, 0, ROW_H)
	row.BackgroundColor3 = CARD
	row.BackgroundTransparency = 0.2
	row.BorderSizePixel = 0
	row.LayoutOrder = order
	row.Parent = parent
	makeRounded(row, 8)

	local label = Instance.new("TextLabel")
	label.Size = UDim2.new(1, -150, 0, 20)
	label.Position = UDim2.new(0, 12, 0, 5)
	label.BackgroundTransparency = 1
	label.Text = spec.label
	label.Font = Enum.Font.GothamBold
	label.TextSize = 14
	label.TextXAlignment = Enum.TextXAlignment.Left
	label.TextColor3 = TEXT
	label.Parent = row

	local help = Instance.new("TextLabel")
	help.Size = UDim2.new(1, -150, 0, 16)
	help.Position = UDim2.new(0, 12, 0, 25)
	help.BackgroundTransparency = 1
	help.Text = spec.help
	help.Font = Enum.Font.Gotham
	help.TextSize = 11
	help.TextXAlignment = Enum.TextXAlignment.Left
	help.TextTruncate = Enum.TextTruncate.AtEnd
	help.TextColor3 = SUBTLE
	help.Parent = row

	local box = Instance.new("TextBox")
	box.Name = "Value"
	box.AnchorPoint = Vector2.new(1, 0.5)
	box.Position = UDim2.new(1, -46, 0.5, 0)
	box.Size = UDim2.new(0, 52, 0, 28)
	box.BackgroundColor3 = Color3.fromRGB(18, 19, 27)
	box.BorderSizePixel = 0
	box.Font = Enum.Font.GothamBold
	box.TextSize = 13
	box.TextColor3 = CYAN
	box.ClearTextOnFocus = false
	box.Parent = row
	makeRounded(box, 7)
	makeStroke(box, 1, STROKE)

	local function fmt(v: number): string
		return string.format("%." .. tostring(spec.decimals) .. "f", v)
	end

	local function applyValue(v: number)
		local clamped = math.clamp(v, spec.min, spec.max)
		Workspace:SetAttribute(spec.attr, clamped)
		box.Text = fmt(clamped)
	end

	local function makeStepBtn(name: string, glyph: string, xRight: number): TextButton
		local b = Instance.new("TextButton")
		b.Name = name
		b.AnchorPoint = Vector2.new(1, 0.5)
		b.Position = UDim2.new(1, xRight, 0.5, 0)
		b.Size = UDim2.new(0, 26, 0, 28)
		b.BackgroundColor3 = Color3.fromRGB(45, 48, 64)
		b.BorderSizePixel = 0
		b.Text = glyph
		b.Font = Enum.Font.GothamBold
		b.TextSize = 18
		b.TextColor3 = TEXT
		b.AutoButtonColor = true
		b.Parent = row
		makeRounded(b, 7)
		return b
	end

	local plus = makeStepBtn("Plus", "+", -12)
	local minus = makeStepBtn("Minus", "-", -102)

	box.Text = fmt(readNumber(spec.attr, spec.default))

	plus.Activated:Connect(function()
		applyValue(readNumber(spec.attr, spec.default) + spec.step)
	end)
	minus.Activated:Connect(function()
		applyValue(readNumber(spec.attr, spec.default) - spec.step)
	end)
	box.FocusLost:Connect(function()
		local typed = tonumber(box.Text)
		if typed then
			applyValue(typed)
		else
			box.Text = fmt(readNumber(spec.attr, spec.default))
		end
	end)

	Workspace:GetAttributeChangedSignal(spec.attr):Connect(function()
		if not box:IsFocused() then
			box.Text = fmt(readNumber(spec.attr, spec.default))
		end
	end)
end

local function buildHeaderRow(parent: Instance, spec: HeaderSpec, order: number)
	local h = Instance.new("TextLabel")
	h.Name = "Header_" .. spec.label
	h.Size = UDim2.new(1, 0, 0, SECTION_H)
	h.BackgroundTransparency = 1
	h.Text = spec.label
	h.Font = Enum.Font.GothamBold
	h.TextSize = 12
	h.TextXAlignment = Enum.TextXAlignment.Left
	h.TextColor3 = CYAN
	h.LayoutOrder = order
	h.Parent = parent
end

local function buildNoteRow(parent: Instance, spec: NoteSpec, order: number)
	local row = Instance.new("Frame")
	row.Name = "Note"
	row.Size = UDim2.new(1, 0, 0, 78)
	row.BackgroundColor3 = Color3.fromRGB(40, 30, 18)
	row.BackgroundTransparency = 0.25
	row.BorderSizePixel = 0
	row.LayoutOrder = order
	row.Parent = parent
	makeRounded(row, 8)
	makeStroke(row, 1, Color3.fromRGB(120, 95, 40))

	local label = Instance.new("TextLabel")
	label.Size = UDim2.new(1, -20, 0, 18)
	label.Position = UDim2.new(0, 10, 0, 6)
	label.BackgroundTransparency = 1
	label.Text = "! " .. spec.label
	label.Font = Enum.Font.GothamBold
	label.TextSize = 13
	label.TextXAlignment = Enum.TextXAlignment.Left
	label.TextColor3 = Color3.fromRGB(251, 191, 36)
	label.Parent = row

	local body = Instance.new("TextLabel")
	body.Size = UDim2.new(1, -20, 1, -28)
	body.Position = UDim2.new(0, 10, 0, 26)
	body.BackgroundTransparency = 1
	body.Text = spec.help
	body.Font = Enum.Font.Gotham
	body.TextSize = 11
	body.TextXAlignment = Enum.TextXAlignment.Left
	body.TextYAlignment = Enum.TextYAlignment.Top
	body.TextWrapped = true
	body.TextColor3 = SUBTLE
	body.Parent = row
end

local function build(gui: ScreenGui)
	local window = Instance.new("Frame")
	window.Name = "StatsWindow"
	window.AnchorPoint = Vector2.new(0, 0)
	window.Position = UDim2.new(0, 16, 0, 70)
	window.Size = UDim2.new(0, 360, 0, 520)
	window.BackgroundColor3 = BG
	window.BackgroundTransparency = 0.05
	window.BorderSizePixel = 0
	window.Parent = gui
	makeRounded(window, 14)
	makeStroke(window, 1.5, STROKE)

	local title = Instance.new("TextLabel")
	title.Name = "Title"
	title.Size = UDim2.new(1, -24, 0, 24)
	title.Position = UDim2.new(0, 14, 0, 12)
	title.BackgroundTransparency = 1
	title.Text = "Stats / Tuning  (dev)"
	title.Font = Enum.Font.GothamBold
	title.TextSize = 17
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.TextColor3 = TEXT
	title.Parent = window

	local subtitle = Instance.new("TextLabel")
	subtitle.Size = UDim2.new(1, -24, 0, 16)
	subtitle.Position = UDim2.new(0, 14, 0, 36)
	subtitle.BackgroundTransparency = 1
	subtitle.Text = "Live dev workspace attributes -- O to close"
	subtitle.Font = Enum.Font.Gotham
	subtitle.TextSize = 11
	subtitle.TextXAlignment = Enum.TextXAlignment.Left
	subtitle.TextColor3 = SUBTLE
	subtitle.Parent = window

	local scroll = Instance.new("ScrollingFrame")
	scroll.Name = "Rows"
	scroll.Position = UDim2.new(0, 12, 0, 60)
	scroll.Size = UDim2.new(1, -24, 1, -72)
	scroll.BackgroundColor3 = PANEL
	scroll.BackgroundTransparency = 0.35
	scroll.BorderSizePixel = 0
	scroll.ScrollBarThickness = 5
	scroll.ScrollBarImageColor3 = STROKE
	scroll.CanvasSize = UDim2.new(0, 0, 0, 0)
	scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
	scroll.Parent = window
	makeRounded(scroll, 10)

	local pad = Instance.new("UIPadding")
	pad.PaddingTop = UDim.new(0, 8)
	pad.PaddingBottom = UDim.new(0, 8)
	pad.PaddingLeft = UDim.new(0, 8)
	pad.PaddingRight = UDim.new(0, 8)
	pad.Parent = scroll

	local listLayout = Instance.new("UIListLayout")
	listLayout.SortOrder = Enum.SortOrder.LayoutOrder
	listLayout.Padding = UDim.new(0, 6)
	listLayout.Parent = scroll

	for i, spec in ROWS do
		if spec.kind == "toggle" then
			buildToggleRow(scroll, spec, i)
		elseif spec.kind == "number" then
			buildNumberRow(scroll, spec, i)
		elseif spec.kind == "header" then
			buildHeaderRow(scroll, spec, i)
		elseif spec.kind == "note" then
			buildNoteRow(scroll, spec, i)
		end
	end
end

-- Register as a managed menu; MenuManager owns the O hotkey, the X close key, and exclusivity.
function StatsMenu.attach()
	if not Players.LocalPlayer or not RunService:IsStudio() then
		return
	end
	MenuManager.register(MENU_ID, {
		key = TOGGLE_KEY,
		group = "panel",
		displayOrder = 55,
		build = build,
	})
end

function StatsMenu.detach()
	MenuManager.unregister(MENU_ID)
end

return StatsMenu
