--!strict
--@title: Abilities.SmokeScreen
-- SUSTAINED zone: re-stamps a victim-authoritative slow every tick while emitting, so it stays imperative.

local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Debris = game:GetService("Debris")
local MatchScene = require(script.Parent.Parent:WaitForChild("MatchScene"))
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Effects = require(script.Parent.Util:WaitForChild("Effects"))
local ActionFeed = require(script.Parent.Parent:WaitForChild("ActionFeed"))
local Scope = require(script.Parent.Util:WaitForChild("Scope"))
local VfxKit = require(script.Parent.Util:WaitForChild("VfxKit"))

local EMIT_DURATION = 9
local BLIND_SLOW_FACTOR = 0.6
local BLIND_SLOW_DURATION = 1.5
local PARTICLE_TAIL = 9
local CLOUD_RADIUS = 26
local SPREAD_WIDTH = 28
local SPREAD_ANCHORS = 3

local function buildEmitter(layer: number): ParticleEmitter
	local pe = Instance.new("ParticleEmitter")
	pe.Texture = "rbxasset://textures/particles/smoke_main.dds"
	local shade = if layer == 1 then 90 elseif layer == 2 then 150 else 200
	pe.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromRGB(shade + 20, shade + 20, shade + 20)),
		ColorSequenceKeypoint.new(0.6, Color3.fromRGB(shade, shade, shade)),
		ColorSequenceKeypoint.new(1, Color3.fromRGB(math.max(shade - 40, 50), math.max(shade - 40, 50), math.max(shade - 40, 50))),
	})
	pe.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 10 + layer * 2),
		NumberSequenceKeypoint.new(0.5, 18 + layer * 3),
		NumberSequenceKeypoint.new(1, 24 + layer * 4),
	})
	pe.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.4),
		NumberSequenceKeypoint.new(0.15, 0.15),
		NumberSequenceKeypoint.new(0.7, 0.55),
		NumberSequenceKeypoint.new(1, 1),
	})
	pe.Lifetime = NumberRange.new(3 + layer, 5 + layer)
	pe.Rate = if layer == 1 then 34 elseif layer == 2 then 26 else 18
	pe.Speed = NumberRange.new(3, 9)
	pe.SpreadAngle = Vector2.new(180, 180)
	pe.Drag = 1.5
	pe.Acceleration = Vector3.new(0, 1.2, 0)
	pe.Rotation = NumberRange.new(0, 360)
	pe.RotSpeed = NumberRange.new(-25, 25)
	pe.LightEmission = 0.02
	pe.LightInfluence = 1
	return pe
end

return Runtime.compile({
	Id = "SmokeScreen",
	Disabled = true, -- parked: not in active roster
	Name = "Smoke Screen",
	Icon = "🌫️",
	Image = "rbxassetid://123943232454966",
	Description = "Leaves a smoke cloud that blinds anyone who drives through it.",
	Cooldown = 9.0,
	Shape = "self",

	Preview = function(kart, kit, ctx)
		kit.fade(0.7, 0.6, 2.5)
		kit.authored("rear")
		local at = kit.anchor("rear").Position
		kit.burst(Color3.fromRGB(110, 110, 115), 50, { size = 22, speedMin = 1, speedMax = 6, light = 0, lifeMin = 1.5, lifeMax = 3, accel = Vector3.new(0, 1.2, 0), at = at })
		kit.burst(Color3.fromRGB(150, 150, 150), 30, { size = 16, speedMin = 2, speedMax = 7, light = 0, lifeMax = 2.5, at = at })
	end,

	Steps = {
		{ prim = "vfx", on = "client", kind = "sound", at = "caster", volume = 0.5 },
	},

	-- slow is victim-self-stamped each tick inside the radius (NOT a server status)
	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart = Karts.onActivatedSetup(ownerId, kartModel)
		if not kart then return end
		local kartCF = Karts.getCFrame(kart)
		if not kartCF then return end

		local centerCFrame = Karts.mountCFrame(kart, "SmokeScreen", "back", CFrame.new(0, 0.5, 10))
			or kartCF * CFrame.new(0, 0.5, 10)
		local rightVec = kartCF.RightVector

		local cloud = Instance.new("Part")
		cloud.Name = "SmokeScreenCloud"
		cloud.Size = Vector3.new(SPREAD_WIDTH + 12, 24, 36)
		cloud.Anchored = true
		cloud.CanCollide = false
		cloud.CanQuery = false
		cloud.CanTouch = false
		cloud.Transparency = 1
		cloud.CFrame = centerCFrame
		cloud.Parent = MatchScene.localVfxParent()

		local primary: { Instance } = {}
		local halfSpread = (SPREAD_ANCHORS - 1) / 2
		for i = 1, SPREAD_ANCHORS do
			local offset = (i - 1 - halfSpread) * (SPREAD_WIDTH / math.max(SPREAD_ANCHORS - 1, 1))
			for layer = 1, 3 do
				local att = Instance.new("Attachment")
				att.Position = Vector3.new(offset + (layer - 2) * 1.5, (layer - 2) * 1.2, (layer - 2) * 2)
				att.WorldPosition = centerCFrame.Position + rightVec * offset + Vector3.new(0, (layer - 2) * 1.2, 0)
				att.Parent = cloud
				local pe = buildEmitter(layer)
				pe.Parent = att
				table.insert(primary, pe)
			end
		end

		task.delay(EMIT_DURATION, function()
			for _, e in primary do
				if e.Parent then (e :: any).Enabled = false end
			end
		end)
		Debris:AddItem(cloud, EMIT_DURATION + PARTICLE_TAIL)

		-- victim-local blind + sustained re-arming slow (skip the activator and their team)
		local lp = Players.LocalPlayer
		if not lp or lp.UserId == ownerId then return end
		local localKart = Karts.findByOwner(lp.UserId)
		local localBody = Karts.getBody(localKart)
		if not localKart or not localBody then return end
		if Karts.isFriendly(ownerId, localKart) then return end

		local emitDeadline = os.clock() + EMIT_DURATION
		local scope = Scope.new()
		local blinded = false
		-- BLIND_SLOW_DURATION is ~1.5s, so re-stamping the slow a few times a second keeps it continuously
		-- active without re-allocating the effect every frame. Seed at the interval so it stamps at once.
		local SLOW_RESTAMP = 0.25
		local slowAccum = SLOW_RESTAMP
		scope:Connect(RunService.Heartbeat, function(dt)
			if not cloud.Parent or not localBody.Parent or not localKart.Parent then
				scope:Clean()
				return
			end
			if os.clock() > emitDeadline then return end
			-- Per tick, so raising the bubble inside the cloud clears the blind immediately.
			if Karts.isImmune(localKart) then return end
			if ((Karts.getPos(localKart) or localBody.Position) - cloud.Position).Magnitude > CLOUD_RADIUS then return end

			slowAccum += dt
			if slowAccum >= SLOW_RESTAMP then
				slowAccum = 0
				Effects.slow(localKart, BLIND_SLOW_FACTOR, BLIND_SLOW_DURATION)
			end

			if not blinded then
				ActionFeed.report(ownerId, lp.UserId, "SmokeScreen")
				local pg = lp:FindFirstChildOfClass("PlayerGui")
				if not pg then return end
				blinded = true
				local gui = Instance.new("ScreenGui")
				gui.Name = "SmokeScreenOverlay"
				gui.IgnoreGuiInset = true
				gui.ResetOnSpawn = false
				-- DisplayOrder is markVictimOverlay's to set (VfxKit.VICTIM_OVERLAY_ORDER): under the race HUD.
				VfxKit.markVictimOverlay(gui)
				gui.Parent = pg
				local frame = Instance.new("Frame")
				frame.Size = UDim2.new(1, 0, 1, 0)
				frame.BackgroundColor3 = Color3.fromRGB(110, 110, 115)
				frame.BackgroundTransparency = 0.1
				frame.BorderSizePixel = 0
				frame.Parent = gui
				TweenService:Create(frame, TweenInfo.new(2.5, Enum.EasingStyle.Sine, Enum.EasingDirection.Out), {
					BackgroundTransparency = 1,
				}):Play()
				Debris:AddItem(gui, 2.6)
			end
		end)
		scope:CleanAfter(EMIT_DURATION + PARTICLE_TAIL + 0.1)
	end,
})
