--[[
	UI entry point.

	Layout:
	  Framework/   -> Create (e), Component (lifecycle), Theme (tokens),
	                  Primitives (themed Panel / Label / Stat / Button).
	  Screens/     -> compositions: HUD, Shop, Traits, Leaderboard, ItemBench.

	Screens reach into Framework by sibling path
	  (script.Parent.Parent.Framework). Anything outside this folder should
	  only use UI.MountX() — no direct framework or screen requires.
--]]

local Players = game:GetService("Players")

local Screens    = script:WaitForChild("Screens")
local HUD        = require(Screens:WaitForChild("HUD"))
local Shop       = require(Screens:WaitForChild("Shop"))
local Traits     = require(Screens:WaitForChild("Traits"))
local Leaderboard = require(Screens:WaitForChild("Leaderboard"))
local ItemBench  = require(Screens:WaitForChild("ItemBench"))
local StatsPanel = require(Screens:WaitForChild("StatsPanel"))

local UI = {}

local function getPlayerGui()
	return Players.LocalPlayer:WaitForChild("PlayerGui")
end

function UI.MountHUD(initialState)
	local hud = HUD.new():Mount(getPlayerGui())
	if initialState then hud:Update(initialState) end
	return hud
end

function UI.MountShop(props)
	return Shop.new(props):Mount(getPlayerGui())
end

function UI.MountTraits(initialState)
	local traits = Traits.new():Mount(getPlayerGui())
	if initialState then traits:Update(initialState) end
	return traits
end

function UI.MountLeaderboard(initialState)
	local board = Leaderboard.new():Mount(getPlayerGui())
	if initialState then board:Update(initialState) end
	return board
end

function UI.MountItemBench(initialState)
	local bench = ItemBench.new():Mount(getPlayerGui())
	if initialState then bench:Update(initialState) end
	return bench
end

function UI.MountStatsPanel()
	return StatsPanel.new():Mount(getPlayerGui())
end

return UI
