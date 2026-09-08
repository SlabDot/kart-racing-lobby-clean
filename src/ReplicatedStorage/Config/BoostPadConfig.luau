--!strict
--@title: BoostPadConfig
--[[@description:
	Boost pads: the authored tag, the boost one pays, and the rule that they are ranked-only.
	Shared because the same question is asked in three places -- the server stamps the answer on a
	kart at spawn, the driver's sim honours it, and the client decides whether to draw the pad.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)
local MapConfig = require(script.Parent.MapConfig)
local RankConfig = require(script.Parent.RankConfig)

local BoostPadConfig = {}

BoostPadConfig.TAG = "BoostPad"

-- The one part of a pad model a kart is meant to drive on. Everything else in the model -- the
-- raised border, the arrow beam's plate -- is scrubbed non-queryable at prep, or the ground ray
-- lands on the 0.33-stud rim and the pad reads as a lip rather than a floor.
BoostPadConfig.SURFACE = "Main"

-- Attributes SurfaceFollow already reads off whatever the ground ray hit. Stamped onto the surface
-- part at prep, so a single pad can still be retuned in Studio by hand and keep its own number.
BoostPadConfig.POWER_ATTR = "BoostPower"
BoostPadConfig.DURATION_ATTR = "BoostDuration"

-- Studs/sec added to top speed, and for how long. The sim's boost channel takes the MAX of whatever
-- is live rather than summing, so a pad crossed mid drift-release does not stack -- it only wins if
-- it is bigger. Sat between the tier-2 and tier-3 drift releases (18 and 28): worth crossing the
-- track for, never better than a drift someone earned. Also well under Registry's ABILITY_BOOST_MAX,
-- so the anti-cheat peak already allows for it and needs no widening.
BoostPadConfig.Power = 24
BoostPadConfig.Duration = 2.0

BoostPadConfig.SoundId = "rbxassetid://133726759518766"
BoostPadConfig.SoundVolume = 0.45

-- The kart Model attribute carrying the verdict below to the sim. Server-written, so the client
-- reads whether it gets pad boosts rather than deciding it.
BoostPadConfig.KART_ATTR = "BoostPads"

-- Ranked matches, plus any map running its obstacle set (a hard variant ships the pads as part of
-- that set). The gate is per-KART rather than per-pad because arenas are SHARED -- one Underwater
-- clone serves every match that voted for it, ranked and casual alike -- so a casual match cannot
-- simply delete pads that are also a ranked match's. This is the one place that decides it.
function BoostPadConfig.activeForLayer(layer: string?): boolean
	if typeof(layer) ~= "string" or layer == "" then
		return false
	end
	local scene = MatchScene.scene(layer)
	if not scene then
		return false
	end
	local mode = scene:GetAttribute("Mode")
	if RankConfig.isRanked(if typeof(mode) == "string" then mode else nil) then
		return true
	end
	local map = scene:GetAttribute("Map")
	return MapConfig.HasObstacles(if typeof(map) == "string" then map else nil)
end

return BoostPadConfig
