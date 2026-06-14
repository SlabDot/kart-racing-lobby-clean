--!strict
--@title: Abilities.CloneCar
local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))
local CloneDecoy = require(script.Parent.Util:WaitForChild("CloneDecoy"))

return Runtime.compile({
	Id = "CloneCar",
	Name = "Clone Car",
	Icon = "👥",
	Description = "Spawns a decoy kart that drives around you on its own.",
	Cooldown = 14.0,

	OnActivated = CloneDecoy.onActivated,
})
