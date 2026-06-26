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

	Preview = function(kart, kit, ctx)
		kit.flash(Color3.fromRGB(150, 200, 255), 0.3)
		kit.vfx("CloneCar", "center")
		kit.sound("Spawn")
		kit.clone({ dist = 9, hold = 1.8 })
		kit.clone({ dist = -9, hold = 1.8 })
		kit.wobble(7, 0.9)
	end,
})
