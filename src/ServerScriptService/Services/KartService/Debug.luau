--!strict
--@title: ServerDebug
--[[
	Server-side kart feature flags. Mirrors Controllers/KartController/Debug
	on the client. Flip a flag to `false`, restart the server, and observe
	which server-side mechanism is causing the bad multiplayer feel.

	All flags default to true (= normal behavior). Tier 0 (barebones) below
	is the starting point for bisecting multiplayer-only rubber-banding.

	Reference map (server-side things that can affect what the client sees):

	  KartContacts   Broad-phase + impulse resolution between karts.
	                 If false: karts pass through each other on the server
	                 (and on the client predictor's contact reads). Tests
	                 whether kart-kart interactions are the multiplayer
	                 desync cause.
	  InactiveLatch  After INACTIVE_TIMEOUT of low velocity + no meaningful
	                 input, the server pauses the integrator for that kart.
	                 If false: the integrator runs every tick regardless.
	                 Tests whether the kart freezing on the server while
	                 the client predicts forward is the cause.
	  ResyncOnBurst  MAX_BUFFER_AHEAD path in Inbound. When the client's
	                 input tick lands >30 ticks past lastAppliedClientTick,
	                 the server dumps the buffer and rebootstraps.
	                 If false: large bursts get rejected as rewinds instead.
	                 Tests whether the resync path is itself producing the
	                 visible jolt.
	===== Bisection tiers — multiplayer side =====

	Tier 0 — Barebones server motion:
	  KartContacts=false, InactiveLatch=false, ResyncOnBurst=true
	  → Pair this with the client's Tier 0. Karts ignore each other; server
	    always integrates; resync still fires as a safety net. If rubber-band
	    is GONE here in multiplayer, it's a kart-kart interaction problem.

	Tier 1 — Re-enable kart contacts:
	  KartContacts=true.
	  → If rubber-band returns, the bug is in collision resolution diverging
	    between server and client predictor.

	Tier 2 — Re-enable inactive latch:
	  InactiveLatch=true.
	  → If rubber-band returns now (and wasn't there at Tier 1), the
	    snap-position-frozen issue is what your earlier log showed.

	Tier 3 — Disable resync on burst:
	  ResyncOnBurst=false.
	  → Without resync, bursts get rejected as rewinds. If the rubber-band
	    only appears with ResyncOnBurst=true, the resync path itself is
	    the trigger.
]]

-- Note: InactiveLatch = false breaks active-kart sync. The stall path in
-- Simulation.stepDriver advances lastAppliedClientTick every tick whether
-- or not an input arrived. Without the inactive latch, a kart at spawn
-- (no inputs yet) immediately stalls every tick and lastApplied runs
-- thousands of ticks past the client's clientTick in seconds. Inputs then
-- get rejected as rewinds permanently. The inactive transition is the
-- mechanism that pauses lastApplied during idle periods and resets it on
-- a meaningful input.
-- Real fix would be to stop advancing lastApplied on stall (Rocket League
-- behavior: "server repeats last input, doesn't advance the client tick").
-- That's a Simulation.luau refactor for later.
return {
	KartContacts  = true,
	InactiveLatch = true,
	ResyncOnBurst = true,
}
