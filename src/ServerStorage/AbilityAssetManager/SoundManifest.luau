--!nonstrict
-- nonstrict: Studio plugin data module (consumed by AssetManager.scaffold).
--@title: SoundManifest
--[[@description:
	The single source of truth mapping authored SoundIds onto the names the CODE
	asks for. AssetManager.scaffold's "Fill Sounds" reads this to create / fill the
	Sound instances at ReplicatedStorage.Scripts.AbilityAssets/<id>/Sounds/<name>
	(so Assets.playSound resolves them) and to materialize the loose kart / race /
	UI library under ReplicatedStorage.Scripts.SoundLibrary.

	HOW IT WAS BUILT: the descriptive dump names (e.g. "RPG Launch", "Shield
	Activate") were mapped onto the canonical (ability, Sounds/<Name>) the code +
	the scanner SUPPLEMENT actually look up. Entries flagged `-- assumed` are a
	best-guess name match — verify them. Entries under TODO have NO authored sound
	yet; the report will keep showing them EMPTY until an id is added here.

	Each entry: { id = "rbxassetid://…", volume? = number, looped? = boolean }.
	`volume`/`looped` are authoring defaults — runtime playSound() still passes its
	own volume, so these only matter for previewing and for looped ambiences.
]]

return {
	-- ── ability sounds (resolve via Assets.playSound) ────────────────────────
	-- Keys are the ability id + the exact name the code / scanner-supplement uses.
	ABILITY = {
		BlackHole = {
			Hum = { id = "rbxassetid://99614163408851", volume = 0.5, looped = true },
		},
		Shield = {
			Raise = { id = "rbxassetid://92508325315497", volume = 0.5 }, -- "Shield Activate"
			Break = { id = "rbxassetid://132440411194277", volume = 0.5 },
		},
		CloneCar = {
			Spawn = { id = "rbxassetid://132909565415882", volume = 0.5 }, -- "Clone Car Summon"
			Despawn = { id = "rbxassetid://127395989701510", volume = 0.5 }, -- "Clone Car Disappear"
		},
		TNTDrop = {
			Boom = { id = "rbxassetid://122187423860473", volume = 0.5 }, -- "TNT Explosion"
		},
		Jump = {
			-- ⚠ "Cartoon Jump Boing" in the dump carries the SAME id as "TNT Explosion"
			-- (122187423860473) — almost certainly a copy-paste slip. Swap in the real
			-- boing id when you have it.
			Boing = { id = "rbxassetid://121239947807350", volume = 0.5 },
		},
		Rocket = {
			Launch = { id = "rbxassetid://134234282750006", volume = 0.7 }, -- "RPG Launch"
			Boom = { id = "rbxassetid://96662759315985", volume = 1.0 }, -- "RPG Impact"
		},
		BalloonBoost = {
			Liftoff = { id = "rbxassetid://94819162884405", volume = 0.7 }, -- "Balloon Inflate" -- assumed
			Pop = { id = "rbxassetid://106443240427474", volume = 0.6 },
		},
		Shockwave = {
			Boom = { id = "rbxassetid://76684529375710", volume = 1.0 },
		},
		Magnetizer = {
			Chime = { id = "rbxassetid://109437738170537", volume = 0.8, looped = true }, -- "Magnet Hum" -- assumed (hum≈chime)
		},
		GiantMode = {
			Grow = { id = "rbxassetid://133931650309577", volume = 0.8 },
			Shrink = { id = "rbxassetid://76407377038215", volume = 0.6 },
		},
		MiniMode = {
			Grow = { id = "rbxassetid://133931650309577", volume = 0.7 }, -- revert-to-normal
			Shrink = { id = "rbxassetid://135090158011354", volume = 0.7 }, -- "Shrink v2"
		},
		Invisibility = {
			Vanish = { id = "rbxassetid://103870210580091", volume = 0.6 }, -- "Invisability On"
			Reappear = { id = "rbxassetid://128832437224710", volume = 0.7 }, -- "Invisability Off"
		},
		NitroBoost = {
			-- Ability kick; the kart's sustained boost loop (BoostAudio) layers on top.
			Ignite = { id = "rbxassetid://96911548069188", volume = 0.9 }, -- "Volta" (electric surge) -- assumed
			-- Fizzle: no clear sound in the dump yet; the ability no-ops without it.
		},

		-- These have no direct Assets.playSound call yet, but the scanner SUPPLEMENT
		-- expects them, so filling them clears the report and they're ready to wire.
		BEWARE = {
			Jumpscare = { id = "rbxassetid://109968907278392", volume = 0.8 },
		},
		OilSpill = {
			Slip = { id = "rbxassetid://88787479437491", volume = 0.5 }, -- "Oil Spill"
		},
		SlimeThrow = {
			Throw = { id = "rbxassetid://100570545394344", volume = 0.5 }, -- "Slime Throw"
			Splat = { id = "rbxassetid://88060461292473", volume = 0.5 }, -- "Slime Splat Impact"
		},
		SmokeScreen = {
			Hiss = { id = "rbxassetid://80036470263489", volume = 0.5, looped = true }, -- "Smoke Bomb Loop" -- assumed
		},
		SpikeStrip = {
			TirePop = { id = "rbxassetid://84934212823962", volume = 0.5 }, -- "Tire Pop"
		},
		CutTheBrakes = {
			Screech = { id = "rbxassetid://83988200070755", volume = 0.5 }, -- "Car Screech" -- assumed (alt "Tire Screech" 115262469683867)
		},
		TripMine = {
			Alarm = { id = "rbxassetid://127739788923279", volume = 0.5 }, -- "Tripmine Set" -- assumed (arm/alarm)
		},
	},

	-- ── loose library: kart / race / UI sounds (no ability home) ─────────────
	-- Materialized flat under ReplicatedStorage.Scripts.SoundLibrary/<name> so they
	-- exist in ReplicatedStorage for whatever wires the engine / race systems.
	LIBRARY = {
		-- engine / movement
		{ name = "Car Idle", id = "rbxassetid://102934372423077", looped = true },
		{ name = "Drive Forward", id = "rbxassetid://130230011783464" },
		-- Redline: the top-end engine layer EngineAudio crossfades in above Drive
		-- (higher/whinier). Engine Air Loop: the free-rev whine while airborne.
		{ name = "Redline", id = "rbxassetid://85626495468779", looped = true },
		{ name = "Engine Air Loop", id = "rbxassetid://103316529820643", looped = true },
		{ name = "Reverse Engine", id = "rbxassetid://130318476827216" },
		-- Turbo kicks: BoostAudio plays "Turbo N" AND "Turbo N v2" layered together.
		{ name = "Turbo 1", id = "rbxassetid://93235786973883" },
		{ name = "Turbo 1 v2", id = "rbxassetid://106793382382005" },
		{ name = "Turbo 2", id = "rbxassetid://129612274235248" },
		{ name = "Turbo 2 v2", id = "rbxassetid://82356661571852" },
		{ name = "Turbo 3", id = "rbxassetid://94450491094118" },
		{ name = "Turbo 3 v2", id = "rbxassetid://125568715057201" },
		{ name = "Boost Loop", id = "rbxassetid://111970044180088", looped = true },
		-- tyres / surface
		{ name = "Drift Skid", id = "rbxassetid://127640952499743" },
		{ name = "Tire Screech", id = "rbxassetid://115262469683867" },
		{ name = "Car Skid Loop", id = "rbxassetid://135323237338265", looped = true },
		{ name = "Scuff", id = "rbxassetid://110649961173603" },
		{ name = "Car Scrape", id = "rbxassetid://111539387147437" },
		-- impacts / air
		{ name = "Hop", id = "rbxassetid://88206236385149" },
		{ name = "Land", id = "rbxassetid://135143275967334" },
		{ name = "Wall Slam", id = "rbxassetid://131520300229125" },
		{ name = "Car Bump", id = "rbxassetid://137582423207576" },
		{ name = "Car Slam", id = "rbxassetid://86557030712478" },
		-- race / UI
		{ name = "Coin", id = "rbxassetid://140732599496427" },
		{ name = "Go", id = "rbxassetid://74213246213795" },
		{ name = "Lap", id = "rbxassetid://134027314657850" },
		{ name = "Finish", id = "rbxassetid://115665036785232" },
		-- unmatched extras (kept so the ids aren't lost; rehome when wired)
		{ name = "TNT Fuse", id = "rbxassetid://103607738665997" },
		{ name = "Tripmine Explosion", id = "rbxassetid://86768467751517" },
		{ name = "Volta", id = "rbxassetid://96911548069188" },
		-- parked turbo-kick candidates (the dump's "Maybe Turbo" pair) — ids saved;
		-- swap one into a "Turbo N"/"Turbo N v2" slot above once you've picked it.
		{ name = "Turbo Alt A", id = "rbxassetid://82685932934779" }, -- "Maybe Turbo idk"
		{ name = "Turbo Alt B", id = "rbxassetid://71636860075833" }, -- "Maybe Turbo idkas well"
		-- looped alternative to "Reverse Engine" (the dump's "Reverse Loop"); rehome
		-- onto Reverse Engine's id if it sounds better in the kart.
		{ name = "Reverse Loop", id = "rbxassetid://123675018458924", looped = true },
	},

	-- ── TODO: abilities the code asks for but the dump had no clear sound for ──
	-- Add an ABILITY entry above once you pick an id:
	--   UFO          / Hum          (no match left; needs a sci-fi hum)
	--   NitroBoost   / Fizzle       (the burnout-end sputter; Ignite is wired to "Volta")
	--   FreakyFriday / Chime        (no match in this dump)
}
