--!strict
--@title: Abilities.CutTheBrakes

local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))

local Players = game:GetService("Players")
local Debris = game:GetService("Debris")
local TweenService = game:GetService("TweenService")
local Karts = require(script.Parent.Util:WaitForChild("Karts"))

local DURATION = 4
local RANGE = 80
local RED = Color3.fromRGB(255, 60, 60)
local TOKEN_ATTR = "CutTheBrakes_Token"

local function nextToken(model: Model): number
	local cur = model:GetAttribute(TOKEN_ATTR)
	local n = (if typeof(cur) == "number" then cur else 0) + 1
	model:SetAttribute(TOKEN_ATTR, n)
	return n
end

local function tokenStillCurrent(model: Model, token: number): boolean
	return model:GetAttribute(TOKEN_ATTR) == token
end

local function attachSkidTrail(body: BasePart): Instance
	local container = Instance.new("Folder")
	container.Name = "CutTheBrakesSkid"
	container.Parent = body
	for _, side in { -1, 1 } do
		local att = Instance.new("Attachment")
		att.Name = "SkidAtt"
		att.Position = Vector3.new(side * 1.5, -1.2, 1.5)
		att.Parent = body
		att:SetAttribute("_CTB_Trail", true)
		local pe = Instance.new("ParticleEmitter")
		pe.Texture = "rbxasset://textures/particles/smoke_main.dds"
		pe.Color = ColorSequence.new({
			ColorSequenceKeypoint.new(0, Color3.fromRGB(255, 200, 80)),
			ColorSequenceKeypoint.new(0.5, Color3.fromRGB(255, 100, 40)),
			ColorSequenceKeypoint.new(1, Color3.fromRGB(80, 60, 60)),
		})
		pe.Transparency = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 0.2),
			NumberSequenceKeypoint.new(1, 1),
		})
		pe.Lifetime = NumberRange.new(0.4, 0.7)
		pe.Rate = 50
		pe.Size = NumberSequence.new(0.8, 0.1)
		pe.Speed = NumberRange.new(2, 5)
		pe.SpreadAngle = Vector2.new(35, 35)
		pe.LightEmission = 0.6
		pe.Rotation = NumberRange.new(0, 360)
		pe.Acceleration = Vector3.new(0, -4, 0)
		pe.Parent = att
	end
	return container
end

local function disposeSkidTrail(body: BasePart?, holder: Instance)
	if body and body.Parent then
		for _, c in body:GetChildren() do
			if c:IsA("Attachment") and c:GetAttribute("_CTB_Trail") then
				for _, d in c:GetDescendants() do
					if d:IsA("ParticleEmitter") then d.Enabled = false end
				end
				Debris:AddItem(c, 1.2)
			end
		end
	end
	for _, d in holder:GetDescendants() do
		if d:IsA("ParticleEmitter") then d.Enabled = false end
	end
	Debris:AddItem(holder, 1.2)
end

local function victimFlash(bestKart: Model)
	local lp = Players.LocalPlayer
	if not (lp and bestKart:GetAttribute("OwnerUserId") == lp.UserId) then return end
	local pg = lp:FindFirstChildOfClass("PlayerGui")
	if not pg then return end
	local sg = Instance.new("ScreenGui")
	sg.Name = "BrakesCutFlash"
	sg.IgnoreGuiInset = true
	sg.ResetOnSpawn = false
	sg.Parent = pg
	local frame = Instance.new("Frame")
	frame.Size = UDim2.fromScale(1, 1)
	frame.BackgroundColor3 = Color3.fromRGB(255, 50, 50)
	frame.BackgroundTransparency = 0.6
	frame.BorderSizePixel = 0
	frame.Parent = sg
	local ti = TweenInfo.new(0.5, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, 3, true)
	TweenService:Create(frame, ti, { BackgroundTransparency = 0.85 }):Play()
	Debris:AddItem(sg, 2)
end

return Runtime.compile({
	Id = "CutTheBrakes",
	Disabled = true, -- parked: not in active roster
	Name = "Cut the Brakes",
	Icon = "🛑",
	Image = "rbxassetid://78131851374850",
	Description = "Disables a nearby opponent's brakes for a few seconds.",
	Cooldown = 16.0,
	Shape = "nearest",
	Range = RANGE,
	requireTarget = true,

	Steps = {
		{ prim = "effect", on = "server", kind = "brakesCut", duration = DURATION },
		{ prim = "vfx", on = "client", kind = "beam", color = RED, thickness = 0.3, time = 0.3 },
		{ prim = "vfx", on = "client", kind = "flash", at = "victim", color = Color3.fromRGB(255, 40, 40), time = 0.5 },
		{ prim = "vfx", on = "client", kind = "sound", at = "victim", volume = 0.7 },
	},

	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?, ctx: any)
		local activator = kartModel or Karts.findByOwner(ownerId)
		if not activator then return end
		local bestKart: Model? = nil
		if ctx and ctx.forcedVictimId then
			bestKart = Karts.findByOwner(ctx.forcedVictimId)
		else
			local nearest = Karts.findNearestOpponent(activator, ownerId, RANGE)
			bestKart = if nearest then nearest.kart else nil
		end
		local bestBody = Karts.getBody(bestKart)
		if not bestKart or not bestBody then return end

		local myToken = nextToken(bestKart)

		local marker = Instance.new("BillboardGui")
		marker.Name = "BrakesCutMarker"
		marker.Size = UDim2.new(0, 100, 0, 100)
		marker.StudsOffset = Vector3.new(0, 5, 0)
		marker.AlwaysOnTop = true
		marker.Adornee = bestBody
		local lbl = Instance.new("TextLabel")
		lbl.Size = UDim2.new(1, 0, 1, 0)
		lbl.BackgroundTransparency = 1
		lbl.Text = "⛔"
		lbl.TextScaled = true
		lbl.Font = Enum.Font.GothamBold
		lbl.TextColor3 = Color3.fromRGB(255, 50, 50)
		lbl.Parent = marker
		marker.Parent = bestBody
		Debris:AddItem(marker, DURATION)

		local trailHolder = attachSkidTrail(bestBody)
		victimFlash(bestKart)

		task.delay(DURATION, function()
			if not tokenStillCurrent(bestKart, myToken) then return end
			disposeSkidTrail(bestBody, trailHolder)
		end)
	end,

	Preview = function(kart, kit, ctx)
		kit.beam(RED, { len = 32, thick = 0.5, dur = 0.35 })
		task.delay(0.2, function()
			kit.flash(RED, 0.6)
			kit.burst(Color3.fromRGB(255, 120, 40), 18, { speedMin = 3, speedMax = 8, size = 3, light = 0.4 })
		end)
	end,
})
