--!strict
--@title: Abilities.Magnetizer
local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))
local MagnetRig = require(script.Parent.Util:WaitForChild("MagnetRig"))

return Runtime.compile({
	Id = "Magnetizer",
	Name = "Magnetizer",
	Icon = "🧲",
	Description = "Equip the magnet: it pulses on whenever a kart comes near. Ally → mutual top-speed boost. Enemy → slowdown.",
	Cooldown = MagnetRig.CONFIG.Cooldown,
	Config = MagnetRig.CONFIG,

	CanActivate = MagnetRig.canActivate,
	OnServerActivated = MagnetRig.onServerActivated,
	OnActivated = MagnetRig.onActivated,
})
