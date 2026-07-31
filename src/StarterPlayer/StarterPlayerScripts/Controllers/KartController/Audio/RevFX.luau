--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: RevFX
--[[@description: Engine rev / burnout audio for the stationary rev. Own-kart cosmetic; no replication. ]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local MathUtil = require(Shared:WaitForChild("Kart"):WaitForChild("Util"):WaitForChild("MathUtil"))
local SoundKit = require(Shared:WaitForChild("SoundKit"))

local RevFX = {}

export type Handle = { detach: () -> () }

-- Looped engine sound pulled from Shared.SoundLibrary; pitch/volume are driven below.
-- Absent library => no engine audio (graceful no-op), same as the old placeholder id.
local ENGINE_LOOP_NAME = "Car Idle"
local MAX_VOLUME = 1.1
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

	local sound = SoundKit.get(ENGINE_LOOP_NAME)
	if not sound then
		-- No authored engine loop in the library yet — no-op handle (no audio).
		return { detach = function() end }
	end
	sound.Name = "EngineRev"
	sound.Looped = true
	sound.Volume = 0
	sound.RollOffMinDistance = 60 -- see EngineAudio.makeLoop
	sound.RollOffMaxDistance = 80
	sound.Parent = body
	sound:Play()

	local smVol = 0
	local bound = true
	local conn = RunService.Heartbeat:Connect(function(dt)
		if not bound or not sound.Parent then
			return
		end
		local grounded = state.onGround ~= false
		-- The burnout ONLY. This module used to hold an idle bed too, on the same "Car Idle"
		-- sample EngineAudio beds with -- two clones of one loop stacked at a standstill.
		local target = if grounded and state.revActive then MAX_VOLUME else 0
		smVol = smVol + (target - smVol) * alpha(dt, VOLUME_TAU)
		sound.Volume = smVol
		-- Pitch climbs with rev charge while revving; otherwise a steady idle.
		local pitch = BASE_PITCH
		if state.revActive then
			local charge = if typeof(state.revCharge) == "number" then state.revCharge else 0
			pitch = BASE_PITCH * (0.7 + 0.6 * charge)
		end
		sound.PlaybackSpeed = pitch + math.sin(os.clock() * WOBBLE_HZ * math.pi * 2) * PITCH_WOBBLE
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
