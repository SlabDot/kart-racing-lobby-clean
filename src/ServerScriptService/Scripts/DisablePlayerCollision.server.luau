local Players = game:GetService("Players")
local PhysicsService = game:GetService("PhysicsService")

local GROUP_NAME = "Players"

-- Safe registration
pcall(function()
	PhysicsService:RegisterCollisionGroup(GROUP_NAME)
end)

-- Disable collision between players
PhysicsService:CollisionGroupSetCollidable(GROUP_NAME, GROUP_NAME, false)

-- Set collision group for one part
local function SetGroup(part)
	if part:IsA("BasePart") and part.CollisionGroup ~= GROUP_NAME then
		part.CollisionGroup = GROUP_NAME
	end
end

-- Apply to character and watch for new parts
local function OnCharacterAdded(character)
	for _, part in ipairs(character:GetDescendants()) do
		SetGroup(part)
	end

	character.DescendantAdded:Connect(SetGroup)
end

-- Setup player connection
Players.PlayerAdded:Connect(function(player)
	player.CharacterAdded:Connect(OnCharacterAdded)
end)