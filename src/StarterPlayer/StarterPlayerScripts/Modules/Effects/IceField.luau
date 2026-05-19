-- Generates the client ice field via BiomeGenerator, preloads private SFX
-- (Place/Cash/Deposit), and resets the field on ResetIce.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SoundService = game:GetService("SoundService")
local Remotes = require(ReplicatedStorage.Shared.Remotes)

local IceField = {}

local SOUND_LIBRARY = {
	Deposit = "rbxassetid://87449265268719",
	Place = "rbxassetid://117141782980631",
	Cash = "rbxassetid://125405090786797",
}

local loadedSounds = {}
local BiomeGen

function IceField.Init()
	BiomeGen = require(ReplicatedStorage.Shared.World.BiomeGenerator)
end

function IceField.Start()
	if not BiomeGen then return end
	BiomeGen.Generate()

	local sfxGroup = SoundService:WaitForChild("SFXGroup", 10)
	for name, id in pairs(SOUND_LIBRARY) do
		local s = Instance.new("Sound")
		s.Name = name .. "Sound"
		s.SoundId = id
		s.Volume = 0.1
		if sfxGroup then s.SoundGroup = sfxGroup end
		s.Parent = SoundService
		loadedSounds[name] = s
	end

	Remotes.ResetIceEvent.OnClientEvent:Connect(function()
		BiomeGen.ResetField()
	end)

	Remotes.PrivateEffectEvent.OnClientEvent:Connect(function(soundType)
		local s = loadedSounds[soundType]
		if s then s:Play() end
	end)
end

return IceField
