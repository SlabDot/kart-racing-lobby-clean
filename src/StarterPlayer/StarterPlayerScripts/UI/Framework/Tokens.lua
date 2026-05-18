--[[
	Tokens — single source of truth for every platform-conditional value
	in the UI (sizes, scales, padding, baselines).

	Why this module exists: scattering `Platform.IsMobile() and X or Y`
	branches across 29 screens makes mobile tuning impossible — you have
	to grep 29 files to find every place the gear button's size was hard-
	coded. This collects all of them so one edit here changes the whole UI.

	Pattern:
	  local T = require(Framework.Tokens)
	  local size = T.Pick(T.Currency.CardW)       -- platform-conditional
	  local bar  = T.Shell.TabHeight              -- constant (no Pick needed)

	`Pick(t)` rule:
	  t.mobile  → returned when Platform.IsMobile()  (phones)
	  t.touch   → returned when Platform.IsTouch()   (phones + tablets)
	  t.default → otherwise (and as fallback)

	A non-table value is returned as-is so screens can write
	`T.Pick(T.Currency.CardW)` even when the token isn't conditional yet.

	Owner discipline: every magic number that depends on platform belongs
	here. Visual / color tokens stay in Theme.lua.
--]]

local Platform = require(script.Parent:WaitForChild("Platform"))

local T = {}

function T.Pick(token)
	if type(token) ~= "table" then return token end
	if Platform.IsMobile() and token.mobile ~= nil then return token.mobile end
	if Platform.IsTouch()  and token.touch  ~= nil then return token.touch  end
	return token.default
end

-- ── Global responsive scale (ResponsiveScale.lua) ─────────────────────
T.ResponsiveScale = {
	-- Viewport size at which authored offsets render 1:1.
	BaselineDesktop = Vector2.new(1280, 720),
	-- Touch baseline is lower so phones/tablets stay closer to 1.0 —
	-- mobile screens are expected to author their own tighter layouts
	-- rather than relying on a global multiplier to squeeze a desktop
	-- layout into 800px.
	BaselineTouch   = Vector2.new(900, 500),
	Min = 0.55,
	Max = 1.0,
}

-- ── HUD (top banner) ──────────────────────────────────────────────────
T.HUD = {
	-- Authored size; per-platform scale is applied separately.
	BannerW = 720,
	BannerH = 110,
	-- Phone shrinks the hero banner aggressively so it stops swallowing
	-- the board. Desktop/tablet stay 1:1.
	BannerScale = { mobile = 0.55, default = 1.0 },
}

-- ── CurrencyHUD ───────────────────────────────────────────────────────
T.Currency = {
	CardW  = { mobile = 170, default = 220 },
	CardH  = { mobile = 44,  default = 56  },
	-- On phones the card drops below the settings gear (both anchor top-
	-- left) instead of overlapping it. On desktop the 16px x-offset
	-- already separates them.
	TopY   = { mobile = 56,  default = 16  },
	LeftX  = 10,
}

-- ── SettingsButton ────────────────────────────────────────────────────
T.Settings = {
	-- Apple HIG 44pt floor; Roblox's own touch buttons sit near 48.
	BtnSize  = { touch = 48,  default = 36  },
	PanelW   = { touch = 240, default = 200 },
	RowH     = { touch = 44,  default = 32  },
}

-- ── MobileShell (bottom tab bar) ──────────────────────────────────────
T.Shell = {
	TabWidth   = 76,
	TabHeight  = 56,
	TabGap     = 4,
	PadX       = 6,
	PadY       = 4,
}

-- ── Shop (bottom-center bar) ──────────────────────────────────────────
-- Phone has to fit 5 cards + a player column inside ~470px (the clear
-- center channel between thumbstick and jump button on common phones),
-- so the card and column shrink dramatically. Tablet stays close to
-- desktop since the screen has room.
T.Shop = {
	CardW = { mobile = 70, default = 110 },
	CardH = { mobile = 86, default = 94  },
	ColW  = { mobile = 110, default = 130 },
	ColH  = { mobile = 170, default = 160 },
	-- Buttons inside the player column. Phone gets a 44pt floor so XP/
	-- Refresh/Lock are reliably tappable.
	BtnH  = { mobile = 44, default = 30 },
	BtnTextSize = { touch = 16, default = 14 },
	LockTextSize = { touch = 18, default = 16 },
	NameTextSize = { mobile = 13, default = 16 },
	TraitsTextSize = { mobile = 9, default = 11 },
	CostTextSize = { mobile = 13, default = 15 },
}

-- ── Traits rail ───────────────────────────────────────────────────────
-- On phones the rail becomes a drawer panel (full-width-ish, vertically
-- stacked) instead of a side rail since the shell tab bar owns visibility.
T.Traits = {
	-- Position: side-rail X on desktop; centered drawer on mobile.
	RailX        = { mobile = 0,   default = 80 },  -- mobile uses AnchorPoint 0.5
	RailAnchorX  = { mobile = 0.5, default = 0   },
	RailW        = { mobile = 340, default = 190 },
	RailH        = { mobile = 420, default = 360 },
	RowH         = { mobile = 40,  default = 28  },
	RowTextSize  = { mobile = 16,  default = 14  },
}

-- ── ItemBench ─────────────────────────────────────────────────────────
T.ItemBench = {
	-- Phone needs the bigger slot so a finger reliably hits the item
	-- when starting a drag. Desktop keeps the compact 40px slot.
	SlotSize     = { mobile = 46, default = 40 },
	SlotPadding  = { mobile = 6,  default = 4  },
}

-- ── RightPanel (scoreboard rail) ──────────────────────────────────────
-- On phones the panel is shell-managed: it sits centered in the drawer
-- region instead of pinned to the right edge. Tablet keeps the side rail.
T.RightPanel = {
	RowW       = { mobile = 320, default = 200 },
	RowH       = { mobile = 48,  default = 38  },
	HeroW      = { mobile = 340, default = 220 },
	HeroH      = { mobile = 60,  default = 52  },
}

-- ── Modal pickers (Augment, Anvil, SpaceGod, Carousel, Boon) ─────────
-- Phones: shrink each card and switch the row to a vertical stack
-- (otherwise 3 × 240px cards overflow a 600px viewport). Tablets keep
-- the desktop row layout but with slightly smaller cards.
T.Picker = {
	CardW       = { mobile = 280, touch = 220, default = 240 },
	CardH       = { mobile = 180, touch = 320, default = 340 },
	-- Direction is a string the picker passes straight to FillDirection.
	-- Vertical on mobile so 3 cards stack down the screen instead of side-
	-- by-side. The picker scroll-wraps the column if the stack overflows
	-- the viewport on very short phones.
	StackDir    = { mobile = "Vertical", default = "Horizontal" },
	CardGap     = { mobile = 10, default = 24 },
}

-- ── Picker variants with different authored card sizes ────────────────
T.Carousel = {
	CardW = { mobile = 110, default = 170 },
	CardH = { mobile = 170, default = 270 },
}

T.SpaceGod = {
	-- Two big god-portrait cards. Mobile drops them to a vertical stack
	-- and shrinks the card so the full portrait still fits without zoom.
	CardW    = { mobile = 280, default = 320 },
	CardH    = { mobile = 380, default = 460 },
	StackDir = { mobile = "Vertical", default = "Horizontal" },
	CardGap  = { mobile = 14, default = 90 },
}

T.Anvil = {
	CardW = { mobile = 110, default = 160 },
	CardH = { mobile = 150, default = 220 },
}

-- ── Minimap ───────────────────────────────────────────────────────────
-- Stays bottom-right on desktop; on phone we shrink and pull it inward
-- so it doesn't collide with the jump-button safe zone.
T.Minimap = {
	CellSize  = { mobile = 36, default = 46 },
	Gap       = { mobile = 3,  default = 4  },
	Pad       = { mobile = 6,  default = 8  },
	-- Pixel offsets from the bottom-right corner. Phone clears the jump
	-- button and the shell bar.
	OffsetX   = { mobile = 140, default = 16 },
	OffsetY   = { mobile = 90,  default = 16 },
}

-- ── MatchLobby (pre-match player picker) ─────────────────────────────
-- Authored sizes used to leave a 1032×664 grid floating in a 1920×1080
-- screen — only ~33% of the viewport, which read as "1/4 of the screen".
-- Bumping the card size pushes the grid to ~70% width / 84% height on
-- desktop, with the cards staying within a reasonable max so 4K monitors
-- don't get an absurd block. Mobile shrinks below the desktop floor.
T.Lobby = {
	-- Since MatchLobby now opts out of the global responsive UIScale
	-- (SkipResponsiveScale = true), the mobile values aren't compounded
	-- and can stay larger — these are the final on-screen sizes.
	CardW = { mobile = 180, default = 320 },
	CardH = { mobile = 250, default = 440 },
	CardGap = { mobile = 14, default = 28 },
	TitleSize    = { mobile = 34, default = 52 },
	CountdownSize = { mobile = 22, default = 30 },
	ReadyBtnW    = { mobile = 240, default = 320 },
	ReadyBtnH    = { mobile = 56,  default = 64  },
	ReadyBtnTextSize = { mobile = 22, default = 26 },
}

-- ── LoadingScreen (Boot/LoadingScreen.lua) ────────────────────────────
-- Title text was 36pt on a 600px-wide label — a small island in the
-- middle of a wide monitor. Scaled up for desktop, kept readable on phone.
T.Loading = {
	TitleSize = { mobile = 28, default = 64 },
	SubSize   = { mobile = 14, default = 22 },
	TitleW    = { mobile = 320, default = 900 },
	SubW      = { mobile = 320, default = 900 },
}

-- ── Animation / feedback ──────────────────────────────────────────────
-- All durations and amounts live here so the entire UI's "feel" is tuned
-- in one place. Anim.lua reads from this; screens don't.
T.Anim = {
	-- Default enter/exit times. Mobile gets a slightly faster pace so the
	-- shell drawer doesn't feel sluggish under a fingertip.
	EnterDur     = { mobile = 0.16, default = 0.22 },
	ExitDur      = { mobile = 0.12, default = 0.18 },
	-- Children stagger when a panel opens. `Gap` is the delay between
	-- successive child reveals; 0 disables staggering.
	StaggerGap   = { mobile = 0.025, default = 0.035 },
	-- Scale-pop preset endpoints.
	ScaleStart   = 0.88,
	ScalePeak    = 1.03,
	ScaleRest    = 1.0,
	-- Slide presets translate by this many offset pixels.
	SlideOffset  = { mobile = 24, default = 40 },
	-- Button press feedback: depth (UIScale) + duration. Hover lift sits
	-- above the rest scale by HoverLift on desktop only.
	BtnPressScale  = 0.94,
	BtnHoverScale  = 1.04,
	BtnPressDur    = 0.06,
	BtnReleaseDur  = 0.12,
}

-- ── Tap target / accessibility ────────────────────────────────────────
T.A11y = {
	TapMin = Platform.TapTargetMin,  -- 44pt
}

return T
