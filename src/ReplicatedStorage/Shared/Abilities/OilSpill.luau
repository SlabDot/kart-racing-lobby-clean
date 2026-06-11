--!strict
--@title: Abilities.OilSpill
-- The kart leaks oil as it drives (a `sequence` dropping a `trap` spill each interval);
-- driving through a spill cuts brakes + nicks speed. The spin ESCALATION (cartoon donut
-- after N slips from one trail) needs a per-victim cross-spill tally, so it stays bespoke.

local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))

local CONFIG = {
	LeakDurationSeconds = 3,
	LeakIntervalSeconds = 1.5,
	LeakBehindStuds = 4,
	SpillLifetimeSeconds = 150,
	TriggerRadiusPerSpill = 4,
	SlideSeconds = 1.6,
	SlipFactor = 0.8,
	SlipDurationSeconds = 1.2,
	PuddleDiameterStuds = 22,
}
local OIL = Color3.fromRGB(20, 25, 30)

-- count = one spill at t=0, then one per interval through LeakDuration.
local LEAK_COUNT = math.floor(CONFIG.LeakDurationSeconds / CONFIG.LeakIntervalSeconds) + 1

return Runtime.compile({
	Id = "OilSpill",
	Disabled = true, -- parked: out of the active roster (see Abilities/init.luau)
	Name = "Oil Spill",
	Icon = "🛢️",
	Description = "Spill slippery oil. Cars driving through lose traction.",
	Cooldown = 7.0,
	Shape = "trap",

	Steps = {
		-- Drop a spill each interval; behindStuds re-reads the live caster pose per drop
		-- so the trail follows the driving line.
		{ prim = "sequence", on = "client",
			repeatEvery = CONFIG.LeakIntervalSeconds,
			count = LEAK_COUNT,
			steps = {
				{ prim = "trap", on = "client",
					behindStuds = CONFIG.LeakBehindStuds,
					radius = CONFIG.TriggerRadiusPerSpill,
					ball = false,
					size = Vector3.new(CONFIG.PuddleDiameterStuds, 0.2, CONFIG.PuddleDiameterStuds),
					color = OIL,
					material = Enum.Material.Slate,
					destroyOnHit = true,
					lifetime = CONFIG.SpillLifetimeSeconds,
					onHit = {
						{ kind = "brakesCut", duration = CONFIG.SlideSeconds },
						{ kind = "slow", factor = CONFIG.SlipFactor, duration = CONFIG.SlipDurationSeconds },
					},
				},
			},
		},
	},

	-- NOTE: escalation tumble + cosmetics (sheen/skid/sound) still need the v3 closure.
})
