--!strict
--@title: Abilities.OilSpill
-- Kart leaks oil spills as it drives; driving through one cuts brakes + nicks speed.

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

-- one spill at t=0, then one per interval through LeakDuration.
local LEAK_COUNT = math.floor(CONFIG.LeakDurationSeconds / CONFIG.LeakIntervalSeconds) + 1

return Runtime.compile({
	Id = "OilSpill",
	Disabled = true, -- parked: out of the active roster
	Name = "Oil Spill",
	Icon = "🛢️",
	Image = "rbxassetid://101509946821737",
	Description = "Spill slippery oil. Cars driving through lose traction.",
	Cooldown = 7.0,
	Shape = "trap",

	Preview = function(kart, kit, ctx)
		for i = 0, LEAK_COUNT - 1 do
			task.delay(i * 0.45, function()
				kit.prop({ size = Vector3.new(CONFIG.PuddleDiameterStuds, 0.2, CONFIG.PuddleDiameterStuds), color = OIL, material = Enum.Material.Slate, back = CONFIG.LeakBehindStuds + i * 8, life = 1.8 })
			end)
		end
		kit.authored("behind")
	end,

	Steps = {
		-- behindStuds re-reads the live caster pose per drop so the trail follows the line.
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
