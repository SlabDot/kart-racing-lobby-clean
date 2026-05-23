--!strict
--@title: Debug
--[[
	Client-side kart feature flags + sub-flags.

	Top-level flags (gate whole mechanisms):
	  Predict, Reconcile, Replay, Slide, Interp, HRPSync, RemoteInterp,
	  RemoteHRPSync.

	Sub-flags (diagnose what specifically inside reconcile/replay/slide
	is producing the rubber-band):

	  ReplayMaxDepth      Cap how many ticks the replay loop processes.
	                      Set to small number (e.g. 4) to test the "cheap
	                      fix" — accept a small fixed lag instead of full
	                      replay. If glitch goes away, replay depth is the
	                      cause; replay non-determinism compounds with
	                      every tick.

	  ReplayWithContacts  If false, replay zeros out preTickContacts
	                      (kart-kart contact info) before each Tick.run.
	                      Tests whether contact resolution between karts
	                      is the source of replay divergence. If glitch
	                      goes away with this off, the predictor and
	                      server see different contact configurations
	                      during replay vs original prediction (other
	                      karts have moved).

	  SlideMaxPos         Position slide clamp (studs). Default 12. Lower
	                      = corrections snap more visibly but don't drift
	                      long. Higher = smoother but slower.

	  SlideTau            Slide decay time constant (seconds). Default
	                      0.15. Lower = correction completes faster
	                      (snappier feel). Higher = smoother but
	                      laggier visual.
]]

export type Profile = {
	Predict: boolean,
	Reconcile: boolean,
	Replay: boolean,
	Slide: boolean,
	Interp: boolean,
	HRPSync: boolean,
	RemoteInterp: boolean,
	RemoteHRPSync: boolean,

	-- Sub-flags. Defaults reproduce the original behavior so existing
	-- profiles work unchanged.
	ReplayMaxDepth: number,
	ReplayWithContacts: boolean,
	PredictWithContacts: boolean,
	SlideMaxPos: number,
	SlideTau: number,

	-- Visual debug (3D in-world arrows/rays/ghosts). Toggle individually.
	Viz: boolean,                -- master switch — all viz off if false
	VizVelocity: boolean,        -- green velocity vector
	VizGround: boolean,          -- blue downward ground probe ray
	VizSnap: boolean,            -- yellow line: snap.position vs predicted
	VizSlide: boolean,           -- magenta line: rendered vs predicted
	VizContacts: boolean,        -- red lines to contact-detected karts
	VizRemoteGhost: boolean,     -- cyan ghosts at remote SnapPosition (predictor's view)
	                              -- vs white ghost at rendered position
}

local function baseDefaults(): Profile
	return {
		Predict = true, Reconcile = true, Replay = true, Slide = true,
		Interp = true, HRPSync = true, RemoteInterp = true, RemoteHRPSync = true,
		ReplayMaxDepth = math.huge,
		ReplayWithContacts = true,
		PredictWithContacts = true,
		-- Bumped from 12 to 30 studs and tau 0.15 -> 0.25 so frame-hitch
		-- catch-up bursts (up to 5 ticks ≈ 8 studs typical, occasionally
		-- larger if RTT bursts) get absorbed as a smooth visible drift
		-- instead of a hard pop. Trade-off: corrections take ~0.75s to
		-- complete instead of 0.45s — slower convergence, no rubber-band.
		SlideMaxPos = 30,
		SlideTau = 0.25,
		Viz = false,
		VizVelocity = true,
		VizGround = true,
		VizSnap = true,
		VizSlide = true,
		VizContacts = true,
		VizRemoteGhost = true,
	}
end

local function mix(overrides: { [string]: any }): Profile
	local p = baseDefaults()
	for k, v in overrides do
		(p :: any)[k] = v
	end
	return p :: Profile
end

local Profiles: { [string]: Profile } = {
	-- Tier 0 — snapshot-only motion.
	Barebones = mix({
		Predict = false, Reconcile = true, Replay = false, Slide = false,
		Interp = false, RemoteInterp = false,
	}),

	-- Pure client mechanics: local prediction, no network correction.
	ClientMechanics = mix({
		Reconcile = false, Replay = false, Slide = false, RemoteInterp = false,
	}),

	-- Reconcile without replay. Adopts snap pose as-is. Big visible lag.
	ReconcileRaw = mix({
		Replay = false, Slide = false, RemoteInterp = false,
	}),

	-- Reconcile + replay, no slide, no remote smoothing.
	ReconcileReplay = mix({
		Slide = false, RemoteInterp = false,
	}),

	-- Same but with remote smoothing.
	ReconcileReplayRemote = mix({
		Slide = false,
	}),

	-- Slide-decay smoothing added.
	WithSlide = mix({
		RemoteInterp = false,
	}),

	-- Full system.
	Full = mix({}),

	-- Option 1 — disable local predictor contacts entirely.
	-- Predictor doesn't compute kart-kart bump impulses; server resolves
	-- contacts and replicates the result. Eliminates the predicted-vs-
	-- snap-pose mismatch that causes rubber-band. Cost: bumps feel softer
	-- and ~50ms laggy on the moment of contact. Best test for whether
	-- predictor contacts are the source of the rubber-band.
	NoPredictorContacts = mix({
		PredictWithContacts = false,
	}),

	-- Full + 3D visual debug. Velocity vectors, ground probes, snap
	-- deltas, slide offsets, contact lines, and remote-kart ghosts
	-- showing the divergence between the predictor's view and the
	-- rendered visual.
	Viz = mix({
		Viz = true,
	}),

	-- Just the viz, ALL flags showing. Best diagnostic profile.
	VizDiag = mix({
		Viz = true,
		PredictWithContacts = false,  -- isolate contacts as a variable
	}),

	-- ===== Diagnostic profiles for sub-flag bisection =====

	-- Cap replay at 4 ticks. Tests if replay depth itself is the divergence
	-- source (option 1 from chat). 4 ticks ≈ 66 ms fixed lag, slide hides.
	ReplayCapped = mix({
		ReplayMaxDepth = 4,
	}),

	-- Replay runs without kart-kart contacts. Tests if contact resolution
	-- during replay is producing different results than original prediction.
	-- If glitch goes away with this profile, contacts are the source.
	ReplayNoContacts = mix({
		ReplayWithContacts = false,
	}),

	-- Both diagnostics combined. If THIS still glitches, the divergence
	-- isn't from replay at all — it's somewhere else.
	ReplayDiagAll = mix({
		ReplayMaxDepth = 4,
		ReplayWithContacts = false,
	}),
}

-- ===== Active profile =====
return Profiles.Viz
