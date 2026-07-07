--!strict
--@title: Abilities.SpikeStrip
-- First drive-over slows the victim (momentum-preserving), then the strip is spent.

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
	Disabled = true, -- parked: not in active roster
	Name = "Spike Strip",
	Icon = "🔩",
	Image = "rbxassetid://138628334275301",
	Description = "Lay a strip of spikes across the road. Damages and slows opponents.",
	Cooldown = 8.0,
	Shape = "trap",

	Preview = function(kart, kit, ctx)
		kit.prop({ size = Vector3.new(21, 0.4, 1.4), color = Color3.fromRGB(180, 180, 195), material = Enum.Material.Metal, back = CONFIG.DropBehindStuds, life = 2.2 })
		kit.authored("behind")
	end,

	Steps = {
		{ prim = "trap", on = "client",
			behindStuds = CONFIG.DropBehindStuds,
			-- wide so the trap spans the whole lane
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
