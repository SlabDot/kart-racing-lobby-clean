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
-- The mount and orient are both only a FALLBACK, and neither route needs this file to learn a skin
-- id. A skin authored on other axes overrides the orient with MountPitch / MountYaw / MountRoll /
-- MountOffsetForward on its own model (see mountModel). A skin posed PER KART in Studio overrides
-- the mount outright with a `SkinMount_<SkinId>` attachment carrying its pivot + MountScale —
-- Voidpull needs that: it's a field, sized 0.60-0.90 differently on every kart.
--
-- `fwd` is 0 here but 2 in a race (MagnetRig CONFIG.MountOffsetForwardStuds). That gap is deliberate:
-- FrontMount was re-placed per kart against the magnet's FINAL on-nose position, so the mount is
-- already where the prop belongs and the garage wants nothing on top. The race keeps its 2 studs
-- because the flying magnet reads better slightly proud of the bodywork; on a still podium the same
-- push just floats it off the nose.
local MAGNET_MOUNT = "FrontMount"
local MAGNET_ORIENT = { pitch = 90, yaw = 180, fwd = 0 }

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
		local LIFE = 3.6 -- keep in step with AbilityPreviews.PREVIEW_DUR.Magnetizer
		kit.sound("Chime", 0.8)
		-- Sits ON FrontMount, which is already the magnet's finished on-nose pose — see MAGNET_ORIENT
		-- for why the garage adds no forward push where the race adds 2. The inline pitch/yaw is only a
		-- FALLBACK: a skin authored on other axes overrides it with MountPitch / MountYaw / MountRoll /
		-- MountOffsetForward on the model, and one posed per kart overrides the mount itself.
		-- Lives the whole clip: a 1.8s life left the magnet popping away before the clean-view ended
		-- (Voidpull reads as a field the kart WEARS, not a one-shot flash).
		local prop = kit.mountModel("Models/Magnet", "FrontMount", LIFE, MAGNET_ORIENT)
		-- The default magnet's ray reads on the caster, so it stays. A skin whose ray belongs on the
		-- kart being DRAGGED instead sets NoCasterRay on its model and opts out — art-side, so this
		-- file needs no skin ids.
		if not (prop and prop:GetAttribute("NoCasterRay") == true) then
			kit.vfx("Magnetic Ray", "center", LIFE)
		end

		-- Pulse the field instead of a single shake over a static prop: each beat the magnet hums on
		-- (shake) and the kart rocks in its tug (wobble), staggered so neither cancels the other.
		local BEAT = 0.9
		local function pulse()
			kit.shake(0.55, 0.4)
			kit.after(0.4, function()
				kit.wobble(9, 0.6)
			end)
		end
		pulse()
		for t = BEAT, LIFE - 0.5, BEAT do
			kit.after(t, pulse)
		end
	end,
})
