--[[
	CombatVfx — placeholder neon visuals + actor positioning helpers.

	Visual atoms:
	  Beam(fromC, toC, colorKey, thickness)  -- straight neon line, 0.14s
	  AoeBurst(centerC, hexRadius, colorKey) -- expanding fade-out ball
	  FlashAttack / FlashHit / FlashHeal     -- short body-color flashes
	  KillVisual(c)                          -- ghost out the model on death

	Positional helpers (mutate c.col/row and the unit model):
	  FaceTarget(c, target, podium)
	  MoveToHex(c, col, row, podium)

	All beam/burst parts spawn inside the source combatant's per-podium
	`Effects` folder so combat FX doesn't leak into workspace.Children.

	Extracted from CombatSim.
--]]

local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Hex = require(ReplicatedStorage:WaitForChild("Hex"))
local UnitOverhead = require(ReplicatedStorage:WaitForChild("UnitOverhead"))

local CombatVfx = {}

CombatVfx.BeamColors = {
	attack = Color3.fromRGB(255, 220, 120),
	spell  = Color3.fromRGB(220, 140, 255),
	heal   = Color3.fromRGB(120, 240, 140),
	chain  = Color3.fromRGB(140, 200, 255),
	fire   = Color3.fromRGB(255, 140, 70),
}

-- Pick the per-podium Effects folder for a combatant. Falls back to the
-- root workspace if the model is somehow detached (e.g. mid-cleanup).
local function effectsParentFor(c)
	local m = c and c.model
	local folder = m and m.Parent
	local podium = folder and folder.Parent
	local effects = podium and podium:FindFirstChild("Effects")
	return effects or workspace
end

function CombatVfx.Beam(fromC, toC, colorKey, thickness)
	if not fromC.model or not toC.model then return end
	local a = fromC.model:GetPivot().Position
	local b = toC.model:GetPivot().Position
	local diff = b - a
	local length = diff.Magnitude
	if length < 0.4 then return end
	local beam = Instance.new("Part")
	beam.Anchored = true
	beam.CanCollide = false
	beam.CastShadow = false
	beam.Material = Enum.Material.Neon
	beam.Color = CombatVfx.BeamColors[colorKey] or CombatVfx.BeamColors.attack
	beam.Size = Vector3.new(thickness or 0.25, thickness or 0.25, length)
	beam.CFrame = CFrame.lookAt((a + b) / 2, b)
	beam.Parent = effectsParentFor(fromC)
	task.delay(0.14, function() if beam.Parent then beam:Destroy() end end)
end

function CombatVfx.AoeBurst(centerCombatant, hexRadius, colorKey)
	local body = centerCombatant.model and centerCombatant.model.PrimaryPart
	if not body then return end
	local diameter = hexRadius * 1.6 * Hex.TileWidth()
	local part = Instance.new("Part")
	part.Anchored = true
	part.CanCollide = false
	part.CastShadow = false
	part.Shape = Enum.PartType.Ball
	part.Material = Enum.Material.Neon
	part.Color = CombatVfx.BeamColors[colorKey] or CombatVfx.BeamColors.fire
	part.Size = Vector3.new(diameter, diameter, diameter)
	part.Position = body.Position
	part.Transparency = 0.5
	part.Parent = effectsParentFor(centerCombatant)
	local tween = TweenService:Create(part,
		TweenInfo.new(0.45, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{ Transparency = 1, Size = part.Size * 1.4 })
	tween:Play()
	task.delay(0.5, function() if part.Parent then part:Destroy() end end)
end

function CombatVfx.FaceTarget(c, target, podium)
	local body = c.model and c.model.PrimaryPart
	if not body then return end
	local myWorld = body.Position
	local tgLocal = Hex.GridToLocal(target.col, target.row)
	local tgWorld = (podium.boardCFrame * CFrame.new(tgLocal.X, 0, tgLocal.Z)).Position
	local flat = Vector3.new(tgWorld.X, myWorld.Y, tgWorld.Z)
	if (flat - myWorld).Magnitude < 0.05 then return end
	c.model:PivotTo(CFrame.lookAt(myWorld, flat))
end

function CombatVfx.MoveToHex(c, col, row, podium)
	c.col, c.row = col, row
	local body = c.model and c.model.PrimaryPart
	if not body then return end
	local local_ = Hex.GridToLocal(col, row)
	local worldXZ = (podium.boardCFrame * CFrame.new(local_.X, 0, local_.Z)).Position
	local pivot = c.model:GetPivot()
	local rotation = pivot - pivot.Position
	c.model:PivotTo(CFrame.new(worldXZ.X, body.Position.Y, worldXZ.Z) * rotation)
end

function CombatVfx.FlashAttack(c)
	local body = c.model and c.model.PrimaryPart
	if not body then return end
	local orig = body.Color
	body.Color = Color3.new(1, 1, 1)
	task.delay(0.08, function()
		if body and body.Parent then body.Color = orig end
	end)
end

function CombatVfx.FlashHit(c)
	local body = c.model and c.model.PrimaryPart
	if not body then return end
	local orig = body.Color
	body.Color = Color3.fromRGB(255, 80, 80)
	task.delay(0.08, function()
		if body and body.Parent then body.Color = orig end
	end)
end

function CombatVfx.FlashHeal(c)
	local body = c.model and c.model.PrimaryPart
	if not body then return end
	local orig = body.Color
	body.Color = Color3.fromRGB(160, 255, 170)
	task.delay(0.12, function()
		if body and body.Parent then body.Color = orig end
	end)
end

function CombatVfx.KillVisual(c)
	if not c.model then return end
	for _, part in ipairs(c.model:GetDescendants()) do
		if part:IsA("BasePart") then
			part.Transparency = 0.85
		elseif part:IsA("Highlight") then
			part.Enabled = false
		end
	end
	-- Single point of truth for hiding the overhead UI.
	UnitOverhead.MarkDead(c.model)
end

return CombatVfx
