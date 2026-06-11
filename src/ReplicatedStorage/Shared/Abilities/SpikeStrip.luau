--!strict
--@title: Abilities.SpikeStrip
-- Drops a strip of spikes behind the caster; first drive-over slows the victim
-- (shredded tires, momentum-preserving), then the strip is spent. One `trap` step.

local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))

local CONFIG = {
	DropBehindStuds = 8,
	LifetimeSeconds = 12,
	ConsumeFadeSeconds = 0.5,
	SlowFactor = 0.45,
	SlowDurationSeconds = 2.5,
}

return Runtime.compile({
	Id = "SpikeStrip",
	Disabled = true, -- parked: out of the active roster (see Abilities/init.luau)
	Name = "Spike Strip",
	Icon = "🔩",
	Description = "Lay a strip of spikes across the road. Damages and slows opponents.",
	Cooldown = 7.0,
	Shape = "trap",

	Steps = {
		{ prim = "trap", on = "client",
			behindStuds = CONFIG.DropBehindStuds,
			-- Wide centroid sphere so the trap spans the whole lane.
			radius = 12,
			size = Vector3.new(21, 0.4, 1.4),
			color = Color3.fromRGB(180, 180, 195),
			material = Enum.Material.Metal,
			destroyOnHit = true,
			lifetime = CONFIG.LifetimeSeconds,
			onHit = {
				{ kind = "slow", factor = CONFIG.SlowFactor, duration = CONFIG.SlowDurationSeconds },
			},
		},
	},
})
