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

	Preview = function(kart, kit, ctx)
		local C = RocketLauncher.CONFIG
		-- spawn the R6 gunner on the seat holding the launcher (exactly like the real ability), then
		-- fire the REAL missile model at the viewer — nose corrected by AmmoYawOffsetDeg.
		kit.gunner({
			mount = C.NpcMountAttach,
			yaw = C.RigYawOffsetDeg,
			down = C.RigDownStuds,
			launcher = C.LauncherModelPath,
			launcherYaw = C.LauncherYawOffsetDeg,
			life = C.ShotCount * 0.45 + 1.8,
		})
		for i = 0, C.ShotCount - 1 do
			task.delay(i * 0.45, function()
				kit.sound("Launch", 0.7)
				kit.lean(-6, 0, 0.05, 0.05) -- recoil kick
				if not kit.flyModel(C.AmmoModelPath, { dist = 55, dur = 0.5, boom = "RocketExplosion", yaw = C.AmmoYawOffsetDeg }) then
					kit.projectile(C.MissileColor, { size = Vector3.new(1, 1, 2.8), boom = 8, dist = 55 })
				end
				task.delay(0.5, function()
					kit.sound("Boom", 0.9)
				end)
			end)
		end
	end,
})
