--[[
	Layout — named screen regions + Z-order constants for the UI.

	Every persistent panel anchors to a Layout region rather than hardcoded
	AnchorPoint + Position values. That way layout decisions ("augments
	live top-left", "scoreboard lives right-center") happen in one file
	instead of being scattered across 10+ component files with magic
	offsets like `Position = UDim2.new(1, -16, 0, 90)` and comments
	saying "below leaderboard rail" that rot the moment Leaderboard
	resizes.

	Target layout: TFT-faithful.
	  - Top-bar (~thin)         : settings | timer/stage | concede
	  - Left rail (vertical)    : augments (compact pills), then traits,
	                              ItemBench at bottom
	  - Right rail              : scoreboard (hero + 7 player rows)
	  - Bottom-center           : Shop
	  - Modals (full-screen)    : picks, awakening, match-end

	Usage:
	    local Layout = require(Framework.Layout)
	    local r = Layout.Regions.LeftRailAugments
	    e("Frame", {
	        AnchorPoint = r.AnchorPoint,
	        Position    = r.Position,
	    })

	    e("ScreenGui", Layout.HUDProps("AugmentDisplay"))  -- sets DisplayOrder
--]]

local Layout = {}

-- Outer margin from screen edge for non-bottom panels. Bottom panels use
-- their own 16px gap because the shop's UICorner radius reads as a margin.
local EDGE_PAD   = 12
local TOP_BAR_H  = 56  -- reserved Y for top bar; rails start below this

-- ── Regions ──────────────────────────────────────────────────────────────
-- Each region is the canonical { AnchorPoint, Position } pair to attach a
-- component to. Components that need to flex inside a region (e.g. Traits
-- panel growing in height) keep their own Size logic.

Layout.Regions = {
	-- ── Top bar ──────────────────────────────────────────────────────────
	TopBarLeft   = { AnchorPoint = Vector2.new(0, 0),    Position = UDim2.fromOffset(EDGE_PAD, EDGE_PAD) },
	TopBarCenter = { AnchorPoint = Vector2.new(0.5, 0),  Position = UDim2.new(0.5, 0, 0, EDGE_PAD) },
	TopBarRight  = { AnchorPoint = Vector2.new(1, 0),    Position = UDim2.new(1, -EDGE_PAD, 0, EDGE_PAD) },

	-- ── Left rail (vertical stack starting below top bar) ────────────────
	-- Augments at the very top, traits below them. Items lives at the
	-- bottom — for now still anchored to bottom-left, free of the rail.
	LeftRailAugments = { AnchorPoint = Vector2.new(0, 0), Position = UDim2.fromOffset(EDGE_PAD, TOP_BAR_H + 16) },
	LeftRailTraits   = { AnchorPoint = Vector2.new(0, 0), Position = UDim2.fromOffset(EDGE_PAD, TOP_BAR_H + 16 + 240) },
	LeftRailItems    = { AnchorPoint = Vector2.new(0, 1), Position = UDim2.new(0, EDGE_PAD, 1, -16) },

	-- ── Right rail (scoreboard) ──────────────────────────────────────────
	RightRailScoreboard = { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -EDGE_PAD, 0.5, 0) },

	-- ── Bottom ───────────────────────────────────────────────────────────
	BottomCenter = { AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 1, -16) },

	-- ── Overlay slots ────────────────────────────────────────────────────
	-- These are anchor points, not panels: transient overlays read these
	-- to know where to drop their content.
	Modal      = { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5) },
	PhaseFlash = { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.42) },
	RoundIntro = { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(0.5, 0, 0.32, 0) },
	Toast      = { AnchorPoint = Vector2.new(0.5, 1),   Position = UDim2.new(0.5, 0, 1, -180) },
}

-- ── Z-order (DisplayOrder for ScreenGuis, ZIndex for in-ScreenGui) ───────
-- Every layer is wide enough that components in the same layer can adjust
-- relative ZIndex among themselves (+1, +2) without colliding with the
-- next layer up.
Layout.Z = {
	WorldAdornment = 5,   -- in-world hover badges, statue tooltips
	PermanentHUD   = 15,  -- Shop, Augments, Traits, ItemBench, Leaderboard, FavoredGods, HUD, CurrencyHUD
	Tooltip        = 25,  -- ShopTooltip, TraitTooltip, StatueTooltip, AugmentTooltip
	Popover        = 35,  -- StatsPanel, CombatStatsPanel, SpectateOverlay
	Transition     = 45,  -- RoundIntro, MoveToast, CombatResult
	PhaseModal     = 60,  -- PhaseFlash + its vignette
	PickModal      = 80,  -- AugmentPicker, SpaceGodPicker, Carousel, BoonAwakening
	Terminal       = 95,  -- MatchEnd, MatchLobby
}

-- Standard ScreenGui prop set for a permanent HUD layer. Centralises the
-- five flags that every persistent panel happens to set the same way.
function Layout.HUDProps(name, displayOrder)
	return {
		Name = name,
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		DisplayOrder = displayOrder or Layout.Z.PermanentHUD,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
	}
end

return Layout
