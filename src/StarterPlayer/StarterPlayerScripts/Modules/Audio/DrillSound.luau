-- Plays alternating drilling SFX (v1, v2) on a loop while the local player's
-- drill is actively damaging an ice cube. Watches the drill model's "Carving"
-- attribute, which CarvingSystem.server.luau sets each frame.

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local SoundService = game:GetService("SoundService")
local Debris = game:GetService("Debris")

local DrillSound = {}

local TRACK_IDS = {
	"rbxassetid://92823761185093",  -- v1
	"rbxassetid://76263032568379",  -- v2
}
local VOLUME = 0.8

local function isDrillSeat(seat)
	if not seat or not seat:IsA("VehicleSeat") then return false end
	local model = seat:FindFirstAncestorWhichIsA("Model")
	return model ~= nil and string.find(model.Name, "DrillVehicle") ~= nil
end

local currentSound
local trackIndex = 1
local carving = false
local endedConn

local function stopCurrent()
	if endedConn then endedConn:Disconnect(); endedConn = nil end
	if currentSound then
		currentSound:Stop()
		Debris:AddItem(currentSound, 1)
		currentSound = nil
	end
end

local function playNext()
	stopCurrent()
	local s = Instance.new("Sound")
	s.SoundId = TRACK_IDS[trackIndex]
	s.Volume = VOLUME
	s.Looped = false
	s.Parent = SoundService
	currentSound = s
	s:Play()
	endedConn = s.Ended:Connect(function()
		if not carving then return end
		trackIndex = (trackIndex % #TRACK_IDS) + 1
		playNext()
	end)
end

function DrillSound.Init() end

function DrillSound.Start()
	local player = Players.LocalPlayer

	RunService.Heartbeat:Connect(function()
		local char = player.Character
		local humanoid = char and char:FindFirstChildOfClass("Humanoid")
		local seatPart = humanoid and humanoid.SeatPart

		local nowCarving = false
		if isDrillSeat(seatPart) then
			local vehicle = seatPart:FindFirstAncestorWhichIsA("Model")
			nowCarving = vehicle ~= nil and vehicle:GetAttribute("Carving") == true
		end

		if nowCarving and not carving then
			carving = true
			playNext()
		elseif not nowCarving and carving then
			carving = false
			stopCurrent()
		end
	end)
end

return DrillSound
