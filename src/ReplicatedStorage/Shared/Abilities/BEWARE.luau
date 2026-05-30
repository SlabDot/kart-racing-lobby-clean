--!strict
local TweenService = game:GetService("TweenService")
local Debris = game:GetService("Debris")

local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local VFX = require(script.Parent.Util:WaitForChild("VFX"))

local RANGE = 100
local SPAWN_AHEAD = 14
local POPUP_TIME = 0.35
local LIFETIME = 8
local DESCENT_TIME = 0.4
local RETICLE_TIME = 0.55

local OMINOUS = Color3.fromRGB(180, 30, 30)
local DEEP_PURPLE = Color3.fromRGB(60, 10, 60)

-- Ominous reticle billboard that hovers above the target, scaling in,
-- then pulses red, then dissolves. Procedural fallback used when the
-- artist hasn't authored a Reticle asset under BEWARE/VFX/Reticle.
local function spawnReticle(targetBody: BasePart)
	if Assets.spawnVFX("BEWARE", "Reticle", targetBody, CFrame.new(), RETICLE_TIME) then
		return
	end

	local bb = Instance.new("BillboardGui")
	bb.Name = "BewareReticle"
	bb.Size = UDim2.fromOffset(160, 160)
	bb.StudsOffset = Vector3.new(0, 6, 0)
	bb.AlwaysOnTop = true
	bb.LightInfluence = 0
	bb.Adornee = targetBody

	local lbl = Instance.new("TextLabel")
	lbl.Size = UDim2.fromScale(1, 1)
	lbl.BackgroundTransparency = 1
	lbl.Text = "⚠ BEWARE ⚠"
	lbl.TextScaled = true
	lbl.Font = Enum.Font.GothamBlack
	lbl.TextColor3 = Color3.fromRGB(255, 60, 60)
	lbl.TextStrokeTransparency = 0
	lbl.TextStrokeColor3 = Color3.fromRGB(0, 0, 0)
	lbl.Parent = bb

	bb.Parent = targetBody

	-- Pulse: alternate textcolor between red and dark, scaling the
	-- billboard for a heartbeat effect.
	local pulse = TweenInfo.new(0.18, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, 2, true)
	TweenService:Create(lbl, pulse, { TextTransparency = 0.4 }):Play()
	TweenService:Create(bb, TweenInfo.new(RETICLE_TIME, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Size = UDim2.fromOffset(220, 220),
	}):Play()
	Debris:AddItem(bb, RETICLE_TIME)
end

local function darkPulse(pos: Vector3)
	if Assets.spawnVFX("BEWARE", "DarkPulse", workspace, CFrame.new(pos), 0.8) then
		return
	end
	VFX.burstSphere(pos, OMINOUS, 1.5, 9, 0.45)
	VFX.burstRing(pos, DEEP_PURPLE, 1, 13, 0.55)
	-- Why: secondary inner burst sells the "impact" beat against the ring.
	task.delay(0.08, function()
		VFX.burstSphere(pos, Color3.fromRGB(20, 0, 0), 0.8, 5, 0.35)
	end)
end

return {
	Id = "BEWARE",
	Name = "BEWARE",
	Icon = "🚧",
	Description = "Spawns a brick wall directly in front of an opponent. React fast or crash.",
	Cooldown = 10.0,
	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart = kartModel or Karts.findByOwner(ownerId)
		if not kart then return end
		local body = Karts.getBody(kart)
		if not body then return end

		local target, _dist = Karts.findNearestOpponent(kart, ownerId, RANGE)
		-- Fallback to activator so training-mode usage still produces a wall.
		local anchorBody: BasePart = if target then target.body else body

		-- Telegraph the target with a reticle BEFORE the wall pops, plus
		-- a jumpscare sound. Even on the fallback (self) branch this
		-- gives a beat of anticipation.
		spawnReticle(anchorBody)
		if not Assets.playSound("BEWARE", "Jumpscare", anchorBody, 0.85) then
			VFX.playSound(anchorBody, "rbxassetid://138081500", 0.75)
		end

		-- Kart's visual front is its local -X axis (project convention,
		-- see KartCamera + Integrator.forwardFromYaw). LookVector points
		-- 90° off that, so using it placed the wall perpendicular to the
		-- opponent's actual travel direction. -RightVector = -X = correct
		-- forward. Strip pitch/roll so the wall stands vertically
		-- regardless of kart tilt.
		local fwd = -anchorBody.CFrame.RightVector
		local fwdFlat = Vector3.new(fwd.X, 0, fwd.Z)
		if fwdFlat.Magnitude < 0.01 then
			fwdFlat = Vector3.new(0, 0, -1)
		end
		fwdFlat = fwdFlat.Unit

		local centerPos = anchorBody.Position + fwdFlat * SPAWN_AHEAD + Vector3.new(0, 1, 0)
		local finalCFrame = CFrame.lookAt(centerPos, centerPos + fwdFlat)
		local startCFrame = finalCFrame - Vector3.new(0, 6, 0)

		local wall = Instance.new("Part")
		wall.Name = "BewareWall"
		wall.Size = Vector3.new(12, 6, 1)
		wall.Anchored = true
		wall.CanCollide = true
		wall.CanQuery = true
		wall.Material = Enum.Material.Brick
		wall.Color = Color3.fromRGB(170, 75, 50)
		wall.CFrame = startCFrame
		wall.Parent = workspace

		-- Trim part sits ~just in front of the wall face and is slightly smaller
		-- and darker -- gives the wall some readable depth at a glance.
		local trim = Instance.new("Part")
		trim.Name = "BewareWallTrim"
		trim.Size = Vector3.new(11, 5, 0.6)
		trim.Anchored = true
		trim.CanCollide = false
		trim.CanQuery = false
		trim.Material = Enum.Material.Brick
		trim.Color = Color3.fromRGB(110, 50, 35)
		trim.CFrame = startCFrame * CFrame.new(0, 0, -0.5)
		trim.Parent = wall

		local weld = Instance.new("WeldConstraint")
		weld.Part0 = wall
		weld.Part1 = trim
		weld.Parent = trim

		TweenService:Create(wall, TweenInfo.new(POPUP_TIME, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {
			CFrame = finalCFrame,
		}):Play()
		-- Trim is welded but anchored, so animate it in parallel.
		TweenService:Create(trim, TweenInfo.new(POPUP_TIME, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {
			CFrame = finalCFrame * CFrame.new(0, 0, -0.5),
		}):Play()

		-- Dark-pulse burst at the wall's landing site when it finishes
		-- popping up. Coincides with the reticle's final beat.
		task.delay(POPUP_TIME, function()
			if wall.Parent then
				darkPulse(wall.Position)
			end
		end)

		-- Quick descent in the final stretch so removal isn't a hard pop.
		task.delay(LIFETIME - DESCENT_TIME, function()
			if not wall.Parent then return end
			local sinkTarget = finalCFrame - Vector3.new(0, 6, 0)
			TweenService:Create(wall, TweenInfo.new(DESCENT_TIME, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
				CFrame = sinkTarget,
			}):Play()
			if trim.Parent then
				TweenService:Create(trim, TweenInfo.new(DESCENT_TIME, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
					CFrame = sinkTarget * CFrame.new(0, 0, -0.5),
				}):Play()
			end
		end)
		Debris:AddItem(wall, LIFETIME)
	end,
}
