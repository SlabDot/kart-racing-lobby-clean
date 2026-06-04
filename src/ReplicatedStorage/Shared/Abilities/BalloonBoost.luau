--!strict
--@title: Abilities.BalloonBoost  (descriptor — mechanics in Util/BalloonRig, art in Util/Mockups)
local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))
local BalloonRig = require(script.Parent.Util:WaitForChild("BalloonRig"))

return Runtime.compile({
	Id = "BalloonBoost",
	Name = "Balloon Boost",
	Icon = "🎈",
	Description = "Lifts the kart high for a short float. Cast mid-drift for a Balloon Bomb — pop up and slam down, knocking nearby karts.",
	Cooldown = 10.0,

	Apply = BalloonRig.apply,
	OnServerActivated = BalloonRig.onServerActivated,
	OnActivated = BalloonRig.onActivated,
})
