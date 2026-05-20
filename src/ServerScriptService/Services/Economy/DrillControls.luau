-- Server-side drill setup. The motor loop (input → wheel angular velocity)
-- lives on the client in Modules/Player/DrillPhysics.luau because the chassis
-- is owned by the player. Running it server-side adds a full network round
-- trip per input event, which felt mushy.
--
-- This module keeps only the bits that need to be authoritative or replicated:
--   • Anti-theft   — kicks non-owners out of the DriveSeat
--   • Engine sound — Sound instances replicate from server so every nearby
--                    player hears the engine when someone drives by
--
-- AutoDrill calls DrillControls.Setup(drill) right after spawning the drill.

local Players = game:GetService("Players")

local DrillControls = {}

local function setupAntiTheft(drill, seat)
	seat:GetPropertyChangedSignal("Occupant"):Connect(function()
		local humanoid = seat.Occupant
		if not humanoid then return end
		local player = Players:GetPlayerFromCharacter(humanoid.Parent)
		local ownerId = drill:GetAttribute("Owner")
		if player and ownerId and player.UserId ~= ownerId then
			humanoid.Sit = false
			print("[DrillControls]", player.Name, "tried to steal", drill.Name)
		end
	end)
end

local function setupEngineSound(drill, seat, chassis)
	local engineSound = chassis:FindFirstChild("Running")
	if not engineSound then return end

	seat:GetPropertyChangedSignal("Occupant"):Connect(function()
		if seat.Occupant then engineSound:Play() else engineSound:Stop() end
	end)

	-- Pitch tracks chassis speed. The server's view of velocity lags slightly
	-- behind the owner client (since the owner runs physics), but it's good
	-- enough for engine pitch and gives a consistent sound for every observer.
	-- 5 Hz keeps it cheap.
	task.spawn(function()
		while drill.Parent do
			if seat.Occupant then
				local speed = chassis.AssemblyLinearVelocity.Magnitude
				engineSound.PlaybackSpeed = 0.8 + math.clamp(speed / 25, 0, 1) * 0.7
			end
			task.wait(0.2)
		end
	end)
end

function DrillControls.Setup(drill)
	local tag = "[Drill " .. drill.Name .. "]"

	local seat = drill:FindFirstChild("DriveSeat") or drill:FindFirstChildWhichIsA("VehicleSeat", true)
	local chassis = drill:FindFirstChild("Vehicle Body")
	if not (seat and chassis) then
		warn(tag, "missing DriveSeat / Vehicle Body — server setup skipped")
		return
	end
	seat.HeadsUpDisplay = false

	setupAntiTheft(drill, seat)
	setupEngineSound(drill, seat, chassis)
end

function DrillControls.Init() end
function DrillControls.Start() end

return DrillControls
