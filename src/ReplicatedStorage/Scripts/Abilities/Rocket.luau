--!strict
--@title: Abilities.Rocket
local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))
local RocketLauncher = require(script.Parent.Util:WaitForChild("RocketLauncher"))

return Runtime.compile({
	Id = "Rocket",
	Name = "Rocket Launcher",
	Icon = "🚀",
	Description = "Mount a rocket launcher loaded with 3 homing rockets. It auto-fires at the nearest racer in range — ahead or behind — and YEETs them sky-high. Runs dry after 3 shots.",
	Cooldown = RocketLauncher.CONFIG.Cooldown,
	Config = RocketLauncher.CONFIG,

	OnActivated = RocketLauncher.onActivated,
})
