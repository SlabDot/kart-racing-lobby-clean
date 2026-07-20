--!strict
--@title: Abilities.Magnetizer
local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))
local MagnetRig = require(script.Parent.Util:WaitForChild("MagnetRig"))

return Runtime.compile({
	Id = "Magnetizer",
	Name = "Magnetizer",
	Icon = "🧲",
	Image = "rbxassetid://89225950488535",
	Description = "Equip the magnet: it pulses on whenever a kart comes near. Ally → mutual top-speed boost. Enemy → slowdown.",
	Cooldown = MagnetRig.CONFIG.Cooldown,
	Config = MagnetRig.CONFIG,

	CanActivate = MagnetRig.canActivate,
	OnServerActivated = MagnetRig.onServerActivated,
	OnActivated = MagnetRig.onActivated,

	Preview = function(kart, kit, ctx)
		kit.sound("Chime", 0.8)
		kit.shake(0.7, 1.4)
		-- Mounts on FrontMount with the in-game magnet orientation. The inline pitch/yaw/fwd is only a
		-- FALLBACK now — a skin whose art is authored on other axes overrides it with MountPitch /
		-- MountYaw / MountRoll / MountOffsetForward on the model, so preview and race stay in step.
		local prop = kit.mountModel("Models/Magnet", "FrontMount", 1.8, { pitch = 90, yaw = 180, fwd = 2 })
		-- The default magnet's ray reads on the caster, so it stays. A skin whose ray belongs on the
		-- kart being DRAGGED instead sets NoCasterRay on its model and opts out — art-side, so this
		-- file needs no skin ids.
		if not (prop and prop:GetAttribute("NoCasterRay") == true) then
			kit.vfx("Magnetic Ray", "center")
		end
	end,
})
