-- Eject the brainrot currently held in the player's drill back onto the ice.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Debris = game:GetService("Debris")
local Remotes = require(ReplicatedStorage.Shared.Remotes)

local Drop = {}

local function findPlayerDrill(player)
	local vehicles = workspace:FindFirstChild("SpawnedVehicles")
	local list = vehicles and vehicles:GetChildren() or workspace:GetChildren()
	for _, obj in ipairs(list) do
		if obj:IsA("Model")
			and obj:GetAttribute("Owner") == player.UserId
			and string.find(string.lower(obj.Name), "drill") then
			return obj
		end
	end
	return nil
end

local function ejectFromDrill(player)
	local drill = findPlayerDrill(player)
	if not drill then return end

	local dropzone = drill:FindFirstChild("Dropzone", true)
	if not (dropzone and dropzone:IsA("BasePart")) then return end

	local stored
	for _, item in ipairs(dropzone:GetChildren()) do
		if item:GetAttribute("SourceFolder") then stored = item; break end
	end
	if not stored then return end

	-- Break welds linking the brainrot to the dropzone before we yank it out.
	for _, obj in ipairs(stored:GetDescendants()) do
		if obj:IsA("WeldConstraint") or obj:IsA("Weld") then
			if obj.Part0 == dropzone or obj.Part1 == dropzone then
				obj:Destroy()
			end
		end
	end

	-- Drop next to the drill but at the brainrot's original ice height so it
	-- doesn't float in the air or sink through the floor.
	local sideOffset = (dropzone.CFrame * CFrame.new(8, 0, 0)).Position
	local originalPos = stored:GetAttribute("OriginalPos")
	local dropY = (typeof(originalPos) == "Vector3") and originalPos.Y or dropzone.Position.Y
	stored:PivotTo(CFrame.new(Vector3.new(sideOffset.X, dropY, sideOffset.Z)))

	task.wait(0.05)
	if stored:IsA("BasePart") then stored.Anchored = true end
	for _, part in ipairs(stored:GetDescendants()) do
		if part:IsA("BasePart") then part.Anchored = true end
	end

	local spawnedFolder = workspace:FindFirstChild("SpawnedBrainrots")
	if not spawnedFolder then
		spawnedFolder = Instance.new("Folder")
		spawnedFolder.Name = "SpawnedBrainrots"
		spawnedFolder.Parent = workspace
	end
	stored.Parent = spawnedFolder

	local antenna = stored:FindFirstChild("PromptAntenna")
	local prompt = antenna and antenna:FindFirstChildOfClass("ProximityPrompt")
	if prompt then prompt.Enabled = true end

	Debris:AddItem(stored, 120)
end

function Drop.Start()
	Remotes.DropItemEvent.OnServerEvent:Connect(ejectFromDrill)
end

return Drop
