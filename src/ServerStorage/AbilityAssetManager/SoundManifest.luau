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

	Each entry: { id = "rbxassetid://…", volume? = number, looped? = boolean, folder? = string }.
	`volume`/`looped` are authoring defaults — runtime playSound() still passes its
	own volume, so these only matter for previewing and for looped ambiences. `folder`
	("Engine", "Karts/Kart1", …) nests the Sound under SoundLibrary/<folder>; Fill Sounds
	MOVES an existing flat Sound into place (SoundKit looks up by name recursively, so the
	subfolders are purely organisational).
]]

-- Shared engine ids reused as the DEFAULT id for each kart's per-role sound, so a kart
-- whose distinct voice hasn't been authored yet still plays. Swap the id on the per-kart
-- entry below (not here) to give one kart its own sound.
local KART_IDLE_DEFAULT = "rbxassetid://102934372423077" -- "Car Idle"
local KART_DRIVE_DEFAULT = "rbxassetid://130230011783464" -- "Drive Forward"
local KART_REVERSE_DEFAULT = "rbxassetid://130318476827216" -- "Reverse Engine"
local KART_POP_DEFAULT = "rbxassetid://84460135523378" -- "Turbo 1" (turbo/exhaust pop)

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
			-- Rides the thrown crate for the whole arc; same id as the loose "TNT Fuse" library entry.
			Fuse = { id = "rbxassetid://103607738665997", volume = 0.45 },
		},
		Jump = {
			-- ⚠ "Cartoon Jump Boing" in the dump carries the SAME id as "TNT Explosion"
			-- (122187423860473) — almost certainly a copy-paste slip. Swap in the real
			-- boing id when you have it.
			Boing = { id = "rbxassetid://121239947807350", volume = 0.3 },
		},
		Rocket = {
			Launch = { id = "rbxassetid://134234282750006", volume = 0.7 }, -- "RPG Launch"
			Boom = { id = "rbxassetid://96662759315985", volume = 1.0 }, -- "RPG Impact"
		},
		BalloonBoost = {
			Liftoff = { id = "rbxassetid://94819162884405", volume = 0.35 }, -- "Balloon Inflate" -- assumed
			Pop = { id = "rbxassetid://106443240427474", volume = 0.3 },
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
			Reappear = { id = "rbxassetid://130821183412989", volume = 0.7 }, -- "Invisability Off"
		},
		NitroBoost = {
			-- Ability kick; the kart's sustained boost loop (BoostAudio) layers on top.
			Turbo = { id = "rbxassetid://72099079273730", volume = 0.5 },
			["Turbo Fizz"] = { id = "rbxassetid://106793382382005", volume = 0.3, looped = true },
		},
		BEWARE = {
			Spawn = { id = "rbxassetid://132909565415882", volume = 0.85 }, -- shares CloneCar/Spawn's id (placeholder)
		},
		FreakyFriday = {
			-- The ability also tries the misspelling "Car Dissapear" as a fallback; author the
			-- correct spelling only.
			["Car Disappear"] = { id = "rbxassetid://127395989701510", volume = 0.8 },
			["Car Summon"] = { id = "rbxassetid://132909565415882", volume = 0.8 }, -- placeholder, shared
		},
		UFO = {
			Hovering = { id = "rbxassetid://113043912841839", volume = 1.0, looped = true },
		},
		DiveStomp = {
			Stomp = { id = "rbxassetid://135143275967334", volume = 0.8 }, -- shares LIBRARY "Land"
		},
		DiscoFever = {
			DiscoMusic = { id = "rbxassetid://104840385428051", volume = 0.8 },
		},

		-- These have no direct Assets.playSound call yet, but the scanner SUPPLEMENT
		-- expects them, so filling them clears the report and they're ready to wire.
		OilSpill = {
			Spill = { id = "rbxassetid://83142908560059", volume = 0.5 }, -- "Oil Spill" (the cast)
			Skid = { id = "rbxassetid://126154157919520", volume = 0.5 }, -- "Oil spilling Player Affected"
		},
		SlimeThrow = {
			Throw = { id = "rbxassetid://121676585859035", volume = 0.5 }, -- "Slime Throw"
			Splat = { id = "rbxassetid://93024904400542", volume = 0.5 }, -- "Slime Splat Impact"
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

	-- ── skin overrides (resolve via Assets.playSound's skinId branch) ────────
	-- [abilityId][skinId][name] -> AbilityAssets/<id>/Skins/<skinId>/Sounds/<name>. The name MUST
	-- match the base ability's, or it overrides nothing -- except where the skin adds a beat the
	-- base has no equivalent for (BalloonBoost/Wind: balloons float, only a wing makes wind).
	SKIN = {
		BlackHole = {
			BlackHole_Tornado = {
				Hum = { id = "rbxassetid://121860342301309", volume = 0.5, looped = true }, -- funnel roar, not a collapse
			},
		},
		BalloonBoost = {
			BalloonBoost_Paraglider = {
				Wind = { id = "rbxassetid://110473577428559", volume = 0.3, looped = true }, -- held for the whole glide
			},
		},
	},

	-- ── loose library: kart / race / UI sounds (no ability home) ─────────────
	-- Materialized under ReplicatedStorage.Sounds.SoundLibrary/<folder>/<name>. SoundKit
	-- resolves by name RECURSIVELY, so the folders are organisational only.
	LIBRARY = {
		-- ── Engine (shared defaults; per-kart voices fall back to these ids) ─────
		{ name = "Car Idle", id = "rbxassetid://102934372423077", looped = true, folder = "Engine" },
		{ name = "Drive Forward", id = "rbxassetid://130230011783464", folder = "Engine" },
		-- Engine Air Loop: the free-rev whine while airborne.
		-- No "Redline" row: 85626495468779 is bugged, so EngineAudio's top-end layer stays
		-- silent (every use is nil-guarded) until a replacement id is uploaded.
		{ name = "Engine Air Loop", id = "rbxassetid://103316529820643", looped = true, folder = "Engine" },
		{ name = "Reverse Engine", id = "rbxassetid://130318476827216", folder = "Engine" },
		-- looped alt to "Reverse Engine"; rehome onto its id if it sounds better.
		{ name = "Reverse Loop", id = "rbxassetid://123675018458924", looped = true, folder = "Engine" },

		-- ── Boost / turbo (BoostAudio plays "Turbo N" AND "Turbo N v2" layered) ──
		{ name = "Turbo 1", id = "rbxassetid://84460135523378", folder = "Boost" },
		{ name = "Turbo 1 v2", id = "rbxassetid://106793382382005", folder = "Boost" },
		{ name = "Turbo 2", id = "rbxassetid://129612274235248", folder = "Boost" },
		{ name = "Turbo 2 v2", id = "rbxassetid://82356661571852", folder = "Boost" },
		{ name = "Turbo 3", id = "rbxassetid://94450491094118", folder = "Boost" },
		{ name = "Turbo 3 v2", id = "rbxassetid://125568715057201", folder = "Boost" },
		{ name = "Boost Loop", id = "rbxassetid://111970044180088", looped = true, folder = "Boost" },
		-- parked turbo-kick candidates (the dump's "Maybe Turbo" pair) — ids saved.
		{ name = "Turbo Alt A", id = "rbxassetid://82685932934779", folder = "Boost" }, -- "Maybe Turbo idk"
		{ name = "Turbo Alt B", id = "rbxassetid://71636860075833", folder = "Boost" }, -- "Maybe Turbo idkas well"

		-- ── Tyres / surface ─────────────────────────────────────────────────────
		{ name = "Drift Skid", id = "rbxassetid://127640952499743", folder = "Tyres" },
		{ name = "Tire Screech", id = "rbxassetid://115262469683867", folder = "Tyres" },
		{ name = "Car Skid Loop", id = "rbxassetid://135323237338265", looped = true, folder = "Tyres" },
		{ name = "Scuff", id = "rbxassetid://110649961173603", folder = "Tyres" },
		{ name = "Car Scrape", id = "rbxassetid://111539387147437", folder = "Tyres" },

		-- ── Impacts / air ───────────────────────────────────────────────────────
		{ name = "Hop", id = "rbxassetid://88206236385149", folder = "Impacts" },
		{ name = "Land", id = "rbxassetid://135143275967334", folder = "Impacts" },
		{ name = "Wall Slam", id = "rbxassetid://131520300229125", folder = "Impacts" },
		{ name = "Car Bump", id = "rbxassetid://137582423207576", folder = "Impacts" },
		{ name = "Car Slam", id = "rbxassetid://86557030712478", folder = "Impacts" },

		-- ── Knock-props (training): the kick sound per prop kind, see BounceBallController ──
		{ name = "Ball Hit", id = "rbxassetid://97013191587260", volume = 1.2, folder = "Props" },
		{ name = "Crate Hit", id = "rbxassetid://81629588521032", volume = 1.2, folder = "Props" },
		{ name = "Barrel Hit", id = "rbxassetid://127217916118875", volume = 1.2, folder = "Props" },
		{ name = "Traffic Cone Hit", id = "rbxassetid://95895084690102", volume = 1.2, folder = "Props" },
		{ name = "Wheel Hit", id = "rbxassetid://110398254079899", volume = 1.2, folder = "Props" },
		-- Held while a knocked wheel is still spinning (KartKnock's spin loop), so it must loop.
		{ name = "Wheel Spin", id = "rbxassetid://86342160093649", volume = 0.35, looped = true, folder = "Props" },

		-- ── Character (the LOCAL player's avatar only — CharacterSfxController) ──
		{ name = "Footstep 1", id = "rbxassetid://103303399608382", volume = 0.5, folder = "Character" },
		{ name = "Footstep 2", id = "rbxassetid://85802584683731", volume = 0.5, folder = "Character" },
		{ name = "Character Jump", id = "rbxassetid://73008256975151", volume = 0.6, folder = "Character" },

		-- ── Race / UI ───────────────────────────────────────────────────────────
		-- The Volts pickup cue (VoltDropConfig.CollectSound). Named "Coin" from before the currency was
		-- branded Volts; the name is what VoltPickupController asks for, so it stays.
		{ name = "Coin", id = "rbxassetid://82470298955910", folder = "Race" },
		{ name = "Go", id = "rbxassetid://74213246213795", folder = "Race" },
		{ name = "Lap", id = "rbxassetid://134027314657850", folder = "Race" },
		{ name = "Finish", id = "rbxassetid://115665036785232", folder = "Race" },
		-- Banner stings (Config.BannerConfig -> RaceBannerController).
		{ name = "Victory Sting", id = "rbxassetid://131780076596311", volume = 0.7, folder = "Race" },
		{ name = "Defeat Sting", id = "rbxassetid://96564625133350", volume = 0.7, folder = "Race" },
		-- The dash under a banner's word, drawn a beat after it lands (BannerConfig.lineSound). Short by
		-- necessity: the line tears open in ~0.26s and a longer whoosh is still going when it has settled.
		{ name = "Banner Dash", id = "rbxassetid://9120996719", volume = 0.5, folder = "Race" },

		-- Ability-bar press cues (InGameHud/AbilitySlots). Keep both under ~1s: they fire on every
		-- press, and a cue longer than the press is still playing when the next one lands.
		{ name = "Ability Cast", id = "rbxassetid://93559396055838", folder = "UI" },
		{ name = "Ability Denied", id = "rbxassetid://79421786645116", folder = "UI" },
		-- One tick per second of a phase clock (vote / selection). Authored quiet: it fires ~10 times
		-- a phase, so at hit level it nags.
		{ name = "Timer Tick", id = "rbxassetid://88100075010819", volume = 0.35, folder = "UI" },
		-- PARKED, nothing plays it yet: the 6.5s "Based Logo Overdrive WOW" sting. Intended for a logo
		-- reveal (boot intro / a big win beat) — wire it when that moment exists.
		{ name = "Logo Sting", id = "rbxassetid://95134665043844", volume = 0.8, folder = "UI" },
		-- The two toast voices (Notice.ok / Notice.fail). A toast says which it was by COLOUR, so these
		-- carry the same split in sound and must stay short — several can land in a row after a purchase.
		{ name = "Notif Good", id = "rbxassetid://96152422213058", volume = 0.45, folder = "UI" },
		{ name = "Notif Bad", id = "rbxassetid://136159784468160", volume = 0.45, folder = "UI" },

		-- ── Summon (rarity stings + the wheel reveal) ────────────────────────────
		-- One sting per tier, indexed by RarityConfig.rank — every payoff that has a rarity picks its
		-- cue by number (the wheel's lid, a garage unlock, a winner showcase), so the four must stay a
		-- contiguous 1..4 and must escalate: a Common that sounds like a Mythic has nowhere left to go.
		{ name = "Summon Rarity 1", id = "rbxassetid://107770222688479", volume = 0.5, folder = "Summon" },
		{ name = "Summon Rarity 2", id = "rbxassetid://86127780394402", volume = 0.5, folder = "Summon" },
		{ name = "Summon Rarity 3", id = "rbxassetid://77816295110806", volume = 0.5, folder = "Summon" },
		{ name = "Summon Rarity 4", id = "rbxassetid://108568255790173", volume = 0.5, folder = "Summon" },
		-- The lid and the payoff. The stings above ride over the lid; these two are the wheel's own
		-- voice, so a Basic and a Golden open the same way and only the sting differs.
		{ name = "Wheel Open", id = "rbxassetid://121342521566914", volume = 0.5, folder = "Summon" },
		{ name = "Wheel Obtain", id = "rbxassetid://89232301178142", volume = 0.5, folder = "Summon" },

		-- ── Music ────────────────────────────────────────────────────────────────
		-- Deliberately NOT in the library: a Sound replicated to the client is downloaded and decoded
		-- whether or not it ever plays (~10 MB per stereo minute), so music lives as raw ids in
		-- MusicConfig.Sets only and the client builds one Sound for the playing track.

		-- ── Misc (kept so the ids aren't lost; rehome when wired) ────────────────
		{ name = "TNT Fuse", id = "rbxassetid://103607738665997", folder = "Misc" },
		{ name = "Tripmine Explosion", id = "rbxassetid://86768467751517", folder = "Misc" },
		{ name = "Volta", id = "rbxassetid://96911548069188", folder = "Misc" },
		-- ── Garage spray cans (GarageAudio.sprayed) ──────────────────────────────
		-- Buying a WRAP or a SKIN is the one purchase whose product is paint, so it gets its own
		-- payoff instead of the shared Purchase chime: the can rattles, then it sprays. The shake is
		-- the wind-up and has to stay ahead of the hiss — SPRAY_DELAY in GarageAudio owns that gap.
		-- Two hisses, not one, so a wrap and a skin don't sound like the same purchase.
		{ name = "Spray Can Shake", id = "rbxassetid://106266256306777", volume = 0.45, folder = "Garage" },
		{ name = "Spraypaint", id = "rbxassetid://87272726343109", volume = 0.5, folder = "Garage" }, -- wraps
		{ name = "Spray Paint v2", id = "rbxassetid://138394335846442", volume = 0.5, folder = "Garage" }, -- skins

		-- ── PER-KART ENGINE VOICES (KartConfigs/KartN.Sounds) ────────────────────
		-- EngineAudio/BoostAudio look these per-kart names up first, falling back to the
		-- shared Engine ids above. They ship pointing at those defaults (via KART_*_DEFAULT)
		-- so every kart is audible now; give one kart its own voice by swapping just its id
		-- here. Names MUST match KartConfigs/KartN.luau exactly.
		{ name = "Default EngineIdle", id = KART_IDLE_DEFAULT, looped = true, folder = "Karts/Default" },
		{ name = "Default EngineDrive", id = KART_DRIVE_DEFAULT, folder = "Karts/Default" },
		{ name = "Default EngineReverse", id = KART_REVERSE_DEFAULT, folder = "Karts/Default" },
		{ name = "Default BoostPop", id = KART_POP_DEFAULT, folder = "Karts/Default" },

		-- Kart1 — ATV / off-road
		{ name = "Kart1 EngineIdle", id = KART_IDLE_DEFAULT, looped = true, folder = "Karts/Kart1" },
		{ name = "Kart1 EngineDrive", id = KART_DRIVE_DEFAULT, folder = "Karts/Kart1" },
		{ name = "Kart1 EngineReverse", id = KART_REVERSE_DEFAULT, folder = "Karts/Kart1" },
		{ name = "Kart1 BoostPop", id = KART_POP_DEFAULT, folder = "Karts/Kart1" },

		-- Kart2 — hover / sci-fi. HoverLoop (continuous levitation hum) has no sensible
		-- shared default; add a real hover-hum id to enable it.
		{ name = "Kart2 HoverIdle", id = KART_IDLE_DEFAULT, looped = true, folder = "Karts/Kart2" },
		{ name = "Kart2 HoverDrive", id = KART_DRIVE_DEFAULT, folder = "Karts/Kart2" },
		{ name = "Kart2 HoverReverse", id = KART_REVERSE_DEFAULT, folder = "Karts/Kart2" },
		{ name = "Kart2 BoostPop", id = KART_POP_DEFAULT, folder = "Karts/Kart2" },
		-- { name = "Kart2 HoverLoop", id = "rbxassetid://REPLACE", looped = true, folder = "Karts/Kart2" },

		-- Kart3 — diesel van. SirenLoop optional (uncomment KartConfig + this entry).
		{ name = "Kart3 EngineIdle", id = KART_IDLE_DEFAULT, looped = true, folder = "Karts/Kart3" },
		{ name = "Kart3 EngineDrive", id = KART_DRIVE_DEFAULT, folder = "Karts/Kart3" },
		{ name = "Kart3 EngineReverse", id = KART_REVERSE_DEFAULT, folder = "Karts/Kart3" },
		{ name = "Kart3 BoostPop", id = KART_POP_DEFAULT, folder = "Karts/Kart3" },
		-- { name = "Kart3 SirenLoop", id = "rbxassetid://REPLACE", looped = true, folder = "Karts/Kart3" },

		-- Kart4 — V8 truck
		{ name = "Kart4 EngineIdle", id = KART_IDLE_DEFAULT, looped = true, folder = "Karts/Kart4" },
		{ name = "Kart4 EngineDrive", id = KART_DRIVE_DEFAULT, folder = "Karts/Kart4" },
		{ name = "Kart4 EngineReverse", id = KART_REVERSE_DEFAULT, folder = "Karts/Kart4" },
		{ name = "Kart4 BoostPop", id = KART_POP_DEFAULT, folder = "Karts/Kart4" },

		-- Kart5 — Lamborghini exotic
		{ name = "Kart5 EngineIdle", id = KART_IDLE_DEFAULT, looped = true, folder = "Karts/Kart5" },
		{ name = "Kart5 EngineDrive", id = "rbxassetid://104100891614495", folder = "Karts/Kart5" }, -- own voice, not the shared default
		{ name = "Kart5 EngineReverse", id = KART_REVERSE_DEFAULT, folder = "Karts/Kart5" },
		{ name = "Kart5 BoostPop", id = KART_POP_DEFAULT, folder = "Karts/Kart5" },

		-- Kart6 — Formula race
		{ name = "Kart6 EngineIdle", id = KART_IDLE_DEFAULT, looped = true, folder = "Karts/Kart6" },
		{ name = "Kart6 EngineDrive", id = KART_DRIVE_DEFAULT, folder = "Karts/Kart6" },
		{ name = "Kart6 EngineReverse", id = KART_REVERSE_DEFAULT, folder = "Karts/Kart6" },
		{ name = "Kart6 BoostPop", id = KART_POP_DEFAULT, folder = "Karts/Kart6" },

		-- ── PER-SKIN ENGINE VOICES (KartSkinConfig.<skin>.Sounds) ───────────────
		-- A model skin can sound different from the kart it sits on. KartConfigs.resolveForModel
		-- swaps these in when the equipped skin's model is the one spawned, so the base kart keeps
		-- its own voice when the skin is off.
		--
		-- CONVENTION, same as everywhere else: the entry name is "<SkinId> <Role>", where SkinId is
		-- the exact KartSkinConfig id and Role is a KartConfigs.Sounds key (EngineIdle / EngineDrive /
		-- EngineReverse / BoostPop / AmbientLoop). Folder mirrors it: Karts/<SkinId>.
		{ name = "Kart5_HotShot EngineIdle", id = "rbxassetid://88580396746987", looped = true, folder = "Karts/Kart5_HotShot" },
		{ name = "Kart5_HotShot EngineDrive", id = "rbxassetid://123072753473189", folder = "Karts/Kart5_HotShot" },
		{ name = "Kart5_HotShot EngineReverse", id = "rbxassetid://102197420956678", folder = "Karts/Kart5_HotShot" },
		{ name = "Kart5_HotShot BoostPop", id = "rbxassetid://85353450239159", folder = "Karts/Kart5_HotShot" },
		-- v1 of the same boost, parked so the id isn't lost. Nothing reads this name; swap the id on
		-- the BoostPop line above to switch takes.
		{ name = "Kart5_HotShot BoostPop Alt", id = "rbxassetid://100668817048258", folder = "Karts/Kart5_HotShot" },

		{ name = "Kart1_HoverKart EngineIdle", id = "rbxassetid://71819023020598", looped = true, folder = "Karts/Kart1_HoverKart" },
		{ name = "Kart1_HoverKart EngineDrive", id = "rbxassetid://75015818754017", folder = "Karts/Kart1_HoverKart" },
		{ name = "Kart1_HoverKart EngineReverse", id = "rbxassetid://125357183753556", folder = "Karts/Kart1_HoverKart" },
		-- The levitation hum. Only the hover skin has one, which is why it lives here and not on a kart.
		{ name = "Kart1_HoverKart AmbientLoop", id = "rbxassetid://136103454358529", looped = true, folder = "Karts/Kart1_HoverKart" },

		{ name = "Kart6_ArminSupercar EngineIdle", id = "rbxassetid://84016310988142", looped = true, folder = "Karts/Kart6_ArminSupercar" },
		{ name = "Kart6_ArminSupercar EngineDrive", id = "rbxassetid://82062388460688", folder = "Karts/Kart6_ArminSupercar" },
		{ name = "Kart6_ArminSupercar EngineReverse", id = "rbxassetid://82069622122017", folder = "Karts/Kart6_ArminSupercar" },
		{ name = "Kart6_ArminSupercar BoostPop", id = "rbxassetid://85376794279545", folder = "Karts/Kart6_ArminSupercar" },

		{ name = "Kart4_BananaDenis EngineIdle", id = "rbxassetid://95979245398819", looped = true, folder = "Karts/Kart4_BananaDenis" },
		{ name = "Kart4_BananaDenis EngineDrive", id = "rbxassetid://105579132466186", folder = "Karts/Kart4_BananaDenis" },
		{ name = "Kart4_BananaDenis EngineReverse", id = "rbxassetid://100024876250459", folder = "Karts/Kart4_BananaDenis" },
		{ name = "Kart4_BananaDenis BoostPop", id = "rbxassetid://128688536976469", folder = "Karts/Kart4_BananaDenis" },

		{ name = "Kart5_Slime EngineIdle", id = "rbxassetid://107724673005893", looped = true, folder = "Karts/Kart5_Slime" },
		{ name = "Kart5_Slime EngineDrive", id = "rbxassetid://99453458840942", folder = "Karts/Kart5_Slime" },
		{ name = "Kart5_Slime EngineReverse", id = "rbxassetid://136136517020200", folder = "Karts/Kart5_Slime" },
		{ name = "Kart5_Slime BoostPop", id = "rbxassetid://107448917476967", folder = "Karts/Kart5_Slime" },

		-- The VIP pass kart's own voice, on the Octane shell.
		{ name = "Kart5_VIP EngineIdle", id = "rbxassetid://76543486621695", looped = true, folder = "Karts/Kart5_VIP" },
		{ name = "Kart5_VIP EngineDrive", id = "rbxassetid://91932137217330", folder = "Karts/Kart5_VIP" },
		{ name = "Kart5_VIP EngineReverse", id = "rbxassetid://113264704089915", folder = "Karts/Kart5_VIP" },
		{ name = "Kart5_VIP BoostPop", id = "rbxassetid://103107429679886", folder = "Karts/Kart5_VIP" },

		{ name = "Kart3_Ambulance EngineIdle", id = "rbxassetid://87177204306031", looped = true, folder = "Karts/Kart3_Ambulance" },
		{ name = "Kart3_Ambulance EngineDrive", id = "rbxassetid://134444515298181", folder = "Karts/Kart3_Ambulance" },
		{ name = "Kart3_Ambulance EngineReverse", id = "rbxassetid://134304259600743", folder = "Karts/Kart3_Ambulance" },
		{ name = "Kart3_Ambulance BoostPop", id = "rbxassetid://114945885119676", folder = "Karts/Kart3_Ambulance" },
		{ name = "Kart3_Ambulance AmbientLoop", id = "rbxassetid://115279037860164", looped = true, folder = "Karts/Kart3_Ambulance" },

		{ name = "Kart7_RoadHog EngineIdle", id = "rbxassetid://139550656465813", looped = true, folder = "Karts/Kart7_RoadHog" },
		{ name = "Kart7_RoadHog EngineDrive", id = "rbxassetid://116430311238780", folder = "Karts/Kart7_RoadHog" },
		{ name = "Kart7_RoadHog EngineReverse", id = "rbxassetid://134504478825980", folder = "Karts/Kart7_RoadHog" },
		{ name = "Kart7_RoadHog BoostPop", id = "rbxassetid://83866799220853", folder = "Karts/Kart7_RoadHog" },

		-- Tank is its own kart id, not a skin, so these are per-KART names. "Tank Shoot" is the
		-- cannon, read by TankCannonController rather than by the engine audio.
		{ name = "Tank EngineIdle", id = "rbxassetid://135120002418164", looped = true, folder = "Karts/Tank" },
		{ name = "Tank EngineDrive", id = "rbxassetid://87597055278011", folder = "Karts/Tank" },
		{ name = "Tank EngineReverse", id = "rbxassetid://105787614604059", folder = "Karts/Tank" },
		{ name = "Tank BoostPop", id = "rbxassetid://121565388369094", folder = "Karts/Tank" },
		{ name = "Tank Shoot", id = "rbxassetid://74960722737551", folder = "Karts/Tank" },

		-- Skate — its own kart id, not a Kart1 skin. Deliberately NO EngineIdle row: a board has no
		-- engine, so KartConfigs/Skate sets EngineIdle = false and a parked board is silent.
		{ name = "Skate EngineDrive", id = "rbxassetid://84950679033358", folder = "Karts/Skate" },
		{ name = "Skate EngineReverse", id = "rbxassetid://136037738290842", folder = "Karts/Skate" },
		{ name = "Skate BoostPop", id = "rbxassetid://130769311446993", folder = "Karts/Skate" },

		-- Shopping cart, likewise its own kart id. No EngineIdle for the same reason as the Skate:
		-- a parked trolley makes no noise.
		{ name = "ShoppingKart EngineDrive", id = "rbxassetid://81889483528177", folder = "Karts/ShoppingKart" },
		{ name = "ShoppingKart EngineReverse", id = "rbxassetid://110743493855753", folder = "Karts/ShoppingKart" },
		{ name = "ShoppingKart BoostPop", id = "rbxassetid://130732993412981", folder = "Karts/ShoppingKart" },
	},

	-- ── TODO: asked for by code but with no authored id yet ────────────────────
	-- Add an ABILITY / SKIN entry above once you pick an id:
	--   FlashFreeze       / Crack        (Sound exists in the place but SoundId is EMPTY)
	--   Jump_Chopper skin / Sounds/Boing (rotor spin-up; a spring under a helicopter is wrong)
	--
	-- PLACEHOLDER REUSE — distinct ids would help these read apart:
	--   132909565415882 is shared by CloneCar/Spawn, BEWARE/Spawn, FreakyFriday/Car Summon
	--   127395989701510 is shared by CloneCar/Despawn, FreakyFriday/Car Disappear
	--   135143275967334 is shared by DiveStomp/Stomp and LIBRARY "Land"
}
