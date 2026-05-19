-- Wraps a brainrot in a translucent stage-tinted ice shell with cold-mist particles.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local BrainrotConfig = require(ReplicatedStorage.Shared.Config.BrainrotConfig)

local IceShell = {}

local function buildShellFor(targetPart: BasePart, color: Color3, scale: number, owner: Instance): BasePart?
	if targetPart.Name == "PromptAntenna" or targetPart.Transparency >= 1 then return nil end

	local shell = targetPart:Clone()
	shell.Name = "IceShell_" .. targetPart.Name

	for _, child in ipairs(shell:GetChildren()) do
		if not child:IsA("SpecialMesh") then child:Destroy() end
	end

	shell.Material = Enum.Material.SmoothPlastic
	shell.Color = color
	shell.Transparency = 0.4
	shell.Reflectance = 0.3
	shell.CastShadow = false
	shell.CanCollide = false
	shell.Massless = true

	if shell:IsA("MeshPart") then shell.TextureID = "" end
	local specialMesh = shell:FindFirstChildWhichIsA("SpecialMesh")
	if specialMesh then
		specialMesh.TextureId = ""
		specialMesh.Scale = specialMesh.Scale * scale
	end

	shell.Size = shell.Size * scale
	shell.CFrame = targetPart.CFrame

	local weld = Instance.new("WeldConstraint")
	weld.Part0 = targetPart
	weld.Part1 = shell
	weld.Parent = shell

	shell.Parent = owner
	return shell
end

local function attachMist(host: BasePart)
	local mist = Instance.new("ParticleEmitter")
	mist.Name = "ColdMist"
	mist.Texture = "rbxassetid://241510456"
	mist.Color = ColorSequence.new(Color3.fromRGB(255, 255, 255))
	mist.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0),
		NumberSequenceKeypoint.new(0.5, 2),
		NumberSequenceKeypoint.new(1, 0),
	})
	mist.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 1),
		NumberSequenceKeypoint.new(0.5, 0.4),
		NumberSequenceKeypoint.new(1, 1),
	})
	mist.Lifetime = NumberRange.new(1.5, 2.5)
	mist.Rate = 12
	mist.Speed = NumberRange.new(0.2, 0.5)
	mist.Acceleration = Vector3.new(0, 1, 0)
	mist.Parent = host
end

function IceShell.Wrap(item: Instance, stage: number)
	local color = BrainrotConfig.BiomeColors[stage] or Color3.fromRGB(170, 220, 255)
	local scale = BrainrotConfig.IceShellScale
	local primary

	local function process(part: BasePart)
		local shell = buildShellFor(part, color, scale, item)
		if shell and not primary then primary = shell end
	end

	if item:IsA("BasePart") then process(item) end
	for _, desc in ipairs(item:GetDescendants()) do
		if desc:IsA("BasePart") then process(desc) end
	end

	if primary then attachMist(primary) end
end

return IceShell
