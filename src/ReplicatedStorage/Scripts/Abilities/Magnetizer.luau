--!strict
--@title: Abilities.Magnetizer
local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))
local MagnetRig = require(script.Parent.Util:WaitForChild("MagnetRig"))

-- The resting showpiece uses the SAME mount and orient the preview and the race rig do, and adds NO
-- offset of its own — the magnet belongs bolted to the nose, which already faces the podium camera,
-- so the honest showcase pose is exactly where it sits in a race. (Contrast BalloonBoost, whose tie
-- hangs low and rearward and genuinely has to be lifted to read here.) If it ever needs a nudge,
-- lift/ahead are fractions of the kart's bounding box and `clear` seats it on the roofline first.
--
-- The orient is only a FALLBACK: a skin whose art is authored on other axes overrides it with
-- MountPitch / MountYaw / MountRoll / MountOffsetForward on its own model (see mountModel), which is
-- how Voidpull can ship a differently-built magnet without this file learning any skin ids.
local MAGNET_MOUNT = "FrontMount"
local MAGNET_ORIENT = { pitch = 90, yaw = 180, fwd = 2 }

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

	-- Worn on the podium kart at rest, so the roster shows the magnet before you play anything.
	-- `asset` resolves through the skin chain, so Voidpull swaps it for free once its art lands.
	ShowPiece = { asset = "Models/Magnet", mount = MAGNET_MOUNT, orient = MAGNET_ORIENT },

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
