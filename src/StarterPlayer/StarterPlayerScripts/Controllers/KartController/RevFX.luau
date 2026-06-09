--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: RevFX
--[[@description: Engine rev / burnout audio for the stationary rev. Own-kart cosmetic; no replication. ]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local MathUtil = require(Shared:WaitForChild("Kart"):WaitForChild("MathUtil"))
local SoundKit = require(Shared:WaitForChild("SoundKit"))

local RevFX = {}

export type Handle = { detach: () -> () }

-- Looped engine sound pulled from Shared.SoundLibrary; pitch/volume are driven below.
-- Absent library => no engine audio (graceful no-op), same as the old placeholder id.
local ENGINE_LOOP_NAME = "Car Idle"
local MAX_VOLUME = 0.6
local VOLUME_TAU = 0.08
local BASE_PITCH = 1.0
local PITCH_WOBBLE = 0.12
local WOBBLE_HZ = 9
local IDLE_VOLUME = 0.3 -- steady engine idle bed while grounded + stopped
local IDLE_SPEED_CUTOFF = 12 -- idle fades out by this speed (Drive Forward takes over)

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
	sound.RollOffMaxDistance = 80
	sound.Parent = body
	sound:Play()

	local smVol = 0
	local bound = true
	local conn = RunService.Heartbeat:Connect(function(dt)
		if not bound or not sound.Parent then
			return
		end
		local v = math.abs(if typeof(state.velocity) == "number" then state.velocity else 0)
		local grounded = state.onGround ~= false
		-- Idle bed when grounded + nearly stopped, full volume while revving, silent
		-- when moving (Drive Forward takes over) or airborne.
		local target = 0
		if grounded then
			if state.revActive then
				target = MAX_VOLUME
			elseif v < IDLE_SPEED_CUTOFF then
				target = IDLE_VOLUME * (1 - v / IDLE_SPEED_CUTOFF)
			end
		end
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
