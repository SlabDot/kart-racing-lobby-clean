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
local Leaderboard  = require(Screens:WaitForChild("Leaderboard"))
local RightPanel   = require(Screens:WaitForChild("RightPanel"))
local Minimap     = require(Screens:WaitForChild("Minimap"))
local ItemBench  = require(Screens:WaitForChild("ItemBench"))
local StatsPanel = require(Screens:WaitForChild("StatsPanel"))
local Carousel      = require(Screens:WaitForChild("Carousel"))
local AugmentPicker = require(Screens:WaitForChild("AugmentPicker"))
local AnvilPicker   = require(Screens:WaitForChild("AnvilPicker"))
local MatchEnd      = require(Screens:WaitForChild("MatchEnd"))
local RoundIntro = require(Screens:WaitForChild("RoundIntro"))
local MoveToast  = require(Screens:WaitForChild("MoveToast"))
local SpaceGodPicker = require(Screens:WaitForChild("SpaceGodPicker"))
local ShopTooltip    = require(Screens:WaitForChild("ShopTooltip"))
local TraitTooltip   = require(Screens:WaitForChild("TraitTooltip"))
local AugmentDisplay = require(Screens:WaitForChild("AugmentDisplay"))
local StatueTooltip  = require(Screens:WaitForChild("StatueTooltip"))
local FavoredGods    = require(Screens:WaitForChild("FavoredGods"))
local BoonAwakening  = require(Screens:WaitForChild("BoonAwakening"))
local CombatStats      = require(Screens:WaitForChild("CombatStats"))
local CurrencyHUD      = require(Screens:WaitForChild("CurrencyHUD"))
local SettingsButton   = require(Screens:WaitForChild("SettingsButton"))
local SpectateOverlay  = require(Screens:WaitForChild("SpectateOverlay"))
local MatchLobby       = require(Screens:WaitForChild("MatchLobby"))
local CombatResult     = require(Screens:WaitForChild("CombatResult"))
local PhaseFlash       = require(Screens:WaitForChild("PhaseFlash"))
local MobileShell      = require(Screens:WaitForChild("MobileShell"))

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

function UI.MountRightPanel(initialState)
	local panel = RightPanel.new():Mount(getPlayerGui())
	if initialState then panel:Update(initialState) end
	return panel
end

function UI.MountMinimap(initialState)
	local minimap = Minimap.new():Mount(getPlayerGui())
	if initialState then minimap:Update(initialState) end
	return minimap
end

function UI.MountItemBench(initialState)
	local bench = ItemBench.new():Mount(getPlayerGui())
	if initialState then bench:Update(initialState) end
	return bench
end

function UI.MountStatsPanel()
	return StatsPanel.new():Mount(getPlayerGui())
end

function UI.MountCarousel(props)
	return Carousel.new(props):Mount(getPlayerGui())
end

function UI.MountAugmentPicker(props)
	return AugmentPicker.new(props):Mount(getPlayerGui())
end

function UI.MountAnvilPicker(props)
	return AnvilPicker.new(props):Mount(getPlayerGui())
end

function UI.MountMatchEnd()
	return MatchEnd.new():Mount(getPlayerGui())
end

function UI.MountRoundIntro()
	return RoundIntro.new():Mount(getPlayerGui())
end

function UI.MountMoveToast()
	return MoveToast.new():Mount(getPlayerGui())
end

function UI.MountSpaceGodPicker(props)
	return SpaceGodPicker.new(props):Mount(getPlayerGui())
end

function UI.MountShopTooltip()
	return ShopTooltip.new():Mount(getPlayerGui())
end

function UI.MountAugmentDisplay()
	return AugmentDisplay.new():Mount(getPlayerGui())
end

function UI.MountStatueTooltip()
	return StatueTooltip.new():Mount(getPlayerGui())
end

function UI.MountFavoredGods()
	return FavoredGods.new():Mount(getPlayerGui())
end

function UI.MountTraitTooltip()
	return TraitTooltip.new():Mount(getPlayerGui())
end

function UI.MountBoonAwakening()
	return BoonAwakening.new():Mount(getPlayerGui())
end

function UI.MountCombatStats()
	return CombatStats.new():Mount(getPlayerGui())
end

function UI.MountCurrencyHUD()
	return CurrencyHUD.new():Mount(getPlayerGui())
end

function UI.MountSettingsButton()
	return SettingsButton.new():Mount(getPlayerGui())
end

function UI.MountSpectateOverlay()
	return SpectateOverlay.new():Mount(getPlayerGui())
end

function UI.MountMatchLobby()
	return MatchLobby.new():Mount(getPlayerGui())
end

function UI.MountCombatResult()
	return CombatResult.new():Mount(getPlayerGui())
end

function UI.MountPhaseFlash()
	return PhaseFlash.new():Mount(getPlayerGui())
end

function UI.MountMobileShell()
	return MobileShell.new():Mount(getPlayerGui())
end

return UI
