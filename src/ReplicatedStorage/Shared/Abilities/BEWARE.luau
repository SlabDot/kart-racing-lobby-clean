--!strict
local Types = require(script.Parent.Parent.Kart:WaitForChild("Types"))

local TweenService = game:GetService("TweenService")
local Debris = game:GetService("Debris")

local RANGE = 100
local SPAWN_AHEAD = 14
local POPUP_TIME = 0.35
local LIFETIME = 8
local DESCENT_TIME = 0.4

local function findKart(ownerId: number): Model?
	local karts = workspace:FindFirstChild("Karts")
	if not karts then return nil end
	for _, k in karts:GetChildren() do
		if k:IsA("Model") and k:GetAttribute("OwnerUserId") == ownerId then
			return k
		end
	end
	return nil
end

local function nearestOpponent(ownerId: number, fromPos: Vector3): BasePart?
	local karts = workspace:FindFirstChild("Karts")
	if not karts then return nil end
	local bestBody: BasePart? = nil
	local bestDist = RANGE
	for _, k in karts:GetChildren() do
		if k:IsA("Model") and k:GetAttribute("OwnerUserId") ~= ownerId then
			local b = k:FindFirstChild("Body")
			if b and b:IsA("BasePart") then
				local d = (b.Position - fromPos).Magnitude
				if d <= bestDist then
					bestDist = d
					bestBody = b
				end
			end
		end
	end
	return bestBody
end

return {
	Id = "BEWARE",
	Name = "BEWARE",
	Icon = "🚧",
	Description = "Spawns a brick wall directly in front of an opponent. React fast or crash.",
	Cooldown = 10.0,
	OnActivated = function(ownerId: number, abilityId: string, kartModel: Model?)
		local kart = kartModel or findKart(ownerId)
		if not kart then return end
		local body = kart:FindFirstChild("Body")
		if not body or not body:IsA("BasePart") then return end

		local targetBody = nearestOpponent(ownerId, body.Position)
		-- Fallback to activator so training-mode usage still produces a wall.
		local anchorBody: BasePart = if targetBody then targetBody else body

		-- Strip pitch/roll so the wall stands vertically regardless of kart tilt.
		local fwd = anchorBody.CFrame.LookVector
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

		local sound = Instance.new("Sound")
		sound.SoundId = "rbxassetid://138081500"
		sound.Volume = 0.6
		sound.Parent = wall

		TweenService:Create(wall, TweenInfo.new(POPUP_TIME, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {
			CFrame = finalCFrame,
		}):Play()
		-- Trim is welded but anchored, so animate it in parallel.
		TweenService:Create(trim, TweenInfo.new(POPUP_TIME, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {
			CFrame = finalCFrame * CFrame.new(0, 0, -0.5),
		}):Play()
		sound:Play()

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
