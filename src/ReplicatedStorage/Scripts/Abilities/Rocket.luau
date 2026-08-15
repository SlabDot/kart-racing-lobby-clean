--!strict
--@title: Abilities.Rocket
local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))
local RocketLauncher = require(script.Parent.Util:WaitForChild("RocketLauncher"))

return Runtime.compile({
	Id = "Rocket",
	Name = "Rocket Launcher",
	Icon = "🚀",
	Image = "rbxassetid://133879001858101",
	Description = "Mounts a launcher: 2 homing rockets that shove racers off pace.",
	Cooldown = RocketLauncher.CONFIG.Cooldown,
	-- The 25s runs from the moment the gunner is gone, not from the press.
	ActiveSeconds = RocketLauncher.activeSeconds(),
	ReportsFinish = true,
	Config = RocketLauncher.CONFIG,

	OnActivated = RocketLauncher.onActivated,

	-- Selecting the ability sits the animated gunner (KartRPG) on the kart holding the launcher, in its
	-- Spawn/idle pose before anything fires. Same rig, mount and clips the cast uses, so what you browse
	-- is what you get. No `life`: the garage owns it and clears it on the next selection. Falls back to
	-- the procedural gunner where the authored rig isn't present.
	ShowPiece = {
		build = function(kart: Model, kit: any): Instance?
			local C = RocketLauncher.CONFIG
			local g = RocketLauncher.buildPreviewGunner(kart)
			if g then
				g.anim.spawn()
				return g.rig
			end
			return kit.gunner({
				mount = C.NpcMountAttach,
				yaw = C.RigYawOffsetDeg,
				down = C.RigDownStuds,
				launcher = C.LauncherModelPath,
				launcherYaw = C.LauncherYawOffsetDeg,
			})
		end,
	},

	Preview = function(kart, kit, ctx)
		local C = RocketLauncher.CONFIG
		local SHOT_GAP = 0.45
		-- Rig lifetime MUST stay under HOLD_FACING.Rocket (AbilityPreviews): the garage re-mounts the
		-- resting showpiece gunner at that mark, so a rig lingering past it shows TWO gunners at once.
		-- Covers shots + ShootEnd + the ragdoll flop.
		local CLIP = C.ShotCount * SHOT_GAP + 3.0

		-- The animated KartRPG gunner the cast uses: mount-up (Spawn), Shoot on each launch, then
		-- ShootEnd. Rockets leave the rig's real muzzle. Fall back to the procedural gunner + a plain
		-- body-launch if the authored rig isn't available.
		local g = RocketLauncher.buildPreviewGunner(kart)
		if g then
			kit.perish(g.rig, CLIP) -- hand it to the garage tag-wipe
			g.anim.spawn()
		else
			kit.gunner({
				mount = C.NpcMountAttach,
				yaw = C.RigYawOffsetDeg,
				down = C.RigDownStuds,
				launcher = C.LauncherModelPath,
				launcherYaw = C.LauncherYawOffsetDeg,
				life = CLIP,
			})
		end

		for i = 0, C.ShotCount - 1 do
			task.delay(i * SHOT_GAP, function()
				if g then
					g.consumeLoaded() -- the round leaves the tube as it fires
					g.anim.shoot()
				end
				kit.sound("Launch", 0.7)
				kit.lean(-6, 0, 0.05, 0.05) -- recoil kick
				kit.flyModel(C.AmmoModelPath, {
					dist = 55,
					dur = 0.5,
					boom = "RocketExplosion",
					yaw = C.AmmoYawOffsetDeg,
					scale = C.PreviewAmmoScale,
					from = g and g.muzzle().Position, -- launch from the barrel, not the body
				})
				task.delay(0.5, function()
					kit.sound("Boom", 0.9)
				end)
				-- Reload the next round mid-window, unless that was the last shot.
				if g and i < C.ShotCount - 1 then
					task.delay(SHOT_GAP * 0.5, function()
						g.reloadLoaded()
					end)
				end
			end)
		end

		if g then
			task.delay(C.ShotCount * SHOT_GAP, function()
				-- ShootEnd = the gunner's get-out clip; ~BailAfterSec into it, ragdoll off the back exactly
				-- like the cast (detach + fling) so the preview shows the whole exit while the clip is
				-- still moving (never frozen on its last frame). Clamp to the clip if it's shorter.
				local endLen = g.anim.shootEnd()
				local bailAt = if endLen > 0 then math.min(C.BailAfterSec, endLen) else C.BailAfterSec
				task.delay(bailAt, function()
					g.bail()
				end)
			end)
		end
	end,
})
