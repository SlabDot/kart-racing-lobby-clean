--!strict
local Players = game:GetService("Players")
local TweenService = game:GetService("TweenService")
local Debris = game:GetService("Debris")
local RunService = game:GetService("RunService")

local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local VFX = require(script.Parent.Util:WaitForChild("VFX"))

local RANGE = 80
local TRAVEL_TIME = 0.4
local OVERLAY_DURATION = 3
local SLIME_GREEN = Color3.fromRGB(80, 220, 80)
local SLIME_DARK = Color3.fromRGB(40, 160, 40)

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

local function spawnSplat(pos: Vector3)
	if Assets.spawnVFX("SlimeThrow", "Splat", workspace, CFrame.new(pos), 0.6) then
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
local function attachDrip(targetKart: Model, body: BasePart, duration: number)
	local myToken = nextToken(targetKart)
	local clone = Assets.get("SlimeThrow", "VFX/Drip")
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
	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart = kartModel or Karts.findByOwner(ownerId)
		if not kart then return end
		local body = Karts.getBody(kart)
		if not body then return end

		local startPos = body.Position + Vector3.new(0, 2, 0)
		local target, _dist = Karts.findNearestOpponent(kart, ownerId, RANGE)

		local endPos: Vector3
		local targetKart: Model? = nil
		local targetBody: BasePart? = nil
		local targetUserId: number? = nil
		if target then
			targetKart = target.kart
			targetBody = target.body
			endPos = target.body.Position
			targetUserId = target.ownerId
		else
			-- Fallback: lob it in front so the cast still produces a visible splat.
			endPos = body.Position + body.CFrame.LookVector * 10
		end

		-- Try the authored projectile Model first; fall back procedural.
		local projInstance: Instance? = Assets.get("SlimeThrow", "Models/Projectile")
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
		Assets.playSound("SlimeThrow", "Throw", body, 0.6)

		-- Tween: prefer pivoting the whole model when present so any
		-- visual children move together.
		local elapsed = 0
		local conn: RBXScriptConnection
		conn = RunService.Heartbeat:Connect(function(dt)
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
				conn:Disconnect()
				spawnSplat(endPos)
				if not Assets.playSound("SlimeThrow", "Splat", proj, 0.8) and proj.Parent then
					VFX.playSound(proj, "rbxassetid://138081500", 0.5)
				end

				-- Sticky drip particles ride the victim's body for the slow.
				if targetKart and targetBody and targetBody.Parent then
					attachDrip(targetKart, targetBody, OVERLAY_DURATION)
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
