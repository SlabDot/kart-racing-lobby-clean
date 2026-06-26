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

	Preview = function(kart, kit, ctx)
		kit.sound("Chime", 0.8)
		kit.shake(0.7, 1.4)
		-- mounts on FrontMount with the in-game magnet orientation (pitch 90 / yaw 180 + 2-stud offset)
		kit.mountModel("Models/Magnet", "FrontMount", 1.8, { pitch = 90, yaw = 180, fwd = 2 })
		kit.vfx("Magnetic Ray", "center")
		for i = 0, 2 do
			task.delay(i * 0.4, function()
				kit.ring(Color3.fromRGB(80, 140, 255), 22, 2, 0.6)
			end)
		end
	end,
})
