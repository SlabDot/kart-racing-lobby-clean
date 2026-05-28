-- Studio plugin — `plugin` is injected by Studio at runtime, so we
-- run without --!strict to avoid type errors on plugin-only globals.
--[[
	Ability Assets Audit — Roblox Studio plugin.

	Adds a toolbar button that opens a panel listing every ability and
	every asset slot it expects. Slots that resolve to an Instance under
	ReplicatedStorage.Shared.AbilityAssets are marked ✓; missing slots
	are marked ✗ so artists can see what still needs authoring.

	Installation:
	  1. In Studio, open Plugins → Plugins Folder.
	  2. Copy `AbilityAssetsAudit` into that folder.
	  3. Restart Studio. A toolbar button "Audit Assets" appears.

	The manifest below is the source of truth for what each ability
	looks for at runtime. Update it when adding/removing slots from an
	ability module.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

type Slot = { path: string, kind: string, note: string }
type AbilityManifest = { id: string, slots: { Slot } }

local MANIFEST: { AbilityManifest } = {
	{ id = "Invisibility", slots = {
		{ path = "VFX/Shimmer",        kind = "VFX",   note = "Trail attached while invisible" },
		{ path = "VFX/VanishBurst",    kind = "VFX",   note = "Burst on vanish" },
		{ path = "VFX/ReappearBurst",  kind = "VFX",   note = "Burst on reappear" },
		{ path = "Sounds/Vanish",      kind = "Sound", note = "On vanish" },
		{ path = "Sounds/Reappear",    kind = "Sound", note = "On reappear" },
	}},
	{ id = "NitroBoost", slots = {
		{ path = "VFX/Burst",       kind = "VFX",   note = "Ignition flash" },
		{ path = "VFX/FlameTrail",  kind = "VFX",   note = "Flame trail attached during boost" },
		{ path = "Sounds/Ignite",   kind = "Sound", note = "Ignition" },
		{ path = "Sounds/Fizzle",   kind = "Sound", note = "Boost end" },
	}},
	{ id = "Jump", slots = {
		{ path = "VFX/LaunchPuff", kind = "VFX",   note = "Dust at wheels on launch" },
		{ path = "Sounds/Boing",   kind = "Sound", note = "Jump sound" },
	}},
	{ id = "BalloonBoost", slots = {
		{ path = "Models/Balloon",     kind = "Model", note = "Balloon welded above kart" },
		{ path = "VFX/LaunchBurst",    kind = "VFX",   note = "Liftoff burst at ground" },
		{ path = "Sounds/Liftoff",     kind = "Sound", note = "Liftoff sound" },
	}},
	{ id = "Shield", slots = {
		{ path = "VFX/Bubble",     kind = "VFX",   note = "Translucent bubble sphere" },
		{ path = "VFX/Pulse",      kind = "VFX",   note = "Activation pulse" },
		{ path = "VFX/CrackBurst", kind = "VFX",   note = "Shatter on expire" },
		{ path = "Sounds/Raise",   kind = "Sound", note = "On activation" },
		{ path = "Sounds/Break",   kind = "Sound", note = "On expire" },
	}},
	{ id = "MiniMode", slots = {
		{ path = "VFX/Sparkle",      kind = "VFX",   note = "Sustained sparkle while shrunk" },
		{ path = "VFX/ShrinkBurst",  kind = "VFX",   note = "Shrink-in flash" },
		{ path = "VFX/GrowBurst",    kind = "VFX",   note = "Grow-out flash" },
		{ path = "Sounds/Shrink",    kind = "Sound", note = "Shrink-in" },
		{ path = "Sounds/Grow",      kind = "Sound", note = "Grow-out" },
	}},
	{ id = "CloneCar", slots = {
		{ path = "Models/DecoySkin", kind = "Model", note = "Cosmetic decoy skin (optional)" },
		{ path = "VFX/Echo",         kind = "VFX",   note = "Echo trail on each clone" },
		{ path = "VFX/Spawn",        kind = "VFX",   note = "Clone spawn burst" },
		{ path = "VFX/Despawn",      kind = "VFX",   note = "Clone fade burst" },
		{ path = "Sounds/Spawn",     kind = "Sound", note = "Clone spawn" },
		{ path = "Sounds/Despawn",   kind = "Sound", note = "Clone fade" },
	}},
	{ id = "Shockwave", slots = {
		{ path = "VFX/Burst",   kind = "VFX",   note = "Origin flash" },
		{ path = "Sounds/Boom", kind = "Sound", note = "Boom" },
	}},
	{ id = "BlackHole", slots = {
		{ path = "Models/Vortex", kind = "Model", note = "Spinning vortex at spawn" },
		{ path = "Sounds/Hum",    kind = "Sound", note = "Looped ambient hum (set Looped=true)" },
	}},
	{ id = "Magnetizer", slots = {
		{ path = "Models/Magnet", kind = "Model", note = "Magnet prop welded in front of kart" },
		{ path = "Sounds/Chime",  kind = "Sound", note = "Activation chime" },
	}},
	{ id = "SmokeScreen", slots = {
		{ path = "VFX/SmokeCloud", kind = "VFX",   note = "Smoke rig merged with procedural layers" },
		{ path = "Sounds/Hiss",    kind = "Sound", note = "Smoke hiss (optional)" },
	}},
	{ id = "BEWARE", slots = {
		{ path = "VFX/Reticle",      kind = "VFX",   note = "Warning marker over target" },
		{ path = "VFX/DarkPulse",    kind = "VFX",   note = "Wall-touchdown pulse" },
		{ path = "Sounds/Jumpscare", kind = "Sound", note = "Scare sound" },
	}},
	{ id = "FreakyFriday", slots = {
		{ path = "VFX/Swirl",    kind = "VFX",   note = "Swirl at activator AND target" },
		{ path = "Sounds/Chime", kind = "Sound", note = "Swap chime" },
	}},
	{ id = "CutTheBrakes", slots = {
		{ path = "VFX/SkidTrail", kind = "VFX",   note = "Skid trail on victim's rear" },
		{ path = "Sounds/Screech", kind = "Sound", note = "Screech" },
	}},
	{ id = "SlimeThrow", slots = {
		{ path = "Models/Projectile", kind = "Model", note = "In-flight slime ball" },
		{ path = "VFX/Drip",          kind = "VFX",   note = "Drip particles on slimed victim" },
		{ path = "VFX/Splat",         kind = "VFX",   note = "Impact splat" },
		{ path = "Sounds/Throw",      kind = "Sound", note = "On throw" },
		{ path = "Sounds/Splat",      kind = "Sound", note = "On impact" },
	}},
	{ id = "OilSpill", slots = {
		{ path = "Models/Puddle", kind = "Model", note = "Oil puddle prop" },
		{ path = "Sounds/Slip",   kind = "Sound", note = "Slip sound" },
	}},
	{ id = "SpikeStrip", slots = {
		{ path = "Models/Strip",   kind = "Model", note = "Spike strip prop" },
		{ path = "Sounds/TirePop", kind = "Sound", note = "Tire pop" },
	}},
	{ id = "TNTDrop", slots = {
		{ path = "Models/TNTCrate", kind = "Model", note = "TNT crate (optional FuseLabel TextLabel)" },
		{ path = "VFX/Explosion",   kind = "VFX",   note = "Detonation flash + ring" },
		{ path = "Sounds/Boom",     kind = "Sound", note = "Boom" },
	}},
	{ id = "TripMine", slots = {
		{ path = "Models/Mine",   kind = "Model", note = "Mine prop. Beam+Attachments define wire endpoints" },
		{ path = "VFX/Explosion", kind = "VFX",   note = "Mine pop" },
		{ path = "Sounds/Alarm",  kind = "Sound", note = "Alarm" },
	}},
}

local ROOT_NAME = "AbilityAssets"

local function getRoot(): Folder?
	local shared = ReplicatedStorage:FindFirstChild("Shared")
	if not shared then return nil end
	local root = shared:FindFirstChild(ROOT_NAME)
	return if root and root:IsA("Folder") then root else nil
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

local function makeText(parent: Instance, text: string, layoutOrder: number, color: Color3?, bold: boolean?)
	local lbl = Instance.new("TextLabel")
	lbl.BackgroundTransparency = 1
	lbl.Size = UDim2.new(1, -16, 0, 18)
	lbl.Position = UDim2.new(0, 8, 0, 0)
	lbl.TextXAlignment = Enum.TextXAlignment.Left
	lbl.TextYAlignment = Enum.TextYAlignment.Center
	lbl.Font = if bold then Enum.Font.GothamBold else Enum.Font.Gotham
	lbl.TextSize = 13
	lbl.TextColor3 = color or Color3.fromRGB(220, 220, 220)
	lbl.Text = text
	lbl.LayoutOrder = layoutOrder
	lbl.Parent = parent
	return lbl
end

local root = Instance.new("Frame")
root.Size = UDim2.new(1, 0, 1, 0)
root.BackgroundColor3 = Color3.fromRGB(30, 30, 32)
root.BorderSizePixel = 0
root.Parent = widget

local header = Instance.new("Frame")
header.Size = UDim2.new(1, 0, 0, 40)
header.BackgroundColor3 = Color3.fromRGB(40, 40, 44)
header.BorderSizePixel = 0
header.Parent = root

local title = Instance.new("TextLabel")
title.Size = UDim2.new(1, -110, 1, 0)
title.Position = UDim2.new(0, 12, 0, 0)
title.BackgroundTransparency = 1
title.Text = "Ability Assets Audit"
title.Font = Enum.Font.GothamBold
title.TextSize = 15
title.TextColor3 = Color3.fromRGB(240, 240, 240)
title.TextXAlignment = Enum.TextXAlignment.Left
title.Parent = header

local summary = Instance.new("TextLabel")
summary.Size = UDim2.new(0, 100, 1, 0)
summary.Position = UDim2.new(1, -108, 0, 0)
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
scrolling.Position = UDim2.new(0, 0, 0, 44)
scrolling.Size = UDim2.new(1, 0, 1, -76)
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

local function buildRow(): (Frame, () -> ())
	-- not used; left for future per-row interaction extension.
	return Instance.new("Frame"), function() end
end
buildRow = nil :: any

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
	local totalSlots = 0
	local filledSlots = 0

	if not rootFolder then
		local warn = Instance.new("TextLabel")
		warn.Size = UDim2.new(1, -16, 0, 60)
		warn.Position = UDim2.new(0, 8, 0, 0)
		warn.BackgroundTransparency = 1
		warn.TextWrapped = true
		warn.Font = Enum.Font.Gotham
		warn.TextSize = 13
		warn.TextColor3 = Color3.fromRGB(255, 180, 100)
		warn.Text = "ReplicatedStorage.Shared.AbilityAssets not found. Sync your project (Rojo) and try again."
		warn.LayoutOrder = 0
		warn.Parent = scrolling
		summary.Text = "—"
		return
	end

	for idx, manifest in MANIFEST do
		-- Section header for the ability.
		local section = Instance.new("Frame")
		section.Size = UDim2.new(1, -16, 0, 0)
		section.AutomaticSize = Enum.AutomaticSize.Y
		section.BackgroundColor3 = Color3.fromRGB(38, 38, 42)
		section.BorderSizePixel = 0
		section.Position = UDim2.new(0, 8, 0, 0)
		section.LayoutOrder = idx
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
		hdr.Text = manifest.id
		hdr.LayoutOrder = 0
		hdr.AutoButtonColor = false
		hdr.Parent = section

		local sectionFilled = 0
		local sectionTotal = #manifest.slots
		local abilityFolder = rootFolder:FindFirstChild(manifest.id)

		hdr.MouseButton1Click:Connect(function()
			if abilityFolder then selectInExplorer(abilityFolder) end
		end)

		for slotIdx, slot in manifest.slots do
			totalSlots += 1
			local resolved = if abilityFolder ~= nil then resolve(rootFolder, manifest.id, slot.path) else nil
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
			wrapper.LayoutOrder = slotIdx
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

		hdr.Text = string.format("%s  (%d / %d)", manifest.id, sectionFilled, sectionTotal)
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
