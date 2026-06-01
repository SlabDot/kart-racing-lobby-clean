--!strict
local Players = game:GetService("Players")
local TweenService = game:GetService("TweenService")
local Debris = game:GetService("Debris")
local RunService = game:GetService("RunService")

local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local VFX = require(script.Parent.Util:WaitForChild("VFX"))
local Effects = require(script.Parent.Util:WaitForChild("Effects"))
local Targeting = require(script.Parent.Util:WaitForChild("Targeting"))
local Scope = require(script.Parent.Util:WaitForChild("Scope"))

local ABILITY_ID = "SlimeThrow"

local CONFIG = {
	Range = 80,
	TravelTime = 0.4,
	OverlayDuration = 3,
	-- Slimed screen blinds the victim; the matching gameplay bite is a brief
	-- slow (they can't see to hold the line). Factor/duration roughly track
	-- the green vision overlay so the cap lifts as the screen clears.
	SlimeSlowFactor = 0.55,
	-- Raw-id fallback for the splat impact when no authored Sounds/Splat asset
	-- exists (procedural-art path).
	FallbackSplatId = "rbxassetid://138081500",

	SlimeGreen = Color3.fromRGB(80, 220, 80),
	SlimeDark = Color3.fromRGB(40, 160, 40),
}

local RANGE = CONFIG.Range
local TRAVEL_TIME = CONFIG.TravelTime
local OVERLAY_DURATION = CONFIG.OverlayDuration
local SLIME_SLOW_FACTOR = CONFIG.SlimeSlowFactor
local SLIME_SLOW_DURATION = OVERLAY_DURATION
local SLIME_GREEN = CONFIG.SlimeGreen
local SLIME_DARK = CONFIG.SlimeDark

-- Per-target token so overlapping SlimeThrows don't tear down each
-- other's drip particles early.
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

-- Build a procedural glowing slime ball with a trailing particle. Used
-- when no authored projectile model exists.
local function makeProceduralProjectile(): BasePart
	local proj = Instance.new("Part")
	proj.Name = "SlimeProjectile"
	proj.Shape = Enum.PartType.Ball
	proj.Size = Vector3.new(1.8, 1.8, 1.8)
	proj.Anchored = true
	proj.CanCollide = false
	proj.CanQuery = false
	proj.CanTouch = false
	proj.Material = Enum.Material.Neon
	proj.Color = SLIME_GREEN
	proj.Transparency = 0.05

	local att = Instance.new("Attachment")
	att.Parent = proj
	local pe = Instance.new("ParticleEmitter")
	pe.Texture = "rbxasset://textures/particles/sparkles_main.dds"
	pe.Color = ColorSequence.new(SLIME_GREEN)
	pe.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.2),
		NumberSequenceKeypoint.new(1, 1),
	})
	pe.Lifetime = NumberRange.new(0.35, 0.6)
	pe.Rate = 80
	pe.Size = NumberSequence.new(0.7, 0.05)
	pe.Speed = NumberRange.new(0, 2)
	pe.SpreadAngle = Vector2.new(180, 180)
	pe.LightEmission = 0.8
	pe.Parent = att

	local light = Instance.new("PointLight")
	light.Color = SLIME_GREEN
	light.Range = 10
	light.Brightness = 2
	light.Parent = proj

	return proj
end

local function spawnSplat(pos: Vector3, skinId: string?)
	if Assets.spawnVFX(ABILITY_ID, "Splat", workspace, CFrame.new(pos), 0.6, skinId) then
		return
	end

	-- Procedural disc + green burst.
	local splat = Instance.new("Part")
	splat.Name = "SlimeSplat"
	splat.Shape = Enum.PartType.Cylinder
	splat.Size = Vector3.new(0.2, 1, 1)
	splat.Anchored = true
	splat.CanCollide = false
	splat.CanQuery = false
	splat.CanTouch = false
	splat.Material = Enum.Material.Neon
	splat.Color = SLIME_GREEN
	splat.Transparency = 0
	splat.CFrame = CFrame.new(pos) * CFrame.Angles(0, 0, math.rad(90))
	splat.Parent = workspace
	TweenService:Create(splat, TweenInfo.new(0.3, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Size = Vector3.new(0.2, 6, 6),
		Transparency = 1,
	}):Play()
	Debris:AddItem(splat, 0.5)

	VFX.burstSphere(pos, SLIME_GREEN, 1, 5, 0.4)
	VFX.burstRing(pos, SLIME_DARK, 0.5, 7, 0.5)
end

-- Sticky drip particle holder welded to the victim's body. Lives for
-- `duration` then disposes itself unless a newer activation took the
-- token.
local function attachDrip(targetKart: Model, body: BasePart, duration: number, skinId: string?)
	local myToken = nextToken(targetKart)
	local clone = Assets.get(ABILITY_ID, "VFX/Drip", skinId)
	local holder: Instance

	if clone then
		if clone:IsA("Attachment") then
			clone.Parent = body
		elseif clone:IsA("BasePart") then
			clone.Anchored = false
			clone.CanCollide = false
			clone.CanQuery = false
			clone.CanTouch = false
			clone.CFrame = body.CFrame
			local weld = Instance.new("WeldConstraint")
			weld.Part0 = body
			weld.Part1 = clone
			weld.Parent = clone
			clone.Parent = workspace
		else
			clone.Parent = body
		end
		holder = clone
	else
		local att = Instance.new("Attachment")
		att.Name = "SlimeDripAtt"
		-- Why: ride near the top of the body so drips fall down past the
		-- whole kart rather than starting underneath it.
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

		holder = att
	end

	task.delay(duration, function()
		if not tokenStillCurrent(targetKart, myToken) then return end
		for _, d in holder:GetDescendants() do
			if d:IsA("ParticleEmitter") then d.Enabled = false end
		end
		Debris:AddItem(holder, 1.5)
	end)
end

return {
	Id = "SlimeThrow",
	Name = "Slime Throw",
	Icon = "🟢",
	Description = "Launches sticky slime onto the nearest opponent's screen, obscuring their vision.",
	Cooldown = 10.0,
	Config = CONFIG,
	-- Enemy-gated: needs an opponent in range. Refuse without burning the
	-- cooldown (a slime ball lobbed at nothing shouldn't cost a cast), and
	-- lock the chosen victim so the server slow + every client's projectile
	-- VFX agree on WHO got slimed instead of each re-picking a nearest.
	CanActivate = function(ownerId: number): (boolean, string?)
		local activator = Karts.findByOwner(ownerId)
		if not activator then return false, "no-kart" end
		local target = Karts.findNearestOpponent(activator, ownerId, RANGE)
		if not target then return false, "no-target" end
		Targeting.stampLockedTarget(activator, "SlimeThrow", target.kart)
		return true
	end,
	-- Authoritative gameplay: stamp the slow on the locked victim. Their own
	-- integrator reads it (via Effects.apply) and caps forward speed for the
	-- window. This is the ONLY thing that actually affects the victim --
	-- OnActivated below is purely the projectile / splat / drip / screen VFX.
	OnServerActivated = function(ownerId: number)
		local activator = Karts.findByOwner(ownerId)
		if not activator then return end
		local target = Targeting.getLockedTarget(activator, "SlimeThrow")
		if not target then return end
		Effects.slow(target, SLIME_SLOW_FACTOR, SLIME_SLOW_DURATION)
	end,
	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart, body = Karts.onActivatedSetup(ownerId, kartModel)
		if not kart or not body then return end

		-- Activator's equipped skin drives every authored-asset lookup below;
		-- each call falls back to the procedural look when the slot is absent.
		local skinId = Karts.getSkin(kart, ABILITY_ID)

		local startPos = body.Position + Vector3.new(0, 2, 0)
		-- Read the victim CanActivate locked; fall back to a fresh nearest
		-- pick if the lock hasn't replicated to this client yet / despawned,
		-- so the projectile still flies at the right kart.
		local targetKart: Model? = Targeting.getLockedTarget(kart, ABILITY_ID)
		local targetBody: BasePart? = if targetKart then Karts.getBody(targetKart) else nil
		if not (targetKart and targetBody) then
			local nearest = Karts.findNearestOpponent(kart, ownerId, RANGE)
			if nearest then
				targetKart = nearest.kart
				targetBody = nearest.body
			else
				targetKart = nil
				targetBody = nil
			end
		end

		local endPos: Vector3
		local targetUserId: number? = nil
		if targetKart and targetBody then
			endPos = targetBody.Position
			targetUserId = targetKart:GetAttribute("OwnerUserId") :: number?
		else
			-- Fallback: lob it in front so the cast still produces a visible splat.
			endPos = body.Position + body.CFrame.LookVector * 10
		end

		-- Try the authored projectile Model first; fall back procedural.
		local projInstance: Instance? = Assets.get(ABILITY_ID, "Models/Projectile", skinId)
		local proj: BasePart
		local model: Model? = nil
		if projInstance and projInstance:IsA("Model") and projInstance.PrimaryPart then
			model = projInstance
			model:PivotTo(CFrame.new(startPos))
			model.Parent = workspace
			proj = model.PrimaryPart :: BasePart
		else
			if projInstance then
				projInstance:Destroy()
			end
			proj = makeProceduralProjectile()
			proj.CFrame = CFrame.new(startPos)
			proj.Parent = workspace
		end
		if targetUserId then
			proj:SetAttribute("TargetUserId", targetUserId)
		end

		-- Launch sound on the activator's body.
		Assets.playSound(ABILITY_ID, "Throw", body, 0.6, skinId)

		-- Tween: prefer pivoting the whole model when present so any
		-- visual children move together. Scope owns the Heartbeat so the
		-- per-frame closure can't outlive the throw (e.g. activator despawns
		-- mid-flight) and leak.
		local scope = Scope.new()
		local elapsed = 0
		scope:Connect(RunService.Heartbeat, function(dt)
			elapsed += dt
			local t = math.clamp(elapsed / TRAVEL_TIME, 0, 1)
			local cur = startPos:Lerp(endPos, t)
			-- Add a small parabolic arc for juice.
			local arc = Vector3.new(0, math.sin(t * math.pi) * 3, 0)
			local cf = CFrame.new(cur + arc)
			if model and model.Parent then
				model:PivotTo(cf)
			elseif proj.Parent then
				proj.CFrame = cf
			end
			if t >= 1 then
				scope:Clean()
				spawnSplat(endPos, skinId)
				if proj.Parent then
					Assets.playSoundWithFallback(ABILITY_ID, "Splat", proj, 0.8, CONFIG.FallbackSplatId, 0.5, skinId)
				end

				-- Sticky drip particles ride the victim's body for the slow.
				if targetKart and targetBody and targetBody.Parent then
					attachDrip(targetKart, targetBody, OVERLAY_DURATION, skinId)
				end

				if model and model.Parent then
					model:Destroy()
				elseif proj.Parent then
					proj:Destroy()
				end

				local lp = Players.LocalPlayer
				if lp and targetUserId and lp.UserId == targetUserId then
					-- Overlay GUI: kept inline since it's victim-local.
					local pg = lp:FindFirstChildOfClass("PlayerGui")
					if pg then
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

							TweenService:Create(blob, TweenInfo.new(OVERLAY_DURATION, Enum.EasingStyle.Sine, Enum.EasingDirection.Out), {
								BackgroundTransparency = 1,
							}):Play()
						end

						TweenService:Create(frame, TweenInfo.new(OVERLAY_DURATION, Enum.EasingStyle.Sine, Enum.EasingDirection.Out), {
							BackgroundTransparency = 1,
						}):Play()
						Debris:AddItem(gui, OVERLAY_DURATION + 0.1)
					end
				end
			end
		end)

		Debris:AddItem(proj, TRAVEL_TIME + 1)
		if model then
			Debris:AddItem(model, TRAVEL_TIME + 1)
		end
	end,
}
