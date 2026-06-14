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

	Apply = BalloonRig.apply,
	OnActivated = BalloonRig.onActivated,
})
