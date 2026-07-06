--!strict
--@title: Abilities.SlimeThrow

local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))

local Players = game:GetService("Players")
local Debris = game:GetService("Debris")
local TweenService = game:GetService("TweenService")
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))

local CONFIG = {
	Range = 80,
	OverlayDuration = 3,
	SlimeSlowFactor = 0.55,
	SlimeGreen = Color3.fromRGB(80, 220, 80),
	SlimeDark = Color3.fromRGB(40, 160, 40),
}
local SLIME_GREEN = CONFIG.SlimeGreen
local SLIME_DARK = CONFIG.SlimeDark
local TOKEN_ATTR = "SlimeThrow_Token"

local function nextToken(model: Model): number
	local cur = model:GetAttribute(TOKEN_ATTR)
	local n = (if typeof(cur) == "number" then cur else 0) + 1
	model:SetAttribute(TOKEN_ATTR, n)
	return n
end

local function tokenStillCurrent(model: Model, token: number): boolean
	return model:GetAttribute(TOKEN_ATTR) == token
end

local function attachDrip(targetKart: Model, body: BasePart, duration: number)
	local myToken = nextToken(targetKart)
	local att = Instance.new("Attachment")
	att.Name = "SlimeDripAtt"
	att.Position = Vector3.new(0, 1.2, 0)
	att.Parent = body

	local pe = Instance.new("ParticleEmitter")
	pe.Texture = "rbxasset://textures/particles/sparkles_main.dds"
	pe.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, SLIME_GREEN),
		ColorSequenceKeypoint.new(1, SLIME_DARK),
	})
	pe.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.1),
		NumberSequenceKeypoint.new(0.8, 0.3),
		NumberSequenceKeypoint.new(1, 1),
	})
	pe.Lifetime = NumberRange.new(0.9, 1.4)
	pe.Rate = 30
	pe.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.6),
		NumberSequenceKeypoint.new(1, 0.1),
	})
	pe.Speed = NumberRange.new(0, 1)
	pe.SpreadAngle = Vector2.new(20, 20)
	pe.LightEmission = 0.5
	pe.Acceleration = Vector3.new(0, -6, 0)
	pe.Parent = att

	task.delay(duration, function()
		if not tokenStillCurrent(targetKart, myToken) then return end
		pe.Enabled = false
		Debris:AddItem(att, 1.5)
	end)
end

local function drawVictimOverlay(targetUserId: number)
	local lp = Players.LocalPlayer
	if not lp or lp.UserId ~= targetUserId then return end
	local pg = lp:FindFirstChildOfClass("PlayerGui")
	if not pg then return end

	local gui = Instance.new("ScreenGui")
	gui.Name = "SlimeThrowOverlay"
	gui.IgnoreGuiInset = true
	gui.ResetOnSpawn = false
	gui.DisplayOrder = 50
	gui.Parent = pg

	local frame = Instance.new("Frame")
	frame.Size = UDim2.new(1, 0, 1, 0)
	frame.BackgroundColor3 = Color3.fromRGB(100, 220, 80)
	frame.BackgroundTransparency = 0.35
	frame.BorderSizePixel = 0
	frame.Parent = gui

	local rng = Random.new()
	for _ = 1, 3 do
		local blob = Instance.new("Frame")
		local sz = rng:NextInteger(200, 360)
		blob.Size = UDim2.fromOffset(sz, sz)
		blob.AnchorPoint = Vector2.new(0.5, 0.5)
		blob.Position = UDim2.fromScale(rng:NextNumber(0.2, 0.8), rng:NextNumber(0.2, 0.8))
		blob.BackgroundColor3 = Color3.fromRGB(60, 180, 60)
		blob.BackgroundTransparency = 0.2
		blob.BorderSizePixel = 0
		blob.Parent = frame
		local corner = Instance.new("UICorner")
		corner.CornerRadius = UDim.new(1, 0)
		corner.Parent = blob
		TweenService:Create(blob, TweenInfo.new(CONFIG.OverlayDuration, Enum.EasingStyle.Sine, Enum.EasingDirection.Out), {
			BackgroundTransparency = 1,
		}):Play()
	end

	TweenService:Create(frame, TweenInfo.new(CONFIG.OverlayDuration, Enum.EasingStyle.Sine, Enum.EasingDirection.Out), {
		BackgroundTransparency = 1,
	}):Play()
	Debris:AddItem(gui, CONFIG.OverlayDuration + 0.1)
end

return Runtime.compile({
	Id = "SlimeThrow",
	Disabled = true, -- parked: not in active roster
	Name = "Slime Throw",
	Icon = "🟢",
	Image = "rbxassetid://107725268979851",
	Description = "Launches sticky slime onto the nearest opponent's screen, obscuring their vision.",
	Cooldown = 10.0,
	Shape = "nearest",
	Range = CONFIG.Range,
	requireTarget = true,

	Steps = {
		{ prim = "effect", on = "server", kind = "slow",
			factor = CONFIG.SlimeSlowFactor, duration = CONFIG.OverlayDuration },

		-- onHit slow is victim-side belt-and-braces; the server step above is source of truth
		{ prim = "projectile", on = "client",
			ball = true, size = Vector3.new(1.8, 1.8, 1.8), color = SLIME_GREEN,
			speed = 90, homing = false, hitRadius = 4, blastRadius = 6, maxFlightSec = 1.0,
			onHit = { { kind = "slow", factor = CONFIG.SlimeSlowFactor, duration = CONFIG.OverlayDuration } },
		},
		{ prim = "vfx", on = "client", kind = "burst", at = "victim", color = SLIME_GREEN, to = 5, time = 0.4 },
		{ prim = "vfx", on = "client", kind = "ring", at = "victim", color = SLIME_DARK, from = 0.5, to = 7, time = 0.5 },
		{ prim = "vfx", on = "client", kind = "particles", at = "victim", color = SLIME_GREEN, count = 18 },
	},

	-- resolve victim same way the projectile does (forced victim, else nearest) so drip rides the right kart
	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?, ctx: any)
		local activator = kartModel or Karts.findByOwner(ownerId)
		if not activator then return end
		local targetKart: Model? = nil
		if ctx and ctx.forcedVictimId then
			targetKart = Karts.findByOwner(ctx.forcedVictimId)
		else
			local nearest = Karts.findNearestOpponent(activator, ownerId, CONFIG.Range)
			targetKart = if nearest then nearest.kart else nil
		end
		local targetBody = Karts.getBody(targetKart)
		if not targetKart or not targetBody then return end

		attachDrip(targetKart, targetBody, CONFIG.OverlayDuration)
		local targetUserId = targetKart:GetAttribute("OwnerUserId")
		if typeof(targetUserId) == "number" then
			drawVictimOverlay(targetUserId)
		end
	end,

	Preview = function(kart, kit, ctx)
		kit.projectile(SLIME_GREEN, { size = Vector3.new(1.8, 1.8, 1.8), boom = 6, dist = 38, dur = 0.55 })
		task.delay(0.55, function()
			kit.tint(SLIME_GREEN, Enum.Material.SmoothPlastic, 2.5)
			kit.flash(SLIME_GREEN, 0.5)
			kit.burst(SLIME_GREEN, 16, { up = 3 })
			kit.ring(SLIME_DARK, 0.5, 7, 0.5)
		end)
	end,
})
