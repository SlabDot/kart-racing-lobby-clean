--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: AbilityHUD
--[[@description:
	Driver-facing ability HUD. Bottom-center button shows the currently
	equipped ability's icon + name with a cooldown ring; click (or the
	`E` keybind handled by AbilityClient) fires the ability. Backtick
	(`) toggles a dev panel listing every ability in the catalog so a
	tester can hot-swap mid-race without typing /equipability.

	The HUD does not own activation — it just forwards to the same
	Zap request AbilityClient does. AbilityClient still drives the
	keyboard path and the cfg.Apply call on result. The HUD subscribes
	to AbilityActivateResult to start its own visual cooldown timer
	(server-authoritative duration arrives in the result payload).

	Dev panel uses the vanilla AbilityDevSetEquipped RemoteEvent
	(server-side gated by workspace.AbilityDevMode). On non-dev
	deployments the panel is harmless: clicking does nothing because
	the server refuses the request.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local AbilityConfigs = require(ReplicatedStorage.Shared.Abilities)
local DataController = require(script.Parent.Parent.DataController)

local AbilityHUD = {}

export type Handle = { detach: () -> () }

local DEV_PANEL_KEY = Enum.KeyCode.K

local function findRemote(name: string): RemoteEvent?
	local events = ReplicatedStorage:FindFirstChild("Events")
	if not events then return nil end
	local r = events:FindFirstChild(name)
	return if r and r:IsA("RemoteEvent") then r else nil
end

local function makeRounded(parent: Instance, radius: number)
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, radius)
	c.Parent = parent
end

local function makeStroke(parent: Instance, thickness: number, color: Color3)
	local s = Instance.new("UIStroke")
	s.Thickness = thickness
	s.Color = color
	s.Parent = parent
end

function AbilityHUD.attach(): Handle
	local player = Players.LocalPlayer
	local playerGui = player:WaitForChild("PlayerGui") :: PlayerGui
	local conns: { RBXScriptConnection } = {}

	-- Root ScreenGui ───────────────────────────────────────────────
	local gui = Instance.new("ScreenGui")
	gui.Name = "AbilityHUD"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	gui.Parent = playerGui

	-- Equipped-ability button (bottom-center) ──────────────────────
	local card = Instance.new("Frame")
	card.Name = "AbilityCard"
	card.AnchorPoint = Vector2.new(0.5, 1)
	card.Position = UDim2.new(0.5, 0, 1, -28)
	card.Size = UDim2.new(0, 160, 0, 160)
	card.BackgroundColor3 = Color3.fromRGB(20, 20, 28)
	card.BackgroundTransparency = 0.15
	card.BorderSizePixel = 0
	card.Parent = gui
	makeRounded(card, 18)
	makeStroke(card, 2, Color3.fromRGB(120, 200, 255))

	local iconLabel = Instance.new("TextLabel")
	iconLabel.Name = "Icon"
	iconLabel.AnchorPoint = Vector2.new(0.5, 0)
	iconLabel.Position = UDim2.new(0.5, 0, 0, 14)
	iconLabel.Size = UDim2.new(1, -16, 0, 80)
	iconLabel.BackgroundTransparency = 1
	iconLabel.Text = "·"
	iconLabel.TextScaled = true
	iconLabel.Font = Enum.Font.GothamBold
	iconLabel.TextColor3 = Color3.fromRGB(255, 255, 255)
	iconLabel.Parent = card

	local nameLabel = Instance.new("TextLabel")
	nameLabel.Name = "AbilityName"
	nameLabel.AnchorPoint = Vector2.new(0.5, 1)
	nameLabel.Position = UDim2.new(0.5, 0, 1, -28)
	nameLabel.Size = UDim2.new(1, -10, 0, 18)
	nameLabel.BackgroundTransparency = 1
	nameLabel.Text = "—"
	nameLabel.TextScaled = true
	nameLabel.Font = Enum.Font.GothamMedium
	nameLabel.TextColor3 = Color3.fromRGB(220, 220, 230)
	nameLabel.Parent = card

	local hint = Instance.new("TextLabel")
	hint.Name = "Hint"
	hint.AnchorPoint = Vector2.new(0.5, 1)
	hint.Position = UDim2.new(0.5, 0, 1, -8)
	hint.Size = UDim2.new(1, -10, 0, 14)
	hint.BackgroundTransparency = 1
	hint.Text = "[E] or click  ·  [K] menu"
	hint.TextScaled = true
	hint.Font = Enum.Font.Gotham
	hint.TextColor3 = Color3.fromRGB(140, 145, 155)
	hint.Parent = card

	-- Cooldown overlay: opaque dark rectangle that shrinks top-to-
	-- bottom while CD is active. AnchorPoint at top-left, Size.Y
	-- driven by remaining/total each frame.
	local cdOverlay = Instance.new("Frame")
	cdOverlay.Name = "Cooldown"
	cdOverlay.AnchorPoint = Vector2.new(0, 0)
	cdOverlay.Position = UDim2.new(0, 0, 0, 0)
	cdOverlay.Size = UDim2.new(1, 0, 0, 0)
	cdOverlay.BackgroundColor3 = Color3.fromRGB(0, 0, 0)
	cdOverlay.BackgroundTransparency = 0.45
	cdOverlay.BorderSizePixel = 0
	cdOverlay.ZIndex = 5
	cdOverlay.Parent = card
	makeRounded(cdOverlay, 18)

	local fireBtn = Instance.new("TextButton")
	fireBtn.Name = "FireBtn"
	fireBtn.BackgroundTransparency = 1
	fireBtn.Size = UDim2.new(1, 0, 1, 0)
	fireBtn.Text = ""
	fireBtn.ZIndex = 10
	fireBtn.AutoButtonColor = false
	fireBtn.Parent = card

	-- Dev panel (toggleable) ───────────────────────────────────────
	local panel = Instance.new("Frame")
	panel.Name = "DevPanel"
	panel.AnchorPoint = Vector2.new(1, 1)
	panel.Position = UDim2.new(1, -16, 1, -200)
	panel.Size = UDim2.new(0, 220, 0, 360)
	panel.BackgroundColor3 = Color3.fromRGB(15, 16, 22)
	panel.BackgroundTransparency = 0.1
	panel.BorderSizePixel = 0
	panel.Visible = false
	panel.Parent = gui
	makeRounded(panel, 12)
	makeStroke(panel, 1.5, Color3.fromRGB(80, 90, 110))

	local panelTitle = Instance.new("TextLabel")
	panelTitle.Size = UDim2.new(1, -12, 0, 24)
	panelTitle.Position = UDim2.new(0, 6, 0, 6)
	panelTitle.BackgroundTransparency = 1
	panelTitle.Text = "Equip ability (dev)"
	panelTitle.Font = Enum.Font.GothamBold
	panelTitle.TextSize = 14
	panelTitle.TextXAlignment = Enum.TextXAlignment.Left
	panelTitle.TextColor3 = Color3.fromRGB(220, 220, 230)
	panelTitle.Parent = panel

	local scroll = Instance.new("ScrollingFrame")
	scroll.AnchorPoint = Vector2.new(0, 0)
	scroll.Position = UDim2.new(0, 6, 0, 36)
	scroll.Size = UDim2.new(1, -12, 1, -42)
	scroll.BackgroundTransparency = 1
	scroll.BorderSizePixel = 0
	scroll.ScrollBarThickness = 4
	scroll.CanvasSize = UDim2.new(0, 0, 0, 0)
	scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
	scroll.Parent = panel

	local layout = Instance.new("UIListLayout")
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Padding = UDim.new(0, 4)
	layout.Parent = scroll

	-- playerIds() excludes admin-only abilities (Abilities/Admin/*) — those are
	-- never equippable by a normal player, only force-cast from the admin panel.
	for i, id in AbilityConfigs.playerIds() do
		local cfg = AbilityConfigs.get(id)
		if not cfg then continue end
		local row = Instance.new("TextButton")
		row.Name = id
		row.Size = UDim2.new(1, -4, 0, 28)
		row.BackgroundColor3 = Color3.fromRGB(35, 38, 50)
		row.BackgroundTransparency = 0.2
		row.BorderSizePixel = 0
		row.Text = string.format("  %s  %s", cfg.Icon, cfg.Name)
		row.TextXAlignment = Enum.TextXAlignment.Left
		row.Font = Enum.Font.Gotham
		row.TextSize = 13
		row.TextColor3 = Color3.fromRGB(220, 225, 235)
		row.LayoutOrder = i
		row.AutoButtonColor = true
		row.Parent = scroll
		makeRounded(row, 6)
		table.insert(conns, row.Activated:Connect(function()
			local devEquip = findRemote("AbilityDevSetEquipped")
			if devEquip then
				devEquip:FireServer(id)
			else
				print("[AbilityHUD] dev equip remote not available")
			end
		end))
	end

	-- Render state ─────────────────────────────────────────────────
	local currentId: string? = nil
	local cdEndsAt = 0.0
	local cdTotal = 0.0

	local function renderEquipped()
		local id: any = nil
		pcall(function() id = DataController:Get("EquippedAbility") end)
		if type(id) ~= "string" then id = nil end
		currentId = id
		local cfg = id and AbilityConfigs.get(id) or nil
		if cfg then
			iconLabel.Text = cfg.Icon
			nameLabel.Text = cfg.Name
		else
			iconLabel.Text = "·"
			nameLabel.Text = "—"
		end
	end

	-- Subscribe to data changes for equip swap. OnChange may not be
	-- present until DataController:OnReady, so we defer the bind.
	DataController:OnReady(function()
		renderEquipped()
		pcall(function()
			DataController:OnChange("EquippedAbility", function()
				renderEquipped()
			end)
		end)
	end)

	-- Cooldown driver: AbilityClient already owns the AbilityActivateResult
	-- callback (it calls cfg.Apply on success). We can't safely chain
	-- onto the same SetCallback slot, so the HUD starts a local visual
	-- cooldown whenever we send a request and relies on the server's
	-- own rate-limit to keep the two in sync. Good enough for the mock.

	-- Spectator FX: every client (including the activator) sees a brief
	-- placeholder burst on the activator's kart. This is the "effects
	-- syncing" hook — each new ability can later look up its config
	-- and choose its own VFX from here.
	local ABILITY_TINT: { [string]: Color3 } = {
		NitroBoost = Color3.fromRGB(255, 130, 40),
		Jump = Color3.fromRGB(120, 220, 255),
		Shield = Color3.fromRGB(100, 200, 255),
		Shockwave = Color3.fromRGB(180, 80, 255),
		BlackHole = Color3.fromRGB(60, 30, 90),
		Invisibility = Color3.fromRGB(200, 200, 220),
		BalloonBoost = Color3.fromRGB(255, 200, 100),
		MiniMode = Color3.fromRGB(200, 255, 180),
		TNTDrop = Color3.fromRGB(255, 80, 40),
		TripMine = Color3.fromRGB(255, 230, 60),
		OilSpill = Color3.fromRGB(30, 30, 30),
		SpikeStrip = Color3.fromRGB(180, 180, 200),
		SmokeScreen = Color3.fromRGB(200, 200, 200),
		Magnetizer = Color3.fromRGB(120, 220, 255),
		BEWARE = Color3.fromRGB(255, 200, 30),
		CutTheBrakes = Color3.fromRGB(255, 60, 60),
		SlimeThrow = Color3.fromRGB(100, 255, 100),
		CloneCar = Color3.fromRGB(160, 160, 255),
		FreakyFriday = Color3.fromRGB(255, 100, 200),
		Rocket = Color3.fromRGB(255, 140, 30),
		GiantMode = Color3.fromRGB(255, 170, 60),
	}

	local function findKartByOwner(ownerId: number): Model?
		local kartsFolder = Workspace:FindFirstChild("Karts")
		if not kartsFolder then return nil end
		for _, child in kartsFolder:GetChildren() do
			if child:IsA("Model") and child:GetAttribute("OwnerUserId") == ownerId then
				return child
			end
		end
		return nil
	end

	-- forcedVictimId (admin force-cast of an offensive ability) is threaded to
	-- OnActivated as a ctx so the VFX draws on the chosen victim, matching the
	-- server effect; nil for normal casts (each ability resolves nearest itself).
	local function playActivationFX(ownerId: number, abilityId: string, forcedVictimId: number?, act: any?)
		local kart = findKartByOwner(ownerId)
		-- Per-ability OnActivated wins. Lets each ability author its
		-- own world-VFX, spawn drops/projectiles, apply local pushes
		-- to nearby karts, etc. If absent, fall back to the generic
		-- colored-sphere burst below.
		local cfg = AbilityConfigs.get(abilityId)
		if cfg and cfg.OnActivated then
			-- ctx carries the forced victim (admin force-cast) + the activation
			-- context (input/state at cast) so client VFX picks the same variant.
			local ctx = if forcedVictimId or act then { forcedVictimId = forcedVictimId, act = act } else nil
			local ok, err = pcall(cfg.OnActivated, ownerId, abilityId, kart, ctx)
			if not ok then
				warn(string.format("[AbilityHUD] OnActivated for %s errored: %s", abilityId, tostring(err)))
			end
			return
		end
		if not kart then return end
		local body = kart:FindFirstChild("Body") :: BasePart?
		if not body then return end
		local color = ABILITY_TINT[abilityId] or Color3.fromRGB(255, 255, 255)
		-- Expanding tinted sphere — simple, readable, no asset deps.
		local burst = Instance.new("Part")
		burst.Name = "_AbilityBurst"
		burst.Shape = Enum.PartType.Ball
		burst.Material = Enum.Material.Neon
		burst.Color = color
		burst.Size = Vector3.new(2, 2, 2)
		burst.Anchored = true
		burst.CanCollide = false
		burst.CanQuery = false
		burst.CanTouch = false
		burst.CFrame = body.CFrame
		burst.Transparency = 0.2
		burst.Parent = Workspace
		local expand = TweenService:Create(burst, TweenInfo.new(
			0.5, Enum.EasingStyle.Quad, Enum.EasingDirection.Out
		), {
			Size = Vector3.new(14, 14, 14),
			Transparency = 1,
		})
		expand:Play()
		task.delay(0.55, function()
			if burst and burst.Parent then burst:Destroy() end
		end)
	end

	local function onActivated(ownerId, abilityId, forcedVictimId, act)
		if type(ownerId) ~= "number" or type(abilityId) ~= "string" then return end
		playActivationFX(ownerId, abilityId,
			if type(forcedVictimId) == "number" then forcedVictimId else nil,
			if type(act) == "table" then act else nil)
	end

	local activated = findRemote("AbilityActivated")
	if activated then
		table.insert(conns, activated.OnClientEvent:Connect(onActivated))
	else
		-- May arrive after this script runs; retry via ChildAdded.
		local events = ReplicatedStorage:FindFirstChild("Events")
		if events then
			local addConn: RBXScriptConnection
			addConn = events.ChildAdded:Connect(function(child)
				if child:IsA("RemoteEvent") and child.Name == "AbilityActivated" then
					addConn:Disconnect()
					table.insert(conns, child.OnClientEvent:Connect(onActivated))
				end
			end)
			table.insert(conns, addConn)
		end
	end

	local function startVisualCooldown(seconds: number)
		cdTotal = math.max(0.05, seconds)
		cdEndsAt = os.clock() + cdTotal
	end

	local function fire()
		-- Read fresh from DataController in case the dev-equip flow
		-- just updated EquippedAbility but renderEquipped hasn't run
		-- yet (Replica OnSet callback ordering vs button click).
		local equipped: any = nil
		pcall(function() equipped = DataController:Get("EquippedAbility") end)
		if type(equipped) ~= "string" or #equipped == 0 then
			print("[AbilityHUD] fire: no EquippedAbility yet")
			return
		end
		local cfg = AbilityConfigs.get(equipped)
		if not cfg then
			print(string.format("[AbilityHUD] fire: catalog miss for %q", equipped))
			return
		end
		if os.clock() < cdEndsAt then return end
		local req = findRemote("AbilityActivateRequest")
		if req then
			print(string.format("[AbilityHUD] fire: sending request for %s", equipped))
			req:FireServer(equipped)
			-- DON'T start visual cooldown here. The server may refuse
			-- (e.g. Magnetizer with no target in front) — burning the
			-- cooldown bar on a refused cast made the ability look like
			-- it was on cooldown when it wasn't. Wait for the
			-- AbilityActivateResult listener to confirm success.
		else
			print("[AbilityHUD] fire: AbilityActivateRequest remote not available")
		end
	end

	table.insert(conns, fireBtn.Activated:Connect(fire))

	-- Listen for AbilityActivateResult to start the visual cooldown only
	-- on confirmed success. Multiple listeners on the same RemoteEvent
	-- are fine — AbilityClient also subscribes for Apply.
	local resultRemote = findRemote("AbilityActivateResult")
	if resultRemote then
		table.insert(conns, resultRemote.OnClientEvent:Connect(function(success, abilityId, _reason, _cdRemain)
			if not success then return end
			if type(abilityId) ~= "string" or #abilityId == 0 then return end
			local cfg = AbilityConfigs.get(abilityId)
			if cfg then startVisualCooldown(cfg.Cooldown) end
		end))
	end

	-- Keyboard fire path: do NOT optimistically start cooldown here
	-- either. The server result listener above handles both keyboard
	-- and button paths uniformly.
	table.insert(conns, UserInputService.InputBegan:Connect(function(input, gp)
		if gp then return end
		if input.KeyCode == DEV_PANEL_KEY then
			panel.Visible = not panel.Visible
		end
	end))

	-- Per-frame cooldown overlay update.
	table.insert(conns, RunService.RenderStepped:Connect(function()
		local now = os.clock()
		local remaining = cdEndsAt - now
		if remaining <= 0 then
			cdOverlay.Size = UDim2.new(1, 0, 0, 0)
		else
			local frac = math.clamp(remaining / cdTotal, 0, 1)
			cdOverlay.Size = UDim2.new(1, 0, frac, 0)
		end
	end))

	return {
		detach = function()
			for _, c in conns do c:Disconnect() end
			conns = {}
			if gui and gui.Parent then gui:Destroy() end
		end,
	}
end

return AbilityHUD
