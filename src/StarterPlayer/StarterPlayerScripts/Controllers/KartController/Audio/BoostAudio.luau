--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: BoostAudio
--[[@description:
	Own-kart boost / nitro SFX, driven by the live integrator state:
	  * Turbo KICK — the instant a drift-release mini-turbo fires, a layered pair
	    "Turbo <tier>" + "Turbo <tier> v2" picked by the drift tier reached (1/2/3).
	    Both are optional, so a missing v2 just leaves the v1 kick. Gated on the boost
	    actually being granted (boostTimer rising) so a slow / stunned drift cancel
	    that earns no boost stays silent.
	  * Pad WHOOSH — a one-shot the tick a speed panel is claimed, off the sim's
	    padBoostFlag pulse so it fires even when a boost is already running.
	  * Boost LOOP — a sustained "Boost Loop" that rises while a boost is being APPLIED
	    (drift-nitro, speed panels, the NitroBoost ability) and fades the moment it isn't:
	    off the gas, braking or reversing it drops, even with time left on the clock.
	Pulls from Shared.SoundLibrary via SoundKit; a missing sound just leaves that
	layer silent — never a hard dependency.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local ContentProvider = game:GetService("ContentProvider")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local MathUtil = require(Shared:WaitForChild("Kart"):WaitForChild("Util"):WaitForChild("MathUtil"))
local SoundKit = require(Shared:WaitForChild("SoundKit"))
local BoostPadConfig = require(ReplicatedStorage:WaitForChild("Config"):WaitForChild("BoostPadConfig"))

local BoostAudio = {}

export type Handle = { detach: () -> () }

local LOOP_NAME = "Boost Loop"
local KICK_PREFIX = "Turbo " -- + tier (1/2/3) -> "Turbo 1" etc. in SoundLibrary
local KICK_V2_SUFFIX = " v2" -- layered on top: "Turbo 1 v2" etc. (fuller NOS fwoosh+backfire)
local LOOP_MAX_VOLUME = 0.34
local KICK_VOLUME = 0.4 -- primary (v1) kick
local KICK_V2_VOLUME = 0.28 -- layered v2 kick, quieter so the stacked pair doesn't clip
local PAD_VOLUME = BoostPadConfig.SoundVolume
local POP_VOLUME = 0.38 -- per-kart exhaust crackle / backfire on boost (stats.Sounds.BoostPop)
local VOLUME_TAU = 0.06

local alpha = MathUtil.expAlpha

function BoostAudio.attach(kartModel: Model, state: any, stats: any): Handle
	local body = kartModel:FindFirstChild("Body") :: BasePart?
	if not body then
		return { detach = function() end }
	end

	local sounds = if typeof(stats) == "table" and typeof(stats.Sounds) == "table" then stats.Sounds else nil
	local boostPopName = sounds and sounds.BoostPop

	-- Sustained loop (optional — silent if absent).
	local loop = SoundKit.get(LOOP_NAME)
	if loop then
		loop.Looped = true
		loop.Volume = 0
		-- Pinned, not inherited: a per-kart voice scaffolds on Roblox's 10-stud default and plays
		-- quiet under the chase cam (same trap as EngineAudio.makeLoop).
		loop.RollOffMinDistance = 60
		loop.RollOffMaxDistance = 90
		loop.Parent = body
		loop:Play()
	end

	-- The pad whoosh is built ONCE and replayed, never built per hit: a fresh Sound has to fetch and
	-- decode its asset before Play() makes any noise, and that fetch is the pad you have already driven
	-- off by the time you hear it. Two voices so pads taken back to back overlap instead of cutting.
	local padVoices: { Sound } = {}
	for _ = 1, 2 do
		local pad = SoundKit.fromId(BoostPadConfig.SoundId)
		pad.Volume = PAD_VOLUME
		pad.RollOffMinDistance = 60
		pad.RollOffMaxDistance = 90
		pad.Parent = body
		table.insert(padVoices, pad)
	end
	-- On a thread of its own: PreloadAsync yields per asset, and this runs on the mount.
	task.spawn(pcall, ContentProvider.PreloadAsync, ContentProvider, padVoices)
	local padNext = 1

	local lastTier = 0 -- peak drift tier seen during the current slide
	local prevBoosting = false
	local lVol = 0
	local bound = true

	local conn = RunService.Heartbeat:Connect(function(dt)
		if not bound or not body.Parent then
			return
		end

		-- Track the peak tier while drifting; it's reset in-state on release, so we
		-- capture it here for the kick that fires the same frame the boost lands.
		if state.drift == true then
			local t = if typeof(state.driftTier) == "number" then state.driftTier else 0
			if t > lastTier then
				lastTier = t
			end
		end

		if state.padBoostFlag then
			state.padBoostFlag = false
			local pad = padVoices[padNext]
			padNext = padNext % #padVoices + 1
			pad.TimePosition = 0
			pad:Play()
		end

		-- Two different questions. `granted` is the boost LANDING -- a moment, and the payoff for the
		-- slide, so it fires even if you happen to be off the gas. `applied` is whether the boost is
		-- doing anything right now, which is what a SUSTAINED loop may claim.
		local granted = (if typeof(state.boostTimer) == "number" then state.boostTimer else 0) > 0
		local applied = state.boostActive == true

		-- Boost just granted: if we were mid-drift, it's a drift-release mini-turbo —
		-- fire the tiered kick. (Non-drift boosts have lastTier == 0 and stay quiet
		-- here; the NitroBoost ability plays its own Ignite + the loop below covers
		-- the sustain.)
		if granted and not prevBoosting then
			-- Per-kart exhaust pop fires on ANY boost (drift-nitro, panels, NitroBoost) —
			-- the engine's signature crackle/backfire, layered over the turbo kick below.
			if boostPopName then
				SoundKit.play(boostPopName, body, POP_VOLUME)
			end
			if lastTier > 0 then
				local tier = math.clamp(lastTier, 1, 3)
				-- Layer v1 + v2 of this tier's kick for a fuller fwoosh+backfire. Each is
				-- optional (SoundKit.play no-ops if absent), so a missing v2 just leaves
				-- the v1 kick on its own.
				SoundKit.play(KICK_PREFIX .. tier, body, KICK_VOLUME)
				SoundKit.play(KICK_PREFIX .. tier .. KICK_V2_SUFFIX, body, KICK_V2_VOLUME)
			end
			lastTier = 0 -- consumed
		end

		-- Settle: once neither drifting nor boosting, drop any stale tier so a later
		-- non-drift boost can't inherit it (e.g. a drift cancelled with no boost).
		if not granted and state.drift ~= true then
			lastTier = 0
		end

		if loop then
			local target = if applied then LOOP_MAX_VOLUME else 0
			lVol = lVol + (target - lVol) * alpha(dt, VOLUME_TAU)
			loop.Volume = lVol
		end

		prevBoosting = granted
	end)

	local function detach()
		if not bound then
			return
		end
		bound = false
		conn:Disconnect()
		if loop then
			loop:Destroy()
		end
		for _, pad in padVoices do
			pad:Destroy()
		end
	end

	return { detach = detach }
end

return BoostAudio
