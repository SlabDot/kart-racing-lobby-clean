--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: DebugFlags
--[[@description:
	Centralized read-through for kart-system debug toggles. Each named flag
	maps to a Workspace attribute "Kart_<NAME>"; setting that attribute to
	true at runtime (Studio command bar or live game) flips the flag on
	without editing source. Default (attribute absent or anything other
	than the literal boolean true) is false, matching the previous
	hardcoded `local DEBUG_X = false` semantics.

	Read strategy: live each call (no caching). Reads are cheap
	(GetAttribute is a hash lookup), debug branches gate on these so the
	check cost only matters when the flag is on, and reading live means
	flipping the attribute mid-tick takes effect immediately -- no need
	to wait for a cache boundary. Simpler than per-tick caching and the
	difference is invisible at gameplay scale.

	Known flags (each maps to attribute "Kart_<NAME>"):
	  WALL_LOG       per-tick wall-contact diagnostics in Integrator
	  OVERLAP_LOG    overlap-stuck warnings in Integrator + overlap
	                 verbose lines in Wallcast
	  SLOPE_LOG      slope-overlap diagnostics in Integrator
	  STATE_LOG      end-of-tick state dump in Integrator
	  PHASE_LOG      ground/landing/state prints in Integrator
	                 (also OR'd with workspace.KartGroundDebug)
	  SLOPE_ENTRY    slope-entry/exit transition prints
	  WALLHIT_LOG    Wallcast.sweep hit prints
	  STOP_LOG       fires when state.velocity drops by >0.5 studs/sec
	                 in one tick — shows reason (wall:<src>, kart-hit,
	                 brake, offroad, coast, drag), slide source, push
	                 source, wall contact part + dist, wall normal,
	                 yaw vs velDirAngle. THIS IS THE ONE FOR "kart
	                 stuck, velocity dropped" diagnosis.

	Toggle examples (Studio command bar):
	  workspace:SetAttribute("Kart_STOP_LOG", true)    -- velocity drops
	  workspace:SetAttribute("Kart_WALL_LOG", true)    -- wall contacts
	  workspace:SetAttribute("Kart_OVERLAP_LOG", true) -- stuck overlap
]]

local DebugFlags = {}

function DebugFlags.read(name: string): boolean
	return workspace:GetAttribute("Kart_" .. name) == true
end

return DebugFlags
