--!strict
--@title: Abilities.BalloonBoost
local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))
local BalloonRig = require(script.Parent.Util:WaitForChild("BalloonRig"))

return Runtime.compile({
	Id = "BalloonBoost",
	Name = "Balloon Boost",
	Icon = "🎈",
	Description = "Lifts the kart high for a short float.",
	Cooldown = 10.0,

	Preview = function(kart, kit, ctx)
		kit.lean(4, 0, 0.16, 0)
		kit.sound("Liftoff", 0.7)
		kit.vfx("Air Up Effect", "above")
		-- the real balloons tie onto the kart's BackMount (the tail), so mount them there
		if not kit.mountModel("Models/Balloon", "BackMount", 2.6) then
			kit.balloons()
		end
		task.delay(0.16, function()
			kit.anim(2.2, function(a, el)
				return CFrame.new(0, math.sin(a * math.pi) * 8, 0)
					* CFrame.Angles(0, 0, math.sin(el * 4) * math.rad(6) * (1 - a))
			end)
		end)
	end,

	Apply = BalloonRig.apply,
	OnActivated = BalloonRig.onActivated,
})
