--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: RevFX
--[[@description: Engine rev / burnout audio for the stationary rev. Own-kart cosmetic; no replication. ]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local MathUtil = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Kart"):WaitForChild("MathUtil"))

local RevFX = {}

export type Handle = { detach: () -> () }

-- TODO: replace with the authored engine-rev loop asset id.
local REV_SOUND_ID = "rbxassetid://0"
local MAX_VOLUME = 0.6
local VOLUME_TAU = 0.08
local BASE_PITCH = 1.0
local PITCH_WOBBLE = 0.12
local WOBBLE_HZ = 9

local alpha = MathUtil.expAlpha

function RevFX.attach(kartModel: Model, state: any): Handle
	local body = kartModel:FindFirstChild("Body") :: BasePart?
	if not body then
		return { detach = function() end }
	end

	local sound = Instance.new("Sound")
	sound.Name = "EngineRev"
	sound.SoundId = REV_SOUND_ID
	sound.Looped = true
	sound.Volume = 0
	sound.RollOffMaxDistance = 80
	sound.Parent = body
	-- Only start the loop if a real asset is set; id "0" is the no-op placeholder.
	if REV_SOUND_ID ~= "rbxassetid://0" then
		sound:Play()
	end

	local smVol = 0
	local bound = true
	local conn = RunService.Heartbeat:Connect(function(dt)
		if not bound or not sound.Parent then
			return
		end
		local target = if state.revActive then MAX_VOLUME else 0
		smVol = smVol + (target - smVol) * alpha(dt, VOLUME_TAU)
		sound.Volume = smVol
		if smVol > 1e-3 then
			local charge = state.revCharge or 0
			sound.PlaybackSpeed = BASE_PITCH * (0.7 + 0.6 * charge)
				+ math.sin(os.clock() * WOBBLE_HZ * math.pi * 2) * PITCH_WOBBLE
		end
	end)

	local function detach()
		if not bound then
			return
		end
		bound = false
		conn:Disconnect()
		sound:Destroy()
	end

	return { detach = detach }
end

return RevFX
