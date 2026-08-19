--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: DebugFlags
--[[@description:
	Read-through for kart-system debug toggles: each flag maps to Workspace attribute
	"Kart_<NAME>", read live each call (no caching) so a mid-tick flip takes effect.
	All of them are additionally armed by Log's LogVerbose — see DebugFlags.read.

	Known flags:
	  WALL_LOG     per-tick wall-contact diagnostics in Integrator
	  OVERLAP_LOG  overlap-stuck warnings in Integrator + Wallcast
	  SLOPE_LOG    slope-overlap diagnostics in Integrator
	  STATE_LOG    end-of-tick state dump in Integrator
	  PHASE_LOG    ground/landing/state prints (OR'd with workspace.KartGroundDebug)
	  SLOPE_ENTRY  slope-entry/exit transition prints
	  WALLHIT_LOG  moveAndSlide wall-hit prints (full path + class) and red-highlights
	               the blocker with a nameplate. THE ONE FOR "what is this invisible wall".
	  WallViz      3D solver viz: swept wall volume + hit normals + depenetration
	               (SimViz; also drawn by the server bot sim)
	  STOP_LOG     fires when velocity drops >0.5 studs/sec in one tick with reason
	               + contact info. THE ONE FOR "kart stuck, velocity dropped".
	  CAMERA_LOG   per-frame chase-camera trace: lens height and its delta against the three
	               channels that can move it (anchor / ground clamp / occlusion boom), plus dt.
	               THE ONE FOR "the camera shakes up and down".
	  AIR_LOG      airborne momentum trace (takeoff / wall re-aim / landing) +
	               [AIR-FLIP] warns when the heading jumps >25 deg in one tick.
	               THE ONE FOR "kart switched direction mid-air / on landing".
]]

local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Scripts")
local Log = require(Shared:WaitForChild("Log"))
local LiveAttr = require(script.Parent:WaitForChild("LiveAttr"))

local DebugFlags = {}

-- "Kart_" .. name every call was a string build + hash per read, in loops that call read() every
-- frame per kart. Built once per flag; LiveAttr keeps the value itself fresh off the changed signal.
local attrName: { [string]: string } = {}

-- Two switches, not one: the Kart_<NAME> attribute picks WHICH trace, Log's LogVerbose arms them at
-- all. Every one of these is saved into the place the moment it is toggled in Studio, so a flag left
-- on ships — Kart_AIR_LOG was live for a while, printing per tick for every kart in the air. Studio
-- arms itself, so nothing changes while building; a live server needs LogVerbose set deliberately.
function DebugFlags.read(name: string): boolean
	local attr = attrName[name]
	if not attr then
		attr = "Kart_" .. name
		attrName[name] = attr
	end
	return LiveAttr.bool(attr, false) and Log.isVerbose()
end

return DebugFlags
