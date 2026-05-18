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

local Platform = require(script.Parent:WaitForChild("Platform"))

local Layout = {}

-- Outer margin from screen edge for non-bottom panels. Bottom panels use
-- their own 16px gap because the shop's UICorner radius reads as a margin.
local EDGE_PAD   = 12
local TOP_BAR_H  = 56  -- reserved Y for top bar; rails start below this

-- Mobile equivalents: tighter edge padding, taller top bar (room for
-- larger tap targets), and a bottom-bar reserve so panels pinned to the
-- bottom clear the mobile thumbstick/jump-button zone.
local M_EDGE_PAD = 6
local M_TOP_BAR_H = 64
-- Bottom-center is clear of Roblox's mobile thumbstick (bottom-left) and
-- jump button (bottom-right), so centered components sit close to the edge.
local M_SHELL_BAR_H   = 56
local M_SHELL_BAR_GAP = 12     -- gap from bottom edge to shell bar
local M_BOTTOM_DOCK_GAP = 8    -- gap between shell bar and the dock above it (Shop)
-- Reserved Y above the shell bar for the Shop dock to land in.
local M_BOTTOM_RESERVE = M_SHELL_BAR_GAP + M_SHELL_BAR_H + M_BOTTOM_DOCK_GAP  -- 76

-- ── Regions ──────────────────────────────────────────────────────────────
-- Each region is the canonical { AnchorPoint, Position } pair to attach a
-- component to. Components that need to flex inside a region (e.g. Traits
-- panel growing in height) keep their own Size logic.

-- ── Mobile regions ───────────────────────────────────────────────────────
-- On phones the left + right rails collapse into a single drawer toggled
-- by the MobileShell tab bar (Phase 1). Edge-pinned regions here are for
-- elements that stay always-on even on mobile (top bar, settings, etc.).
Layout.MobileRegions = {
	TopBarLeft   = { AnchorPoint = Vector2.new(0, 0),   Position = UDim2.fromOffset(M_EDGE_PAD, M_EDGE_PAD) },
	TopBarCenter = { AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, M_EDGE_PAD) },
	TopBarRight  = { AnchorPoint = Vector2.new(1, 0),   Position = UDim2.new(1, -M_EDGE_PAD, 0, M_EDGE_PAD) },

	-- Drawer panels open full-width below the top bar and stop above the
	-- bottom safe zone. Components inside still pick their own Size, but
	-- they anchor against this region.
	Drawer = {
		AnchorPoint = Vector2.new(0.5, 0),
		Position    = UDim2.new(0.5, 0, 0, M_TOP_BAR_H + M_EDGE_PAD),
	},

	-- Bottom shell bar: hugs the bottom edge in the clear center channel.
	BottomShellBar = {
		AnchorPoint = Vector2.new(0.5, 1),
		Position    = UDim2.new(0.5, 0, 1, -M_SHELL_BAR_GAP),
	},
	-- Shop on mobile docks just above the shell bar.
	BottomCenter = {
		AnchorPoint = Vector2.new(0.5, 1),
		Position    = UDim2.new(0.5, 0, 1, -M_BOTTOM_RESERVE),
	},

	Modal      = { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5) },
	PhaseFlash = { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.42) },
	RoundIntro = { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(0.5, 0, 0.28, 0) },
	-- Toasts sit above the shop dock so they don't get hidden behind it.
	Toast      = { AnchorPoint = Vector2.new(0.5, 1),   Position = UDim2.new(0.5, 0, 1, -M_BOTTOM_RESERVE - 60) },
}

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

-- Look up a region by name, picking the mobile variant on phones when
-- one exists. Tablets fall through to the desktop region (they have room
-- for it) but should still mind tap-target sizes.
function Layout.For(name)
	if Platform.IsMobile() then
		local m = Layout.MobileRegions[name]
		if m then return m end
	end
	return Layout.Regions[name]
end

-- Padding/sizing constants screens can read to size themselves consistently.
Layout.Metrics = {
	EdgePad        = EDGE_PAD,
	TopBarH        = TOP_BAR_H,
	M_EdgePad      = M_EDGE_PAD,
	M_TopBarH      = M_TOP_BAR_H,
	M_ShellBarH    = M_SHELL_BAR_H,
	M_ShellBarGap  = M_SHELL_BAR_GAP,
	M_BottomRsv    = M_BOTTOM_RESERVE,
	TapTargetMin   = Platform.TapTargetMin,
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
