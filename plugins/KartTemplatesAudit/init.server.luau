-- Studio plugin — `plugin` is injected by Studio at runtime, so we
-- run without --!strict to avoid type errors on plugin-only globals.
--[[
	Kart Templates Audit — Roblox Studio plugin.

	Adds a toolbar button that opens a panel cross-referencing every
	kart Model under ReplicatedStorage.KartTemplates against the kart
	descriptors registered in ReplicatedStorage.Scripts.Kart.Config.KartConfigs.

	Three row classes:
	  * Template + Config — Model present AND stats registered (healthy).
	  * Template ONLY     — Model present, no stats; spawn will error.
	  * Config   ONLY     — Stats registered, no Model; spawn falls back
	                        to Default with a warn.

	Each row also runs the KartValidator structural checks (Body part,
	PrimaryPart, VehicleSeat, Front/BackMount attachments, bounding-box
	sanity) when the validator module is present.

	Installation:
	  1. In Studio, open Plugins → Plugins Folder.
	  2. Copy `KartTemplatesAudit` into that folder.
	  3. Restart Studio. A toolbar button "Kart Audit" appears.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Selection = game:GetService("Selection")

local TEMPLATES_NAME = "KartTemplates"
local SHARED_NAME = "Scripts"
local KART_NAME = "Kart"
local CONFIGS_NAME = "KartConfigs"
local VALIDATOR_NAME = "KartValidator"

-- Stats fields shown inline under each kart row. Keep the list short —
-- the full Stats table has ~100 fields and would drown the UI.
local STAT_FIELDS = {
	{ key = "Mass",          fmt = "%.2f" },
	{ key = "BaseTopSpeed",  fmt = "%.0f" },
	{ key = "BaseAccel",     fmt = "%.0f" },
	{ key = "BrakeAccel",    fmt = "%.0f" },
}

-- Lookup helpers ------------------------------------------------------

local function getKartFolder(): Instance?
	local shared = ReplicatedStorage:FindFirstChild(SHARED_NAME)
	if not shared then return nil end
	return shared:FindFirstChild(KART_NAME)
end

local function getConfigsModule(): ModuleScript?
	local kart = getKartFolder()
	if not kart then return nil end
	local config = kart:FindFirstChild("Config")
	local mod = config and config:FindFirstChild(CONFIGS_NAME)
	-- KartConfigs is a Folder with init.luau in source, but Rojo syncs
	-- that into a single ModuleScript named "KartConfigs". Support both
	-- forms so the plugin survives different sync states.
	if mod and mod:IsA("ModuleScript") then return mod end
	if mod then
		local init = mod:FindFirstChild("init") or mod:FindFirstChild(CONFIGS_NAME)
		if init and init:IsA("ModuleScript") then return init end
	end
	return nil
end

local function getValidatorModule(): ModuleScript?
	local kart = getKartFolder()
	if not kart then return nil end
	local util = kart:FindFirstChild("Util")
	local mod = util and util:FindFirstChild(VALIDATOR_NAME)
	return if mod and mod:IsA("ModuleScript") then mod else nil
end

local function getTemplatesFolder(): Instance?
	return ReplicatedStorage:FindFirstChild(TEMPLATES_NAME)
end

local function loadKartConfigs()
	local mod = getConfigsModule()
	if not mod then return nil end
	local ok, result = pcall(require, mod)
	if not ok then
		warn("[KartTemplatesAudit] failed to require KartConfigs:", result)
		return nil
	end
	return result
end

local function loadValidator()
	local mod = getValidatorModule()
	if not mod then return nil end
	local ok, result = pcall(require, mod)
	if not ok then
		warn("[KartTemplatesAudit] failed to require KartValidator:", result)
		return nil
	end
	return result
end

-- Resolve a kart descriptor by Id. Falls back to scanning the Catalog
-- if the public API isn't shaped how we expect.
local function descriptorFor(cfg, id: string)
	if not cfg then return nil end
	if type(cfg.descriptorOf) == "function" then
		local ok, desc = pcall(cfg.descriptorOf, id)
		if ok and type(desc) == "table" then return desc end
	end
	return nil
end

-- Pull the full stats table for inline display. We use the raw catalog
-- entry rather than resolveForModel — that requires a Model with a
-- PrimaryPart, and we want stats to render even for config-only rows.
local function statsFor(cfg, id: string)
	if not cfg then return nil end
	-- KartConfigs doesn't expose the raw PerKart row, so probe known
	-- shapes. The descriptor itself only has Id/Name/Description/Icon,
	-- so to get tuning fields we re-resolve when a model is available;
	-- otherwise we fall back to massOf() and the descriptor.
	local out: { [string]: any } = {}
	local desc = descriptorFor(cfg, id)
	if desc then
		for k, v in desc do out[k] = v end
	end
	if type(cfg.massOf) == "function" then
		local ok, m = pcall(cfg.massOf, id)
		if ok and type(m) == "number" then out.Mass = m end
	end
	return out
end

-- Resolve a kart with a real model so we can show the full stats row.
local function resolvedStatsFor(cfg, id: string, model: Model?)
	if not cfg or not model then return nil end
	if type(cfg.resolveForModel) ~= "function" then return nil end
	local ok, stats = pcall(cfg.resolveForModel, id, model)
	if ok and type(stats) == "table" then return stats end
	return nil
end

type ValidationIssue = {
	severity: string,
	code: string,
	message: string,
}

local function validateTemplate(validator, model: Model): { ValidationIssue }?
	if not validator or not model then return nil end
	if type(validator.validate) ~= "function" then return nil end
	local ok, result = pcall(validator.validate, model)
	if not ok or type(result) ~= "table" then return nil end
	local issues = result.issues
	if type(issues) ~= "table" then return nil end
	return issues
end

-- Entry assembly ------------------------------------------------------

type Entry = {
	id: string,
	name: string,
	icon: string,
	description: string,
	template: Model?,
	hasConfig: boolean,
	stats: { [string]: any }?,
	issues: { ValidationIssue }?,
}

local function buildEntries(): ({ Entry }, string?)
	local cfg = loadKartConfigs()
	local validator = loadValidator()
	local templatesFolder = getTemplatesFolder()
	local warning: string? = nil

	if not cfg then
		warning = "Could not load KartConfigs. Make sure ReplicatedStorage.Scripts.Kart.Config.KartConfigs is synced (Rojo)."
	end

	local entries: { Entry } = {}
	local seenIds: { [string]: boolean } = {}

	-- Index templates by Name (kart Id) so we can pair them.
	local templatesById: { [string]: Model } = {}
	if templatesFolder then
		for _, child in templatesFolder:GetChildren() do
			if child:IsA("Model") then
				templatesById[child.Name] = child
			end
		end
	end

	-- Pass 1: every registered kart Id (config rows).
	local ids: { string } = {}
	if cfg and type(cfg.allKartIds) == "function" then
		local ok, list = pcall(cfg.allKartIds)
		if ok and type(list) == "table" then ids = list end
	end

	for _, id in ids do
		if seenIds[id] then continue end
		seenIds[id] = true
		local desc = descriptorFor(cfg, id)
		local template = templatesById[id]
		local stats = resolvedStatsFor(cfg, id, template) or statsFor(cfg, id)
		table.insert(entries, {
			id = id,
			name = if desc and desc.Name then desc.Name else id,
			icon = if desc and desc.Icon then desc.Icon else "",
			description = if desc and desc.Description then desc.Description else "",
			template = template,
			hasConfig = true,
			stats = stats,
			issues = if template then validateTemplate(validator, template) else nil,
		})
	end

	-- Pass 2: every Model in KartTemplates whose Name isn't a known Id
	-- (template-only rows).
	for name, template in templatesById do
		if seenIds[name] then continue end
		seenIds[name] = true
		table.insert(entries, {
			id = name,
			name = name,
			icon = "",
			description = "",
			template = template,
			hasConfig = false,
			stats = nil,
			issues = validateTemplate(validator, template),
		})
	end

	table.sort(entries, function(a, b)
		-- Healthy rows first, then template-only, then config-only, then
		-- alphabetical within each group.
		local function rank(e: Entry): number
			if e.template and e.hasConfig then return 0 end
			if e.template then return 1 end
			return 2
		end
		local ra, rb = rank(a), rank(b)
		if ra ~= rb then return ra < rb end
		return a.id < b.id
	end)

	return entries, warning
end

-- UI infrastructure ---------------------------------------------------

local toolbar = plugin:CreateToolbar("Kart Audit")
local button = toolbar:CreateButton("Audit", "Audit kart templates and configs", "rbxasset://textures/AnimationEditor/icon_eye_off@2x.png")
button.ClickableWhenViewportHidden = true

local widgetInfo = DockWidgetPluginGuiInfo.new(
	Enum.InitialDockState.Right, false, false, 380, 600, 280, 400
)
local widget = plugin:CreateDockWidgetPluginGui("KartTemplatesAudit", widgetInfo)
widget.Title = "Kart Templates Audit"
widget.Name = "KartTemplatesAudit"

local root = Instance.new("Frame")
root.Size = UDim2.new(1, 0, 1, 0)
root.BackgroundColor3 = Color3.fromRGB(30, 30, 32)
root.BorderSizePixel = 0
root.Parent = widget

local header = Instance.new("Frame")
header.Size = UDim2.new(1, 0, 0, 56)
header.BackgroundColor3 = Color3.fromRGB(40, 40, 44)
header.BorderSizePixel = 0
header.Parent = root

local title = Instance.new("TextLabel")
title.Size = UDim2.new(1, -110, 0, 22)
title.Position = UDim2.new(0, 12, 0, 4)
title.BackgroundTransparency = 1
title.Text = "Kart Templates Audit"
title.Font = Enum.Font.GothamBold
title.TextSize = 15
title.TextColor3 = Color3.fromRGB(240, 240, 240)
title.TextXAlignment = Enum.TextXAlignment.Left
title.Parent = header

local subtitle = Instance.new("TextLabel")
subtitle.Size = UDim2.new(1, -24, 0, 14)
subtitle.Position = UDim2.new(0, 12, 0, 24)
subtitle.BackgroundTransparency = 1
subtitle.Text = "Validating kart templates against KartConfigs registry."
subtitle.Font = Enum.Font.GothamItalic
subtitle.TextSize = 10
subtitle.TextColor3 = Color3.fromRGB(140, 180, 220)
subtitle.TextXAlignment = Enum.TextXAlignment.Left
subtitle.Parent = header

local summary = Instance.new("TextLabel")
summary.Size = UDim2.new(0, 100, 0, 22)
summary.Position = UDim2.new(1, -108, 0, 4)
summary.BackgroundTransparency = 1
summary.Font = Enum.Font.Gotham
summary.TextSize = 12
summary.TextColor3 = Color3.fromRGB(180, 180, 180)
summary.TextXAlignment = Enum.TextXAlignment.Right
summary.Parent = header

local refresh = Instance.new("TextButton")
refresh.Size = UDim2.new(0, 70, 0, 24)
refresh.Position = UDim2.new(0, 12, 1, -32)
refresh.BackgroundColor3 = Color3.fromRGB(60, 130, 200)
refresh.Text = "Refresh"
refresh.Font = Enum.Font.GothamBold
refresh.TextSize = 12
refresh.TextColor3 = Color3.fromRGB(255, 255, 255)
refresh.AutoButtonColor = true
refresh.Parent = root
local rCorner = Instance.new("UICorner")
rCorner.CornerRadius = UDim.new(0, 4)
rCorner.Parent = refresh

local scrolling = Instance.new("ScrollingFrame")
scrolling.Position = UDim2.new(0, 0, 0, 60)
scrolling.Size = UDim2.new(1, 0, 1, -92)
scrolling.BackgroundTransparency = 1
scrolling.BorderSizePixel = 0
scrolling.ScrollBarThickness = 6
scrolling.CanvasSize = UDim2.new(0, 0, 0, 0)
scrolling.AutomaticCanvasSize = Enum.AutomaticSize.Y
scrolling.Parent = root

local layout = Instance.new("UIListLayout")
layout.SortOrder = Enum.SortOrder.LayoutOrder
layout.Padding = UDim.new(0, 4)
layout.Parent = scrolling

local function clearScroll()
	for _, c in scrolling:GetChildren() do
		if c:IsA("UIListLayout") then continue end
		c:Destroy()
	end
end

local function selectInExplorer(inst: Instance)
	Selection:Set({ inst })
end

-- Render a single key/value status row (chevron + colored label + Go).
-- Returns the row Frame so callers can chain layout order.
local function makeStatusRow(parent, layoutOrder: number, ok: boolean, text: string, gotoInst: Instance?)
	local row = Instance.new("Frame")
	row.Size = UDim2.new(1, 0, 0, 20)
	row.BackgroundTransparency = 1
	row.LayoutOrder = layoutOrder
	row.Parent = parent

	local label = Instance.new("TextLabel")
	label.Size = UDim2.new(1, -40, 0, 18)
	label.Position = UDim2.new(0, 4, 0, 1)
	label.BackgroundTransparency = 1
	label.Font = Enum.Font.Code
	label.TextSize = 12
	label.TextXAlignment = Enum.TextXAlignment.Left
	label.Text = (if ok then "✓ " else "⚠ ") .. text
	label.TextColor3 = if ok
		then Color3.fromRGB(120, 220, 120)
		else Color3.fromRGB(230, 170, 90)
	label.Parent = row

	if gotoInst then
		local jump = Instance.new("TextButton")
		jump.Size = UDim2.new(0, 28, 0, 16)
		jump.Position = UDim2.new(1, -32, 0, 2)
		jump.BackgroundColor3 = Color3.fromRGB(60, 60, 68)
		jump.AutoButtonColor = true
		jump.Font = Enum.Font.Gotham
		jump.TextSize = 10
		jump.TextColor3 = Color3.fromRGB(220, 220, 220)
		jump.Text = "Go"
		jump.Parent = row
		local jCorner = Instance.new("UICorner")
		jCorner.CornerRadius = UDim.new(0, 3)
		jCorner.Parent = jump
		jump.MouseButton1Click:Connect(function()
			selectInExplorer(gotoInst)
		end)
	end

	return row
end

-- Validator issue codes map onto human-readable check rows. We display
-- the check names the user asked for (Body part, PrimaryPart set, etc.)
-- rather than raw issue codes, so the row reads naturally.
local CHECKS = {
	{ label = "Body part exists",    failCodes = { NoBasePart = true, MissingBody = true, BodyNotAnchored = true } },
	{ label = "PrimaryPart set",     failCodes = { NoPrimaryPart = true } },
	{ label = "VehicleSeat present", failCodes = { NoVehicleSeat = true } },
	{ label = "FrontMount attachment", failCodes = { NoFrontMount = true } },
	{ label = "BackMount attachment",  failCodes = { NoBackMount = true } },
	{ label = "Bounding box non-collapsed", failCodes = { BoundingBoxEmpty = true } },
}

local function renderValidationRows(parent, issues: { ValidationIssue }?, startOrder: number)
	if not issues then
		local row = Instance.new("TextLabel")
		row.Size = UDim2.new(1, 0, 0, 16)
		row.BackgroundTransparency = 1
		row.Font = Enum.Font.GothamItalic
		row.TextSize = 11
		row.TextColor3 = Color3.fromRGB(140, 140, 150)
		row.TextXAlignment = Enum.TextXAlignment.Left
		row.Text = "  (KartValidator not loaded)"
		row.LayoutOrder = startOrder
		row.Parent = parent
		return
	end

	-- Index issues by code for fast lookup.
	local byCode: { [string]: ValidationIssue } = {}
	for _, issue in issues do byCode[issue.code] = issue end

	for i, check in CHECKS do
		local found: ValidationIssue? = nil
		for code in check.failCodes do
			if byCode[code] then
				found = byCode[code]
				break
			end
		end
		local row = Instance.new("TextLabel")
		row.Size = UDim2.new(1, 0, 0, 16)
		row.BackgroundTransparency = 1
		row.Font = Enum.Font.Code
		row.TextSize = 11
		row.TextXAlignment = Enum.TextXAlignment.Left
		row.LayoutOrder = startOrder + i
		row.Parent = parent
		if found then
			row.Text = "  ⚠ " .. check.label .. "  (" .. found.code .. ")"
			row.TextColor3 = if found.severity == "error"
				then Color3.fromRGB(230, 110, 110)
				else Color3.fromRGB(230, 180, 90)
		else
			row.Text = "  ✓ " .. check.label
			row.TextColor3 = Color3.fromRGB(120, 200, 120)
		end
	end

	-- Surface any other issue codes we didn't explicitly map.
	local i = #CHECKS
	for _, issue in issues do
		local known = false
		for _, check in CHECKS do
			if check.failCodes[issue.code] then known = true; break end
		end
		if not known then
			i += 1
			local row = Instance.new("TextLabel")
			row.Size = UDim2.new(1, 0, 0, 16)
			row.BackgroundTransparency = 1
			row.Font = Enum.Font.Code
			row.TextSize = 11
			row.TextXAlignment = Enum.TextXAlignment.Left
			row.TextColor3 = if issue.severity == "error"
				then Color3.fromRGB(230, 110, 110)
				else Color3.fromRGB(220, 180, 100)
			row.Text = "  ⚠ " .. issue.code .. ": " .. issue.message
			row.LayoutOrder = startOrder + i
			row.Parent = parent
		end
	end
end

local function formatStats(stats): string
	if not stats then return "" end
	local parts = {}
	for _, field in STAT_FIELDS do
		local v = stats[field.key]
		if type(v) == "number" then
			table.insert(parts, field.key .. ": " .. string.format(field.fmt, v))
		end
	end
	return table.concat(parts, "   ")
end

-- Track expanded-state per kart Id across re-renders so a Refresh
-- doesn't collapse everything the user just opened.
local expanded: { [string]: boolean } = {}

local function render()
	clearScroll()
	local entries, warning = buildEntries()
	local templatesFolder = getTemplatesFolder()
	local configsModule = getConfigsModule()

	local totalKarts = #entries
	local healthy = 0
	for _, e in entries do
		if e.template and e.hasConfig then healthy += 1 end
	end
	summary.Text = string.format("%d / %d healthy", healthy, totalKarts)

	if warning then
		local warnLabel = Instance.new("TextLabel")
		warnLabel.Size = UDim2.new(1, -16, 0, 40)
		warnLabel.Position = UDim2.new(0, 8, 0, 0)
		warnLabel.BackgroundTransparency = 1
		warnLabel.TextWrapped = true
		warnLabel.Font = Enum.Font.Gotham
		warnLabel.TextSize = 12
		warnLabel.TextColor3 = Color3.fromRGB(255, 180, 100)
		warnLabel.TextXAlignment = Enum.TextXAlignment.Left
		warnLabel.Text = warning
		warnLabel.LayoutOrder = 0
		warnLabel.Parent = scrolling
	end

	if not templatesFolder then
		local label = Instance.new("TextLabel")
		label.Size = UDim2.new(1, -16, 0, 30)
		label.Position = UDim2.new(0, 8, 0, 0)
		label.BackgroundTransparency = 1
		label.TextWrapped = true
		label.Font = Enum.Font.GothamItalic
		label.TextSize = 11
		label.TextColor3 = Color3.fromRGB(220, 170, 90)
		label.TextXAlignment = Enum.TextXAlignment.Left
		label.Text = "ReplicatedStorage.KartTemplates folder not found — all karts will show as config-only."
		label.LayoutOrder = 1
		label.Parent = scrolling
	end

	if #entries == 0 then
		local emptyLabel = Instance.new("TextLabel")
		emptyLabel.Size = UDim2.new(1, -16, 0, 60)
		emptyLabel.Position = UDim2.new(0, 8, 0, 0)
		emptyLabel.BackgroundTransparency = 1
		emptyLabel.TextWrapped = true
		emptyLabel.Font = Enum.Font.Gotham
		emptyLabel.TextSize = 12
		emptyLabel.TextColor3 = Color3.fromRGB(200, 200, 200)
		emptyLabel.TextXAlignment = Enum.TextXAlignment.Left
		emptyLabel.Text = "No kart entries to display. Sync your project (Rojo) and click Refresh."
		emptyLabel.LayoutOrder = 5
		emptyLabel.Parent = scrolling
		return
	end

	for idx, entry in entries do
		local section = Instance.new("Frame")
		section.Size = UDim2.new(1, -16, 0, 0)
		section.AutomaticSize = Enum.AutomaticSize.Y
		section.BackgroundColor3 = Color3.fromRGB(38, 38, 42)
		section.BorderSizePixel = 0
		section.Position = UDim2.new(0, 8, 0, 0)
		section.LayoutOrder = idx + 10
		section.Parent = scrolling
		local corner = Instance.new("UICorner")
		corner.CornerRadius = UDim.new(0, 4)
		corner.Parent = section
		local pad = Instance.new("UIPadding")
		pad.PaddingTop = UDim.new(0, 6)
		pad.PaddingBottom = UDim.new(0, 6)
		pad.PaddingLeft = UDim.new(0, 8)
		pad.PaddingRight = UDim.new(0, 8)
		pad.Parent = section
		local sectLayout = Instance.new("UIListLayout")
		sectLayout.SortOrder = Enum.SortOrder.LayoutOrder
		sectLayout.Padding = UDim.new(0, 2)
		sectLayout.Parent = section

		-- Header summarizes pairing state with a glyph + colored title.
		local statusGlyph: string
		local statusColor: Color3
		if entry.template and entry.hasConfig then
			statusGlyph = "✓"
			statusColor = Color3.fromRGB(120, 220, 120)
		else
			statusGlyph = "⚠"
			statusColor = Color3.fromRGB(230, 180, 90)
		end

		local hdr = Instance.new("TextButton")
		hdr.Size = UDim2.new(1, 0, 0, 22)
		hdr.BackgroundTransparency = 1
		hdr.Font = Enum.Font.GothamBold
		hdr.TextSize = 14
		hdr.TextXAlignment = Enum.TextXAlignment.Left
		hdr.TextColor3 = Color3.fromRGB(255, 255, 255)
		hdr.AutoButtonColor = false
		hdr.LayoutOrder = 0
		hdr.Parent = section

		local isOpen = expanded[entry.id]
		if isOpen == nil then
			-- Default-open kart rows that have something interesting
			-- (problems) so artists see issues without clicking. Healthy
			-- rows start collapsed to reduce visual noise.
			isOpen = not (entry.template and entry.hasConfig)
			expanded[entry.id] = isOpen
		end

		local iconPrefix = if #entry.icon > 0 then entry.icon .. "  " else ""
		local function refreshHdrText()
			local chev = if expanded[entry.id] then "▾" else "▸"
			local kindTag = ""
			if not entry.template then
				kindTag = "  (config only)"
			elseif not entry.hasConfig then
				kindTag = "  (template only — no config)"
			end
			hdr.Text = string.format("%s %s%s%s — %s", chev, iconPrefix, entry.name, kindTag, statusGlyph)
			hdr.TextColor3 = statusColor
		end
		refreshHdrText()

		-- Body holds all detail rows; visibility toggled by header click.
		local body = Instance.new("Frame")
		body.Size = UDim2.new(1, 0, 0, 0)
		body.AutomaticSize = Enum.AutomaticSize.Y
		body.BackgroundTransparency = 1
		body.LayoutOrder = 1
		body.Visible = expanded[entry.id]
		body.Parent = section
		local bodyLayout = Instance.new("UIListLayout")
		bodyLayout.SortOrder = Enum.SortOrder.LayoutOrder
		bodyLayout.Padding = UDim.new(0, 1)
		bodyLayout.Parent = body

		hdr.MouseButton1Click:Connect(function()
			expanded[entry.id] = not expanded[entry.id]
			body.Visible = expanded[entry.id]
			refreshHdrText()
		end)

		-- Template Model row + jump.
		makeStatusRow(
			body, 1,
			entry.template ~= nil,
			"template Model" .. (if entry.template then "" else "  (missing in KartTemplates)"),
			entry.template
		)
		-- Stats registered row + jump to KartConfigs module.
		makeStatusRow(
			body, 2,
			entry.hasConfig,
			"stats registered" .. (if entry.hasConfig then "" else "  (no descriptor in KartConfigs)"),
			configsModule
		)

		-- Stats numbers row, if we have any.
		local statsText = formatStats(entry.stats)
		if #statsText > 0 then
			local statRow = Instance.new("TextLabel")
			statRow.Size = UDim2.new(1, 0, 0, 16)
			statRow.BackgroundTransparency = 1
			statRow.Font = Enum.Font.Code
			statRow.TextSize = 11
			statRow.TextColor3 = Color3.fromRGB(180, 200, 220)
			statRow.TextXAlignment = Enum.TextXAlignment.Left
			statRow.Text = "  " .. statsText
			statRow.LayoutOrder = 3
			statRow.Parent = body
		end

		-- Description (truncated single line) when present.
		if entry.description and #entry.description > 0 then
			local descRow = Instance.new("TextLabel")
			descRow.Size = UDim2.new(1, 0, 0, 14)
			descRow.BackgroundTransparency = 1
			descRow.Font = Enum.Font.GothamItalic
			descRow.TextSize = 11
			descRow.TextColor3 = Color3.fromRGB(150, 150, 160)
			descRow.TextXAlignment = Enum.TextXAlignment.Left
			descRow.TextTruncate = Enum.TextTruncate.AtEnd
			descRow.Text = "  " .. entry.description
			descRow.LayoutOrder = 4
			descRow.Parent = body
		end

		-- Validator structural checks. Only meaningful when a template
		-- exists — config-only rows have nothing to validate.
		if entry.template then
			local divider = Instance.new("Frame")
			divider.Size = UDim2.new(1, -8, 0, 1)
			divider.Position = UDim2.new(0, 4, 0, 0)
			divider.BackgroundColor3 = Color3.fromRGB(60, 60, 68)
			divider.BorderSizePixel = 0
			divider.LayoutOrder = 5
			divider.Parent = body

			renderValidationRows(body, entry.issues, 10)
		end
	end

	-- Footer recap of orphan/missing rows so artists see the bad news
	-- at a glance even when sections are collapsed.
	local orphanTemplates: { Entry } = {}
	local orphanConfigs: { Entry } = {}
	for _, e in entries do
		if e.template and not e.hasConfig then
			table.insert(orphanTemplates, e)
		elseif e.hasConfig and not e.template then
			table.insert(orphanConfigs, e)
		end
	end

	if #orphanTemplates > 0 or #orphanConfigs > 0 then
		local footer = Instance.new("Frame")
		footer.Size = UDim2.new(1, -16, 0, 0)
		footer.AutomaticSize = Enum.AutomaticSize.Y
		footer.BackgroundColor3 = Color3.fromRGB(45, 35, 30)
		footer.BorderSizePixel = 0
		footer.Position = UDim2.new(0, 8, 0, 0)
		footer.LayoutOrder = 9999
		footer.Parent = scrolling
		local fCorner = Instance.new("UICorner")
		fCorner.CornerRadius = UDim.new(0, 4)
		fCorner.Parent = footer
		local fPad = Instance.new("UIPadding")
		fPad.PaddingTop = UDim.new(0, 6)
		fPad.PaddingBottom = UDim.new(0, 6)
		fPad.PaddingLeft = UDim.new(0, 8)
		fPad.PaddingRight = UDim.new(0, 8)
		fPad.Parent = footer
		local fLayout = Instance.new("UIListLayout")
		fLayout.SortOrder = Enum.SortOrder.LayoutOrder
		fLayout.Padding = UDim.new(0, 2)
		fLayout.Parent = footer

		local order = 0
		if #orphanTemplates > 0 then
			order += 1
			local hdr2 = Instance.new("TextLabel")
			hdr2.Size = UDim2.new(1, 0, 0, 18)
			hdr2.BackgroundTransparency = 1
			hdr2.Font = Enum.Font.GothamBold
			hdr2.TextSize = 12
			hdr2.TextColor3 = Color3.fromRGB(230, 180, 90)
			hdr2.TextXAlignment = Enum.TextXAlignment.Left
			hdr2.Text = "Orphan templates (no config):"
			hdr2.LayoutOrder = order
			hdr2.Parent = footer
			for _, e in orphanTemplates do
				order += 1
				makeStatusRow(footer, order, false, "  - " .. e.id, e.template)
			end
		end

		if #orphanConfigs > 0 then
			order += 1
			local spacer = Instance.new("Frame")
			spacer.Size = UDim2.new(1, 0, 0, 4)
			spacer.BackgroundTransparency = 1
			spacer.LayoutOrder = order
			spacer.Parent = footer

			order += 1
			local hdr3 = Instance.new("TextLabel")
			hdr3.Size = UDim2.new(1, 0, 0, 18)
			hdr3.BackgroundTransparency = 1
			hdr3.Font = Enum.Font.GothamBold
			hdr3.TextSize = 12
			hdr3.TextColor3 = Color3.fromRGB(230, 180, 90)
			hdr3.TextXAlignment = Enum.TextXAlignment.Left
			hdr3.Text = "Orphan configs (no template Model):"
			hdr3.LayoutOrder = order
			hdr3.Parent = footer
			for _, e in orphanConfigs do
				order += 1
				makeStatusRow(footer, order, false, "  - " .. e.id, configsModule)
			end
		end
	end
end

refresh.MouseButton1Click:Connect(render)

button.Click:Connect(function()
	widget.Enabled = not widget.Enabled
	if widget.Enabled then render() end
end)

widget:GetPropertyChangedSignal("Enabled"):Connect(function()
	if widget.Enabled then render() end
end)

if widget.Enabled then render() end
