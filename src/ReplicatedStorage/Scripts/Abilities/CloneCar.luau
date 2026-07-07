--!strict
--@title: Abilities.CloneCar
local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))
local CloneDecoy = require(script.Parent.Util:WaitForChild("CloneDecoy"))

return Runtime.compile({
	Id = "CloneCar",
	Name = "Clone Car",
	Icon = "👥",
	Image = "rbxassetid://126008053235215",
	Description = "Spawns a decoy kart that drives around you on its own.",
	Cooldown = 16.0,

	OnActivated = CloneDecoy.onActivated,

	Preview = function(kart, kit, ctx)
		-- Mirrors CloneDecoy: TWO decoys flank the kart, each popping in with the authored CloneCar
		-- burst AT ITS OWN position (the caster gets no burst in-game) + a Spawn sound, then spinning
		-- out with the burst + a Despawn sound as they vanish.
		local HOLD = 2.0
		kit.sound("Spawn", 0.6)
		for _, dist in { 9, -9 } do
			kit.clone({
				dist = dist,
				hold = HOLD,
				spin = true,
				onSpawn = function(cf)
					kit.vfxAt("CloneCar", cf)
				end,
				onDespawn = function(cf)
					kit.vfxAt("CloneCar", cf)
				end,
			})
		end
		kit.wobble(7, 0.9)
		task.delay(HOLD, function()
			kit.sound("Despawn", 0.6)
		end)
	end,
})
