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
	line: string,
	-- The line art's true pixel aspect (width / height). The controller sizes the Line box to THIS,
	-- so every banner's rule spans the same width: the four uploads range from 8.4 to 46.9, and a
	-- fixed box just letterboxed the squarer ones down to a third of the frame.
	lineAspect: number,
	-- Which motion the controller plays it with: "slam" (default), "alert" or "pop".
	motion: string?,
	hold: number?, -- seconds the banner sits at full before it leaves (default HOLD in the controller)
	-- Resting size as a fraction of the authored frame. 1 = exactly as drawn in Studio; below that for
	-- a banner that fires mid-race and must not own the screen.
	scale: number?,
	-- SoundLibrary name played on the slam, and its level. nil = silent, for a beat that already has
	-- a cue elsewhere.
	sound: string?,
	soundVolume: number?,
	-- Played on the dash that draws in under the word, a beat after the sting. nil = the line is silent.
	lineSound: string?,
	lineVolume: number?,
}

return {
	Overtime = { word = "rbxassetid://86497904646976", line = "rbxassetid://104687589693528", lineAspect = 984 / 21,
		motion = "alert", sound = "Go", soundVolume = 0.9, lineSound = "Banner Dash", lineVolume = 0.6 },
	-- Shorter hold than the default: these two hand straight over to the win panel, and Match's
	-- RESULT_BANNER_LEAD is sized to the whole reveal (hold + 1.11s of stroke, drop and exit).
	Victory = { word = "rbxassetid://92276571540155", line = "rbxassetid://90828239055539", lineAspect = 1013 / 79,
		sound = "Victory Sting", soundVolume = 0.9, hold = 1.7, lineSound = "Banner Dash" },
	Defeat = { word = "rbxassetid://130679243591431", line = "rbxassetid://139100068502394", lineAspect = 1019 / 113,
		sound = "Defeat Sting", soundVolume = 0.9, hold = 1.7, lineSound = "Banner Dash" },
	-- Fires mid-race on every lap the local player completes, so it is small, quick and quieter than
	-- the others — it sits over the road, unlike the other three. This is the ONLY lap cue now: it
	-- took ownership from RaceResultsController, which played the same clip on the same event.
	Lap1 = { word = "rbxassetid://98388458270783", line = "rbxassetid://136469312595085", lineAspect = 1020 / 121,
		motion = "pop", hold = 0.8, scale = 0.78, sound = "Lap", soundVolume = 0.4,
		lineSound = "Banner Dash", lineVolume = 0.28 },
} :: { [string]: Banner }
