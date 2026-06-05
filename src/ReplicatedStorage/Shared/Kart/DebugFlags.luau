--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: DebugFlags
--[[@description:
	Read-through for kart-system debug toggles. Each named flag maps to Workspace
	attribute "Kart_<NAME>"; setting it true at runtime flips the flag on without
	editing source. Read live each call (no caching) so a mid-tick flip takes effect
	immediately.

	Known flags:
	  WALL_LOG     per-tick wall-contact diagnostics in Integrator
	  OVERLAP_LOG  overlap-stuck warnings in Integrator + Wallcast
	  SLOPE_LOG    slope-overlap diagnostics in Integrator
	  STATE_LOG    end-of-tick state dump in Integrator
	  PHASE_LOG    ground/landing/state prints (OR'd with workspace.KartGroundDebug)
	  SLOPE_ENTRY  slope-entry/exit transition prints
	  WALLHIT_LOG  Wallcast.sweep hit prints
	  STOP_LOG     fires when velocity drops >0.5 studs/sec in one tick with reason
	               + contact info. THE ONE FOR "kart stuck, velocity dropped".
]]

local DebugFlags = {}

function DebugFlags.read(name: string): boolean
	return workspace:GetAttribute("Kart_" .. name) == true
end

return DebugFlags
