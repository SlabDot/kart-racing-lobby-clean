--[[
	RoundRewards — applies the round-def's per-round bonuses (loot drops,
	flat gold, bonus XP) on top of the standard end-of-round economy.

	Standard income (base + interest + streak + win bonus) still lives in
	RoundManager.awardIncome. This module is for the *round-specific*
	bonuses declared on a RoundFormat round entry:

	  rewards = {
	    gold       = N,    -- flat gold, regardless of win/loss
	    components = N,    -- item components, granted on WIN only (TFT-style)
	    xp         = N,    -- bonus XP on top of the standard +2
	  }

	Eliminated players receive nothing.
--]]

local ServerScriptService = game:GetService("ServerScriptService")

local PlayerState = require(ServerScriptService:WaitForChild("Player"):WaitForChild("PlayerState"))

local RoundRewards = {}

local function isAlive(state)
	return state and not state.eliminated and (state.health or 0) > 0
end

-- Award the round def's bonuses to a single player.
--   player : Player
--   def    : RoundFormat round entry (may be nil → noop)
--   result : { won = boolean } from CombatSim, or nil for non-combat rounds
function RoundRewards.Award(player, def, result)
	if not def or not def.rewards then return end
	local r = def.rewards
	local state = PlayerState.Get(player)
	if not isAlive(state) then return end

	if r.gold and r.gold > 0 then
		state.gold = (state.gold or 0) + r.gold
	end

	if r.xp and r.xp > 0 then
		state.xp = (state.xp or 0) + r.xp
	end

	-- Components only drop on a win, matching TFT's PvE-monster behaviour.
	if r.components and r.components > 0 and result and result.won then
		local ItemService = require(ServerScriptService:WaitForChild("Unit"):WaitForChild("ItemService"))
		ItemService.GrantComponents(player, r.components)
	end
end

return RoundRewards
