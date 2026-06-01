-- Studio plugin — `plugin` is injected by Studio at runtime, so we
-- run without --!strict to avoid type errors on plugin-only globals.
--[[
	Ability Assets Audit — Roblox Studio plugin.

	Adds a toolbar button that opens a panel listing every ability and
	every asset slot it expects. Slots that resolve to an Instance under
	ReplicatedStorage.Shared.AbilityAssets are marked ✓; missing slots
	are marked ✗ so artists can see what still needs authoring.

	Slot data is DERIVED from ability source code at scan time — the
	plugin reads each ability ModuleScript's .Source and greps for
	Assets.get / Assets.spawnVFX / Assets.playSound / Assets.has and
	Traps.loadProp calls. No hand-maintained manifest. The ability list
	itself comes from AbilityConfigs.allIds().

	Installation:
	  1. In Studio, open Plugins → Plugins Folder.
	  2. Copy `AbilityAssetsAudit` into that folder.
	  3. Restart Studio. A toolbar button "Audit Assets" appears.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

type Slot = { path: string, kind: string, note: string }
type AbilityEntry = {
	id: string,
	name: string,
	icon: string,
	description: string,
	cooldown: number?,
	slots: { Slot },
	moduleFound: boolean,
}

local ROOT_NAME = "AbilityAssets"
local ABILITIES_NAME = "Abilities"
local SHARED_NAME = "Shared"

local function getRoot(): Folder?
	local shared = ReplicatedStorage:FindFirstChild(SHARED_NAME)
	if not shared then return nil end
	local root = shared:FindFirstChild(ROOT_NAME)
	return if root and root:IsA("Folder") then root else nil
end

local function getAbilitiesFolder(): Instance?
	local shared = ReplicatedStorage:FindFirstChild(SHARED_NAME)
	if not shared then return nil end
	return shared:FindFirstChild(ABILITIES_NAME)
end

local function resolve(root, abilityId, path)
	local cur = root:FindFirstChild(abilityId)
	if not cur then return nil end
	for segment in string.gmatch(path, "[^/]+") do
		local nxt = cur:FindFirstChild(segment)
		if not nxt then return nil end
		cur = nxt
	end
	return cur
end

-- Classify a slot path into VFX / Sound / Model / Other.
local function classify(path: string): string
	if path:sub(1, 4) == "VFX/" then return "VFX" end
	if path:sub(1, 7) == "Sounds/" then return "Sound" end
	if path:sub(1, 7) == "Models/" then return "Model" end
	return "Other"
end

-- Derive the set of asset slots an ability references by greping its
-- ModuleScript .Source for Assets.* / Traps.loadProp calls. Tolerant of
-- whitespace variations; single-line calls only.
local function deriveSlotsForAbility(abilityId: string, abilitiesFolder: Instance?): { Slot }
	if not abilitiesFolder then return {} end
	local module = abilitiesFolder:FindFirstChild(abilityId)
	if not module or not module:IsA("ModuleScript") then return {} end

	local ok, source = pcall(function() return module.Source end)
	if not ok or type(source) ~= "string" then return {} end

	local seen: { [string]: Slot } = {}
	local function add(path: string, kind: string, note: string)
		if seen[path] then return end
		seen[path] = { path = path, kind = kind, note = note }
	end

	-- Lua patterns: %s* = optional whitespace, %( escapes paren. Match
	-- the ability id literally to scope to this module's own calls.
	local idEscaped = string.gsub(abilityId, "([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1")

	-- Assets.spawnVFX("ID", "Name", ...) -> path = "VFX/Name"
	local pSpawnVFX = 'Assets%s*%.%s*spawnVFX%s*%(%s*"' .. idEscaped .. '"%s*,%s*"([^"]+)"'
	for name in string.gmatch(source, pSpawnVFX) do
		add("VFX/" .. name, "VFX", "Used in Assets.spawnVFX call")
	end

	-- Assets.playSound("ID", "Name", ...) -> path = "Sounds/Name"
	local pPlaySound = 'Assets%s*%.%s*playSound%s*%(%s*"' .. idEscaped .. '"%s*,%s*"([^"]+)"'
	for name in string.gmatch(source, pPlaySound) do
		add("Sounds/" .. name, "Sound", "Used in Assets.playSound call")
	end

	-- Assets.get("ID", "Path/Sub", ...) -> full path
	local pGet = 'Assets%s*%.%s*get%s*%(%s*"' .. idEscaped .. '"%s*,%s*"([^"]+)"'
	for path in string.gmatch(source, pGet) do
		add(path, classify(path), "Used in Assets.get call")
	end

	-- Assets.has("ID", "Path/Sub")
	local pHas = 'Assets%s*%.%s*has%s*%(%s*"' .. idEscaped .. '"%s*,%s*"([^"]+)"'
	for path in string.gmatch(source, pHas) do
		add(path, classify(path), "Probed via Assets.has")
	end

	-- Traps.loadProp("ID", "Models/Name", ...)
	local pLoadProp = 'Traps%s*%.%s*loadProp%s*%(%s*"' .. idEscaped .. '"%s*,%s*"([^"]+)"'
	for path in string.gmatch(source, pLoadProp) do
		add(path, classify(path), "Loaded via Traps.loadProp")
	end

	-- Flatten + sort by kind then path so the UI is stable.
	local list: { Slot } = {}
	for _, slot in seen do table.insert(list, slot) end
	local kindOrder = { Model = 1, VFX = 2, Sound = 3, Other = 4 }
	table.sort(list, function(a, b)
		local ka = kindOrder[a.kind] or 99
		local kb = kindOrder[b.kind] or 99
		if ka ~= kb then return ka < kb end
		return a.path < b.path
	end)
	return list
end

-- Load AbilityConfigs once; pcall in case the plugin is opened before
-- the project is synced, so we degrade gracefully.
local function loadAbilityConfigs()
	local shared = ReplicatedStorage:FindFirstChild(SHARED_NAME)
	if not shared then return nil end
	local mod = shared:FindFirstChild(ABILITIES_NAME)
	if not mod or not mod:IsA("ModuleScript") then return nil end
	local ok, result = pcall(require, mod)
	if not ok then
		warn("[AbilityAssetsAudit] failed to require AbilityConfigs:", result)
		return nil
	end
	return result
end

-- Build the live entry list — abilities driven by AbilityConfigs.allIds(),
-- slots derived by static analysis of each module's source.
local function buildEntries(): { AbilityEntry }
	local cfg = loadAbilityConfigs()
	local abilitiesFolder = getAbilitiesFolder()
	local entries: { AbilityEntry } = {}

	if not cfg or type(cfg.allIds) ~= "function" then return entries end

	local ids = cfg.allIds()
	for _, id in ids do
		local desc = if type(cfg.get) == "function" then cfg.get(id) else nil
		local slots = deriveSlotsForAbility(id, abilitiesFolder)
		local module = abilitiesFolder and abilitiesFolder:FindFirstChild(id)
		table.insert(entries, {
			id = id,
			name = if desc and desc.Name then desc.Name else id,
			icon = if desc and desc.Icon then desc.Icon else "",
			description = if desc and desc.Description then desc.Description else "",
			cooldown = if desc then desc.Cooldown else nil,
			slots = slots,
			moduleFound = module ~= nil and module:IsA("ModuleScript"),
		})
	end
	return entries
end

-- Walk an asset and produce a short multi-line summary describing what
-- it actually contains. Used by the expand-row to give artists a quick
-- sanity check without opening the Properties panel.
local function describe(inst)
	if not inst then return "" end
	local lines = {}
	table.insert(lines, "Class: " .. inst.ClassName)

	if inst:IsA("BasePart") then
		local s = inst.Size
		table.insert(lines, string.format("Size: (%.1f, %.1f, %.1f)", s.X, s.Y, s.Z))
		table.insert(lines, "Material: " .. tostring(inst.Material.Name))
		table.insert(lines, string.format("Anchored: %s   CanCollide: %s",
			tostring(inst.Anchored), tostring(inst.CanCollide)))
	elseif inst:IsA("Sound") then
		table.insert(lines, "SoundId: " .. tostring(inst.SoundId))
		if inst.TimeLength and inst.TimeLength > 0 then
			table.insert(lines, string.format("Length: %.2fs   Looped: %s   Volume: %.2f",
				inst.TimeLength, tostring(inst.Looped), inst.Volume))
		else
			table.insert(lines, string.format("Looped: %s   Volume: %.2f",
				tostring(inst.Looped), inst.Volume))
		end
	elseif inst:IsA("ParticleEmitter") then
		local lt = inst.Lifetime
		table.insert(lines, string.format("Rate: %.1f   Lifetime: %.2f–%.2f",
			inst.Rate, lt.Min, lt.Max))
		table.insert(lines, "Texture: " .. (#inst.Texture > 0 and inst.Texture or "—"))
	elseif inst:IsA("Beam") then
		table.insert(lines, string.format("Width: %.2f → %.2f   Segments: %d",
			inst.Width0, inst.Width1, inst.Segments))
	elseif inst:IsA("Attachment") then
		local p = inst.Position
		table.insert(lines, string.format("Position: (%.1f, %.1f, %.1f)", p.X, p.Y, p.Z))
	end

	-- Component census across descendants — abilities VFX usually live
	-- as PE/Beam/Trail/Sound children of a Part rig.
	local counts = { BasePart = 0, ParticleEmitter = 0, Beam = 0, Trail = 0, Sound = 0, Light = 0, Attachment = 0 }
	for _, d in inst:GetDescendants() do
		if d:IsA("BasePart") then counts.BasePart += 1
		elseif d:IsA("ParticleEmitter") then counts.ParticleEmitter += 1
		elseif d:IsA("Beam") then counts.Beam += 1
		elseif d:IsA("Trail") then counts.Trail += 1
		elseif d:IsA("Sound") then counts.Sound += 1
		elseif d:IsA("Light") then counts.Light += 1
		elseif d:IsA("Attachment") then counts.Attachment += 1
		end
	end
	local components = {}
	if counts.BasePart > 0 then table.insert(components, counts.BasePart .. " BasePart") end
	if counts.ParticleEmitter > 0 then table.insert(components, counts.ParticleEmitter .. " PE") end
	if counts.Beam > 0 then table.insert(components, counts.Beam .. " Beam") end
	if counts.Trail > 0 then table.insert(components, counts.Trail .. " Trail") end
	if counts.Sound > 0 then table.insert(components, counts.Sound .. " Sound") end
	if counts.Light > 0 then table.insert(components, counts.Light .. " Light") end
	if counts.Attachment > 0 then table.insert(components, counts.Attachment .. " Att") end
	if #components > 0 then
		table.insert(lines, "Contents: " .. table.concat(components, ", "))
	end

	-- For Models flag missing PrimaryPart so PivotTo / loadProp work.
	if inst:IsA("Model") and not inst.PrimaryPart then
		table.insert(lines, "⚠ No PrimaryPart set (PivotTo will be a no-op)")
	end

	return table.concat(lines, "\n")
end

local toolbar = plugin:CreateToolbar("Ability Assets")
local button = toolbar:CreateButton("Audit", "Audit AbilityAssets slots", "rbxasset://textures/AnimationEditor/icon_eye_off@2x.png")
button.ClickableWhenViewportHidden = true

local widgetInfo = DockWidgetPluginGuiInfo.new(
	Enum.InitialDockState.Right, false, false, 380, 600, 280, 400
)
local widget = plugin:CreateDockWidgetPluginGui("AbilityAssetsAudit", widgetInfo)
widget.Title = "Ability Assets Audit"
widget.Name = "AbilityAssetsAudit"

-- Build UI ------------------------------------------------------------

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
title.Text = "Ability Assets Audit"
title.Font = Enum.Font.GothamBold
title.TextSize = 15
title.TextColor3 = Color3.fromRGB(240, 240, 240)
title.TextXAlignment = Enum.TextXAlignment.Left
title.Parent = header

local subtitle = Instance.new("TextLabel")
subtitle.Size = UDim2.new(1, -24, 0, 14)
subtitle.Position = UDim2.new(0, 12, 0, 24)
subtitle.BackgroundTransparency = 1
subtitle.Text = "Slots derived from ability source code"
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
	game:GetService("Selection"):Set({ inst })
end

local function render()
	clearScroll()
	local rootFolder = getRoot()
	local entries = buildEntries()
	local totalSlots = 0
	local filledSlots = 0

	if #entries == 0 then
		local warn = Instance.new("TextLabel")
		warn.Size = UDim2.new(1, -16, 0, 80)
		warn.Position = UDim2.new(0, 8, 0, 0)
		warn.BackgroundTransparency = 1
		warn.TextWrapped = true
		warn.Font = Enum.Font.Gotham
		warn.TextSize = 13
		warn.TextColor3 = Color3.fromRGB(255, 180, 100)
		warn.Text = "Could not load AbilityConfigs. Make sure ReplicatedStorage.Shared.Abilities exists and sync your project (Rojo)."
		warn.LayoutOrder = 0
		warn.Parent = scrolling
		summary.Text = "—"
		return
	end

	if not rootFolder then
		local warn = Instance.new("TextLabel")
		warn.Size = UDim2.new(1, -16, 0, 60)
		warn.Position = UDim2.new(0, 8, 0, 0)
		warn.BackgroundTransparency = 1
		warn.TextWrapped = true
		warn.Font = Enum.Font.Gotham
		warn.TextSize = 12
		warn.TextColor3 = Color3.fromRGB(255, 180, 100)
		warn.Text = "ReplicatedStorage.Shared.AbilityAssets not found. All slots will show as missing."
		warn.LayoutOrder = 0
		warn.Parent = scrolling
	end

	for idx, entry in entries do
		local section = Instance.new("Frame")
		section.Size = UDim2.new(1, -16, 0, 0)
		section.AutomaticSize = Enum.AutomaticSize.Y
		section.BackgroundColor3 = Color3.fromRGB(38, 38, 42)
		section.BorderSizePixel = 0
		section.Position = UDim2.new(0, 8, 0, 0)
		section.LayoutOrder = idx + 1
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

		local hdr = Instance.new("TextButton")
		hdr.Size = UDim2.new(1, 0, 0, 22)
		hdr.BackgroundTransparency = 1
		hdr.Font = Enum.Font.GothamBold
		hdr.TextSize = 14
		hdr.TextXAlignment = Enum.TextXAlignment.Left
		hdr.TextColor3 = Color3.fromRGB(255, 255, 255)
		hdr.Text = entry.id
		hdr.LayoutOrder = 0
		hdr.AutoButtonColor = false
		hdr.Parent = section

		-- Meta row: cooldown + description (truncated).
		local metaParts = {}
		if entry.cooldown then
			table.insert(metaParts, string.format("CD %.1fs", entry.cooldown))
		end
		if not entry.moduleFound then
			table.insert(metaParts, "[no module]")
		end
		if #entry.slots == 0 and entry.moduleFound then
			table.insert(metaParts, "no slots derived — procedural only")
		end
		local metaText = if #metaParts > 0 then table.concat(metaParts, "  •  ") else ""
		local descText = entry.description or ""
		if #descText > 0 then
			if #metaText > 0 then
				metaText = metaText .. "  —  " .. descText
			else
				metaText = descText
			end
		end
		if #metaText > 0 then
			local meta = Instance.new("TextLabel")
			meta.Size = UDim2.new(1, 0, 0, 14)
			meta.BackgroundTransparency = 1
			meta.Font = Enum.Font.Gotham
			meta.TextSize = 11
			meta.TextColor3 = Color3.fromRGB(160, 160, 170)
			meta.TextXAlignment = Enum.TextXAlignment.Left
			meta.TextTruncate = Enum.TextTruncate.AtEnd
			meta.Text = metaText
			meta.LayoutOrder = 1
			meta.Parent = section
		end

		local sectionFilled = 0
		local sectionTotal = #entry.slots
		local abilityFolder = if rootFolder then rootFolder:FindFirstChild(entry.id) else nil

		hdr.MouseButton1Click:Connect(function()
			if abilityFolder then selectInExplorer(abilityFolder) end
		end)

		for slotIdx, slot in entry.slots do
			totalSlots += 1
			local resolved = if rootFolder and abilityFolder ~= nil then resolve(rootFolder, entry.id, slot.path) else nil
			local present = resolved ~= nil
			if present then
				sectionFilled += 1
				filledSlots += 1
			end

			-- Each slot is a wrapper that hosts: a header row (chevron +
			-- text + jump button) and an optional detail panel that
			-- toggles open with a description of the asset.
			local wrapper = Instance.new("Frame")
			wrapper.Size = UDim2.new(1, 0, 0, 0)
			wrapper.AutomaticSize = Enum.AutomaticSize.Y
			wrapper.BackgroundTransparency = 1
			wrapper.LayoutOrder = slotIdx + 10
			wrapper.Parent = section
			local wLayout = Instance.new("UIListLayout")
			wLayout.SortOrder = Enum.SortOrder.LayoutOrder
			wLayout.Parent = wrapper

			local row = Instance.new("Frame")
			row.Size = UDim2.new(1, 0, 0, 20)
			row.BackgroundTransparency = 1
			row.LayoutOrder = 0
			row.Parent = wrapper

			local chevron = Instance.new("TextButton")
			chevron.Size = UDim2.new(0, 16, 0, 18)
			chevron.Position = UDim2.new(0, 0, 0, 1)
			chevron.BackgroundTransparency = 1
			chevron.AutoButtonColor = false
			chevron.Font = Enum.Font.GothamBold
			chevron.TextSize = 12
			chevron.TextColor3 = Color3.fromRGB(180, 180, 180)
			chevron.Text = if present then "▸" else " "
			chevron.Active = present
			chevron.Parent = row

			local label = Instance.new("TextButton")
			label.Size = UDim2.new(1, -50, 0, 18)
			label.Position = UDim2.new(0, 18, 0, 1)
			label.BackgroundTransparency = 1
			label.AutoButtonColor = false
			label.Font = Enum.Font.Code
			label.TextSize = 12
			label.TextXAlignment = Enum.TextXAlignment.Left
			label.Text = string.format(
				"%s  %-22s  %s",
				if present then "✓" else "✗",
				slot.path,
				slot.note
			)
			label.TextColor3 = if present
				then Color3.fromRGB(120, 220, 120)
				else Color3.fromRGB(220, 110, 110)
			label.Parent = row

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

			local detail = nil
			local function buildDetail()
				if detail then return end
				if not resolved then return end
				detail = Instance.new("TextLabel")
				detail.Size = UDim2.new(1, -20, 0, 0)
				detail.Position = UDim2.new(0, 20, 0, 0)
				detail.AutomaticSize = Enum.AutomaticSize.Y
				detail.BackgroundColor3 = Color3.fromRGB(28, 28, 30)
				detail.BorderSizePixel = 0
				detail.Font = Enum.Font.Code
				detail.TextSize = 11
				detail.TextColor3 = Color3.fromRGB(200, 200, 200)
				detail.TextXAlignment = Enum.TextXAlignment.Left
				detail.TextYAlignment = Enum.TextYAlignment.Top
				detail.TextWrapped = true
				detail.Text = describe(resolved)
				detail.LayoutOrder = 1
				local dPad = Instance.new("UIPadding")
				dPad.PaddingTop = UDim.new(0, 4)
				dPad.PaddingBottom = UDim.new(0, 4)
				dPad.PaddingLeft = UDim.new(0, 6)
				dPad.PaddingRight = UDim.new(0, 6)
				dPad.Parent = detail
				local dCorner = Instance.new("UICorner")
				dCorner.CornerRadius = UDim.new(0, 3)
				dCorner.Parent = detail
				detail.Parent = wrapper
			end

			local function toggle()
				if not present then return end
				if detail and detail.Visible then
					detail.Visible = false
					chevron.Text = "▸"
				else
					buildDetail()
					if detail then
						detail.Visible = true
						chevron.Text = "▾"
					end
				end
			end

			chevron.MouseButton1Click:Connect(toggle)
			label.MouseButton1Click:Connect(toggle)

			jump.MouseButton1Click:Connect(function()
				if resolved then
					selectInExplorer(resolved)
				elseif abilityFolder then
					selectInExplorer(abilityFolder)
				end
			end)
		end

		-- Header label: emoji + Name + slot count, or 0/0 when no slots derived.
		local iconPrefix = if #entry.icon > 0 then entry.icon .. "  " else ""
		hdr.Text = string.format("%s%s  (%d / %d)", iconPrefix, entry.name, sectionFilled, sectionTotal)
	end

	summary.Text = string.format("%d / %d filled", filledSlots, totalSlots)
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
