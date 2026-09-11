--!strict
--@title: BannerConfig
--[[@description:
	The full-screen race banners: one row per kind, each a word image plus the line that sits
	under it. Read by RaceBannerController, which drives the authored SharedUI.RaceBanner
	(Word + Line ImageLabels) — the art is picked here, the motion is in the controller.
	Every id below is verified an Image asset, not a Decal (a Decal id renders blank).
]]

export type Banner = {
	word: string,
	-- OPTIONAL: a banner with no line is the word alone, and the rule's whole beat (openLine, its dash
	-- sound, the collapse) stands down with it. Both fields go together -- an aspect with no art sizes
	-- nothing, art with no aspect letterboxes.
	line: string?,
	-- The line art's true pixel aspect (width / height). The controller sizes the Line box to THIS,
	-- so every banner's rule spans the same width: the four uploads range from 8.4 to 46.9, and a
	-- fixed box just letterboxed the squarer ones down to a third of the frame.
	lineAspect: number?,
	-- Which motion the controller plays it with: "slam" (default), "alert" or "pop".
	motion: string?,
	hold: number?, -- seconds the banner sits at full before it leaves (default HOLD in the controller)
	-- Resting size as a fraction of the authored frame. 1 = exactly as drawn in Studio; below that for
	-- a banner that fires mid-race and must not own the screen.
	scale: number?,
	-- Resting centre as a fraction of the authored frame; nil keeps the pose drawn in Studio. The rule
	-- shifts with the word, so both stay one unit.
	pos: { x: number?, y: number? }?,
	-- ...and a banner that fires OVER AND OVER picks its x fresh out of this band every play, so the
	-- twentieth lap tick does not land in the worn patch the first nineteen did. Overrides pos.x. Keep
	-- the ends off the screen edge: the word is centre-anchored, so half of it hangs past whatever x
	-- this names.
	posX: { min: number, max: number }?,
	-- What `scale` becomes for a player who turned Setting_BigBanners on; `pos` is dropped with it, so
	-- the banner plays centred at the authored size. nil = the setting does nothing to this banner.
	bigScale: number?,
	-- SoundLibrary name played on the slam, and its level. nil = silent, for a beat that already has
	-- a cue elsewhere. soundSpeed pitches it (1 = as authored).
	sound: string?,
	soundVolume: number?,
	soundSpeed: number?,
	-- A second clip layered on the SAME beat as `sound` — a flourish over the cue, not after it.
	-- `speed` is what lets a long fanfare fit a short banner.
	sting2: { name: string, volume: number?, speed: number? }?,
	-- Played on the dash that draws in under the word, a beat after the sting. nil = the line is silent.
	lineSound: string?,
	lineVolume: number?,
	-- Screen-edge wash played under the banner (Shared.HitVignette). `hold` is how long it sits at
	-- full before it ebbs, so a verdict can last as long as its word instead of flashing past it.
	-- nil = no wash, for a banner that shouldn't tint the whole screen.
	vignette: { color: Color3, strength: number, hold: number? }?,
	-- What the banner does to the CAMERA (same dials as an ability cast: FOV degrees, studs the rig
	-- backs off, 0..1 trauma). Skipped under Setting_ReducedMotion. Only for banners that fire while
	-- the player is DRIVING — the result banners play over a fixed showcase camera, and shoving that
	-- mid-cinematic wrecks the shot.
	punch: { fov: number?, dolly: number?, shake: number? }?,
}

return {
	Overtime = { word = "rbxassetid://86497904646976", line = "rbxassetid://104687589693528", lineAspect = 984 / 21,
		motion = "alert", sound = "Go", soundVolume = 0.9, lineSound = "Banner Dash", lineVolume = 0.6,
		-- Tucked under the top HUD's clock, not over the road: sudden death is about the race rather
		-- than about you, and it reads as part of the readout it changes. 0.22 is the highest the word
		-- goes before its box crosses the lap counter (half of a 0.46-scaled word is ~0.114 screens).
		scale = 0.46, pos = { x = 0.5, y = 0.22 }, bigScale = 1 },
	-- Shorter hold than the default: these two hand straight over to the win panel, and Match's
	-- RESULT_BANNER_LEAD is sized to the whole reveal (hold + 1.11s of stroke, drop and exit).
	Victory = { word = "rbxassetid://92276571540155", line = "rbxassetid://90828239055539", lineAspect = 1013 / 79,
		sound = "Victory Sting", soundVolume = 0.9, hold = 1.7, lineSound = "Banner Dash",
		vignette = { color = Color3.fromRGB(255, 205, 70), strength = 0.9, hold = 1.2 } },
	Defeat = { word = "rbxassetid://130679243591431", line = "rbxassetid://139100068502394", lineAspect = 1019 / 113,
		sound = "Defeat Sting", soundVolume = 0.9, hold = 1.7, lineSound = "Banner Dash",
		vignette = { color = Color3.fromRGB(235, 55, 55), strength = 0.8, hold = 1.2 } },
	-- THE ROUND'S verdict, not the match's (docs/series-mode). Deliberately LESSER than the two above:
	-- smaller, shorter, and a wash that ebbs almost at once, because three of these play across a
	-- best-of-three and the match's own banner has to still outrank them at the end. They share the
	-- word family's rule art -- only the word itself differs.
	--
	-- The whole reveal has to fit RoundConfig.SeriesRoundEndTime, which is the beat the karts sit
	-- parked for: hold plus the controller's ~1.11s of stroke, drop and exit. At 1.0 that is ~2.1s
	-- inside a 3s break. Lengthen the break before lengthening these.
	-- NO LINE on either: the word alone. The rule is the match verdict's flourish, and it is most of
	-- what makes those two land as final.
	-- The win/lose stings at FULL WEIGHT, the same as the match pair plays them: a round is won or lost
	-- outright, and a sting pitched up and turned down reads as a near miss. The restraint is all visual
	-- (smaller word, shorter hold, no rule), which is what keeps VICTORY the bigger moment.
	RoundWon = { word = "rbxassetid://118850133432667",
		sound = "Victory Sting", soundVolume = 0.9, hold = 1, scale = 0.78,
		vignette = { color = Color3.fromRGB(255, 205, 70), strength = 0.6, hold = 0.5 } },
	RoundLost = { word = "rbxassetid://138794687596027",
		sound = "Defeat Sting", soundVolume = 0.9, hold = 1, scale = 0.78,
		vignette = { color = Color3.fromRGB(235, 55, 55), strength = 0.55, hold = 0.5 } },
	-- Fires mid-race on every lap the local player completes, so it is small and quick — it sits over
	-- the road, unlike the other three. Loud, though: it competes with engine audio at speed, where the
	-- result banners play over a silent showcase. This is the ONLY lap cue now: it took ownership from
	-- RaceResultsController, which played the same clip on the same event.
	Lap1 = { word = "rbxassetid://98388458270783", line = "rbxassetid://136469312595085", lineAspect = 1020 / 121,
		-- The lap chime carries the beat and the rarity fanfare is the flourish over it, pitched up so
		-- its ~1.2s tail doesn't outlive the pop and trail into the next corner.
		-- Anywhere across the screen, a new spot each lap: this is the most-seen banner in the game and
		-- a tick that always pops in the same corner stops being read after two races.
		motion = "pop", hold = 0.8, scale = 0.42, pos = { y = 0.5 }, posX = { min = 0.18, max = 0.82 },
		bigScale = 0.78,
		sound = "Lap", soundVolume = 1, soundSpeed = 1.15,
		sting2 = { name = "Summon Rarity 2", volume = 0.95, speed = 1.25 },
		lineSound = "Banner Dash", lineVolume = 0.8,
		-- Barely a hold: this one fires mid-race, so the wash has to be gone before the next corner.
		-- The FOV pop is what makes it land as a lap CLAIMED rather than a label appearing — a tint
		-- alone reads as damage, and a lap is the one good thing that happens to you mid-race.
		vignette = { color = Color3.fromRGB(150, 255, 175), strength = 0.62, hold = 0.18 },
		punch = { fov = 7, dolly = 1.6 } },
} :: { [string]: Banner }
