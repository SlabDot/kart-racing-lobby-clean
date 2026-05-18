--[[
	MatchLobby — pre-match overlay shown while MatchLifecycle is in
	WAITING / COUNTDOWN. Renders an 8-slot grid (2 rows × 4) with one card
	per player slot, a big header (either "Waiting for players…" or
	"Starting in N…"), and a Simulate button that fills empty slots with
	bots and skips the wait timer.

	Driven by the `MatchLobbyState` remote. Snapshot shape:
	  {
	    phase        = "waiting" | "loading" | "countdown" | "running",
	    secondsLeft  = number,        -- countdown or wait timer
	    readyCount   = number,        -- how many present players have readied
	    readyNeeded  = number,        -- ceil(presentCount/2), min 1
	    presentCount = number,        -- humans currently in the lobby
	    localReady   = boolean,       -- this client's own ready state
	    slots        = {              -- always length 8
	      [i] = {
	        status         = "empty" | "joining" | "ready",
	        name?          = string,
	        userId?        = number,
	        isBot?         = boolean,
	        ready?         = boolean,
	        level?         = number,
	        wins?          = number,
	        totalMatches?  = number,
	        bestPlacement? = number,
	      }
	    },
	  }

	Public:
	  :Update(snapshot)   — apply a new snapshot; auto-shows if not running.
	  :Hide()             — force-hide (server transitions to running).
	  :SetReadyHandler(fn)  — called when the Ready button is clicked.
--]]

local Players = game:GetService("Players")

local Framework  = script.Parent.Parent:WaitForChild("Framework")
local e          = require(Framework:WaitForChild("Create"))
local Component  = require(Framework:WaitForChild("Component"))
local Primitives = require(Framework:WaitForChild("Primitives"))
local Theme      = require(Framework:WaitForChild("Theme"))
local Tokens     = require(Framework:WaitForChild("Tokens"))

local BOT_AVATAR = "rbxasset://textures/ui/GuiImagePlaceholder.png"
local function avatarUri(slotData)
	if slotData.isBot or not slotData.userId then return BOT_AVATAR end
	return string.format("rbxthumb://type=AvatarHeadShot&id=%d&w=150&h=150", slotData.userId)
end

local MatchLobby = Component.extend("MatchLobby")
Component.bindNew(MatchLobby)
MatchLobby.SkipResponsiveScale = true  -- full-screen modal: avoid double-shrinking

MatchLobby.Transitions = { enter = "FadeScale", exit = "Fade", stagger = 0.04 }

-- All platform-conditional sizing in Tokens.Lobby.
local CARD_SIZE   = Vector2.new(Tokens.Pick(Tokens.Lobby.CardW), Tokens.Pick(Tokens.Lobby.CardH))
local CARD_GAP    = Tokens.Pick(Tokens.Lobby.CardGap)
local GRID_COLS   = 4
local GRID_ROWS   = 2

local STATUS_COLOR = {
	empty   = Color3.fromRGB(38, 42, 52),
	joining = Color3.fromRGB(110, 100, 60),
	ready   = Color3.fromRGB(40, 90, 60),
}

local STATUS_LABEL = {
	empty   = "Empty",
	joining = "Joining…",
	ready   = "Ready",
}

local function buildCard(refs, index)
	local cardRefs = {}
	refs.cards[index] = cardRefs

	-- Card fills its UIGridLayout cell (Size scale 1,1), keeps its
	-- authored portrait aspect via UIAspectRatioConstraint, AND its
	-- internal pixel layout is scaled-to-fit via Primitives.BindAutoScale
	-- on the frame (bound below after construction). That way the
	-- avatar/name/badges/etc. — all authored at fixed pixel offsets —
	-- shrink and grow as one unit instead of being stranded at their
	-- desktop pixel sizes when the cell is smaller.
	local cardAspect = CARD_SIZE.X / CARD_SIZE.Y
	local card = e("Frame", {
		Name = "Card_" .. index,
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = STATUS_COLOR.empty,
		BorderSizePixel = 0,
		LayoutOrder = index,
		Ref = function(i) cardRefs.frame = i end,
		Children = {
			e("UIAspectRatioConstraint", {
				AspectRatio = cardAspect,
				DominantAxis = Enum.DominantAxis.Height,
				AspectType   = Enum.AspectType.FitWithinMaxSize,
			}),
			e("UICorner", { CornerRadius = UDim.new(0, 8) }),
			e("UIStroke", {
				Color = Color3.fromRGB(80, 90, 110),
				Thickness = 1.5,
				Transparency = 0.4,
				Ref = function(i) cardRefs.stroke = i end,
			}),

			-- Slot number badge (top-left corner).
			Primitives.Label({
				Name = "SlotBadge",
				Text = tostring(index),
				Font = Theme.Font,
				TextSize = 14,
				TextColor3 = Theme.Colors.TextMuted,
				TextXAlignment = Enum.TextXAlignment.Left,
				Position = UDim2.new(0, 10, 0, 8),
				Size = UDim2.new(0, 30, 0, 16),
				BackgroundTransparency = 1,
				Ref = function(i) cardRefs.slotBadge = i end,
			}),

			-- "READY" badge (top-right). Visible only when a real player has
			-- pressed ready in the lobby.
			Primitives.Label({
				Name = "ReadyBadge",
				Text = "READY",
				Font = Theme.Font,
				TextSize = 12,
				TextColor3 = Color3.fromRGB(120, 230, 150),
				TextXAlignment = Enum.TextXAlignment.Center,
				AnchorPoint = Vector2.new(1, 0),
				Position = UDim2.new(1, -8, 0, 6),
				Size = UDim2.new(0, 58, 0, 18),
				BackgroundColor3 = Color3.fromRGB(20, 60, 36),
				BackgroundTransparency = 0.15,
				BorderSizePixel = 0,
				Visible = false,
				Ref = function(i) cardRefs.readyBadge = i end,
				Children = {
					e("UICorner", { CornerRadius = UDim.new(0, 4) }),
					e("UIStroke", {
						Color = Color3.fromRGB(120, 230, 150),
						Thickness = 1,
						Transparency = 0.3,
					}),
				},
			}),

			-- Roblox avatar headshot (circular). Loaded via rbxthumb URI when
			-- a userId is present; bots fall back to a placeholder texture.
			e("ImageLabel", {
				Name = "Avatar",
				AnchorPoint = Vector2.new(0.5, 0),
				Position = UDim2.new(0.5, 0, 0, 28),
				Size = UDim2.fromOffset(96, 96),
				BackgroundColor3 = Color3.fromRGB(28, 32, 42),
				BorderSizePixel = 0,
				Image = "",
				ScaleType = Enum.ScaleType.Crop,
				Ref = function(i) cardRefs.avatar = i end,
				Children = {
					e("UICorner", { CornerRadius = UDim.new(1, 0) }),
					e("UIStroke", {
						Color = Color3.fromRGB(60, 70, 90),
						Thickness = 2,
						Transparency = 0.3,
					}),
				},
			}),

			-- Player name (centered, larger).
			Primitives.Label({
				Name = "PlayerName",
				Text = "—",
				Font = Theme.Font,
				TextSize = 18,
				TextColor3 = Theme.Colors.Text,
				TextXAlignment = Enum.TextXAlignment.Center,
				TextTruncate = Enum.TextTruncate.AtEnd,
				AnchorPoint = Vector2.new(0.5, 0),
				Position = UDim2.new(0.5, 0, 0, 134),
				Size = UDim2.new(1, -16, 0, 24),
				BackgroundTransparency = 1,
				Ref = function(i) cardRefs.name = i end,
			}),

			-- TL;DR rows (level / W-L / best).
			Primitives.Label({
				Name = "TLDR",
				Text = "",
				Font = Theme.FontRegular,
				TextSize = 13,
				TextColor3 = Theme.Colors.TextMuted,
				TextXAlignment = Enum.TextXAlignment.Center,
				TextWrapped = true,
				AnchorPoint = Vector2.new(0.5, 0),
				Position = UDim2.new(0.5, 0, 0, 164),
				Size = UDim2.new(1, -16, 0, 80),
				BackgroundTransparency = 1,
				Ref = function(i) cardRefs.tldr = i end,
			}),

			-- Status pill at the bottom.
			Primitives.Label({
				Name = "Status",
				Text = STATUS_LABEL.empty,
				Font = Theme.Font,
				TextSize = 13,
				TextColor3 = Theme.Colors.Text,
				TextXAlignment = Enum.TextXAlignment.Center,
				AnchorPoint = Vector2.new(0.5, 1),
				Position = UDim2.new(0.5, 0, 1, -12),
				Size = UDim2.new(1, -24, 0, 22),
				BackgroundColor3 = Color3.fromRGB(0, 0, 0),
				BackgroundTransparency = 0.45,
				BorderSizePixel = 0,
				Ref = function(i) cardRefs.status = i end,
				Children = {
					e("UICorner", { CornerRadius = UDim.new(0, 4) }),
				},
			}),
		},
	})
	-- Pin the card's authored pixel layout to its actual on-screen cell.
	-- Reference size = the original authored card (CARD_SIZE), so when
	-- the grid cell is exactly that size the internal scale is 1.0; when
	-- the cell is smaller (mobile) or larger (4K), the whole card
	-- (avatar, name, badges, status pill) scales as one composite.
	Primitives.BindAutoScale(card, CARD_SIZE, 0.45, 1.6)
	return card
end

function MatchLobby:Render()
	local refs = self.refs
	refs.cards = {}

	local cardChildren = {}
	for i = 1, GRID_ROWS * GRID_COLS do
		table.insert(cardChildren, buildCard(refs, i))
	end

	-- Fullscreen background. Near-opaque so the world behind doesn't bleed
	-- through during the pre-match lobby.
	local background = e("Frame", {
		Name = "Background",
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = Color3.fromRGB(8, 10, 16),
		BackgroundTransparency = 0.04,
		BorderSizePixel = 0,
		Ref = function(i) refs.panel = i end,
		Children = {
			-- Title — scale-sized (40% of viewport width, 8% tall) with
			-- TextScaled so the text fills the box. UITextSizeConstraint
			-- (baked into Primitives.ScaleLabel) keeps the font in a
			-- legible range across phone → 4K.
			Primitives.ScaleLabel({
				Name = "Title",
				Text = "Match Lobby",
				Font = Theme.Font,
				TextColor3 = Theme.Colors.Accent,
				TextXAlignment = Enum.TextXAlignment.Center,
				AnchorPoint = Vector2.new(0.5, 0),
				Position = UDim2.fromScale(0.5, 0.05),
				Size = UDim2.fromScale(0.5, 0.08),
				BackgroundTransparency = 1,
				MinTextSize = 22, MaxTextSize = 60,
			}),

			-- Countdown — slightly smaller scale slot below the title.
			Primitives.ScaleLabel({
				Name = "Countdown",
				Text = "Waiting for players…",
				Font = Theme.Font,
				TextColor3 = Theme.Colors.Text,
				TextXAlignment = Enum.TextXAlignment.Center,
				AnchorPoint = Vector2.new(0.5, 0),
				Position = UDim2.fromScale(0.5, 0.15),
				Size = UDim2.fromScale(0.45, 0.05),
				BackgroundTransparency = 1,
				MinTextSize = 14, MaxTextSize = 32,
				Ref = function(i) refs.countdown = i end,
			}),

			-- 2×4 card grid — scale-sized so it always fits the viewport.
			-- Width 86% / height 56% of the screen, with a UISizeConstraint
			-- clamping max so 4K monitors don't get an absurd block and
			-- phones don't shrink it past a usable floor. The grid's
			-- CellSize uses scale too (via Primitives.ScaleGrid), so each
			-- card gets exactly 1/4 width and 1/2 height of the grid
			-- minus the configured gap.
			e("Frame", {
				Name = "Grid",
				AnchorPoint = Vector2.new(0.5, 0.5),
				Position = UDim2.fromScale(0.5, 0.52),
				Size = UDim2.fromScale(0.86, 0.56),
				BackgroundTransparency = 1,
				Children = (function()
					local out = {
						e("UISizeConstraint", {
							MinSize = Vector2.new(640, 280),
							MaxSize = Vector2.new(1600, 760),
						}),
						Primitives.ScaleGrid({
							Cols = GRID_COLS,
							Rows = GRID_ROWS,
							GapScale = 0.018,
						}),
					}
					for _, c in ipairs(cardChildren) do table.insert(out, c) end
					return out
				end)(),
			}),

			-- Ready button — scale-sized (22% width × 6% height) but
			-- clamped via Primitives.ScaleButton's MinX/MinY (touch tap
			-- floor) and MaxX/MaxY so it never balloons on 4K.
			Primitives.ScaleButton({
				Name = "ReadyButton",
				Text = "Ready",
				AnchorPoint = Vector2.new(0.5, 1),
				Position = UDim2.fromScale(0.5, 0.88),
				Size = UDim2.fromScale(0.22, 0.07),
				MinX = 200, MinY = 48,
				MaxX = 420, MaxY = 80,
				MinTextSize = 16, MaxTextSize = 28,
				Ref = function(i) refs.readyBtn = i end,
				Children = {
					e("UICorner", { CornerRadius = UDim.new(0, 8) }),
				},
			}),

			-- "Ready X / Y" tally, just under the Ready button.
			Primitives.ScaleLabel({
				Name = "ReadyTally",
				Text = "",
				Font = Theme.Font,
				TextColor3 = Theme.Colors.TextMuted,
				TextXAlignment = Enum.TextXAlignment.Center,
				AnchorPoint = Vector2.new(0.5, 1),
				Position = UDim2.fromScale(0.5, 0.95),
				Size = UDim2.fromScale(0.3, 0.03),
				BackgroundTransparency = 1,
				MinTextSize = 12, MaxTextSize = 20,
				Ref = function(i) refs.readyTally = i end,
			}),

			-- Footer "Loading…" line.
			Primitives.ScaleLabel({
				Name = "LoadingText",
				Text = "Loading match",
				Font = Theme.FontRegular,
				TextColor3 = Theme.Colors.TextMuted,
				TextXAlignment = Enum.TextXAlignment.Center,
				AnchorPoint = Vector2.new(0.5, 1),
				Position = UDim2.fromScale(0.5, 0.99),
				Size = UDim2.fromScale(0.3, 0.03),
				BackgroundTransparency = 1,
				MinTextSize = 12, MaxTextSize = 22,
				Ref = function(i) refs.loading = i end,
			}),
		},
	})

	if refs.readyBtn then
		refs.readyBtn.Activated:Connect(function()
			if self._readyHandler then self._readyHandler() end
		end)
	end

	-- ScreenGui wrapper: full screen, sits above planning HUD / altar
	-- overlay but below MatchEnd (DisplayOrder 100). Enabled controls show
	-- and hide.
	return e("ScreenGui", {
		Name = "MatchLobbyOverlay",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		Enabled = false,
		DisplayOrder = 95,
		Ref = function(i) refs.root = i end,
		Children = { background },
	})
end

local LOCAL_USER_ID = Players.LocalPlayer.UserId
local LOCAL_STROKE  = Color3.fromRGB(255, 220, 110)

local function applyCard(cardRefs, slotData, displayIndex)
	if not cardRefs or not cardRefs.frame then return end
	slotData = slotData or { status = "empty" }
	local status = slotData.status or "empty"

	cardRefs.frame.BackgroundColor3 = STATUS_COLOR[status] or STATUS_COLOR.empty
	if cardRefs.status then
		cardRefs.status.Text = STATUS_LABEL[status] or status
	end
	if cardRefs.name then
		cardRefs.name.Text = slotData.name or "—"
	end
	if cardRefs.slotBadge then
		cardRefs.slotBadge.Text = tostring(displayIndex or "")
	end
	if cardRefs.avatar then
		if status == "empty" then
			cardRefs.avatar.Image = ""
		else
			cardRefs.avatar.Image = avatarUri(slotData)
		end
	end
	-- Highlight the local player's card with an accent stroke so it's easy
	-- to spot among the 8.
	if cardRefs.stroke then
		if slotData.userId and slotData.userId == LOCAL_USER_ID then
			cardRefs.stroke.Color = LOCAL_STROKE
			cardRefs.stroke.Transparency = 0
		else
			cardRefs.stroke.Color = Color3.fromRGB(80, 90, 110)
			cardRefs.stroke.Transparency = 0.4
		end
	end
	if cardRefs.readyBadge then
		cardRefs.readyBadge.Visible = slotData.ready == true and not slotData.isBot
	end
	if cardRefs.tldr then
		local parts = {}
		if slotData.level then table.insert(parts, string.format("Lv %d", slotData.level)) end
		if slotData.wins and slotData.totalMatches then
			local losses = math.max(0, slotData.totalMatches - slotData.wins)
			table.insert(parts, string.format("%d W · %d L", slotData.wins, losses))
		end
		if slotData.bestPlacement then
			table.insert(parts, string.format("Best: #%d", slotData.bestPlacement))
		end
		cardRefs.tldr.Text = table.concat(parts, "\n")
	end
end

local LOADING_DOTS = { "", ".", "..", "..." }

function MatchLobby:Update(snapshot)
	local refs = self.refs
	if not snapshot or not refs.root then return end

	if snapshot.phase == "running" then
		self:Hide()
		return
	end

	local wasShown = refs.root.Enabled
	refs.root.Enabled = true
	if not wasShown then
		self:_startLoadingAnimation()
		if self._shownChangedHandler then self._shownChangedHandler(true) end
	end

	if refs.countdown then
		if snapshot.phase == "countdown" then
			refs.countdown.Text = string.format("Starting in %d…", snapshot.secondsLeft or 0)
			refs.countdown.TextColor3 = Theme.Colors.Accent
		elseif snapshot.phase == "loading" then
			refs.countdown.Text = "Match found — get ready"
			refs.countdown.TextColor3 = Theme.Colors.Text
		else
			local s = snapshot.secondsLeft or 0
			if s > 0 then
				refs.countdown.Text = string.format("Waiting for players… (%ds)", s)
			else
				refs.countdown.Text = "Waiting for players…"
			end
			refs.countdown.TextColor3 = Theme.Colors.Text
		end
	end

	if refs.readyBtn then
		-- Hide the Ready button once we've moved past WAITING — quorum has
		-- already been met (or the wait timer elapsed) and there's nothing
		-- left to toggle.
		local waiting = (snapshot.phase == "waiting")
		refs.readyBtn.Visible = waiting
		if waiting then
			if snapshot.localReady then
				refs.readyBtn.Text = "Cancel Ready"
				refs.readyBtn.BackgroundColor3 = Color3.fromRGB(120, 60, 60)
			else
				refs.readyBtn.Text = "Ready"
				refs.readyBtn.BackgroundColor3 = Color3.fromRGB(40, 110, 70)
			end
		end
	end
	if refs.readyTally then
		if snapshot.phase == "waiting" then
			local rc = snapshot.readyCount or 0
			local rn = snapshot.readyNeeded or 1
			refs.readyTally.Text = string.format("Ready %d / %d", rc, rn)
			refs.readyTally.Visible = true
		else
			refs.readyTally.Visible = false
		end
	end

	-- Reorder so the local player's slot lands on card #1, with the other
	-- entries keeping their relative order. Empty slots pad the tail.
	local incoming = snapshot.slots or {}
	local ordered = {}
	for i = 1, GRID_ROWS * GRID_COLS do
		local entry = incoming[i]
		if entry and entry.userId == LOCAL_USER_ID then
			table.insert(ordered, 1, entry)
		else
			table.insert(ordered, entry or { status = "empty" })
		end
	end

	for i = 1, GRID_ROWS * GRID_COLS do
		applyCard(refs.cards[i], ordered[i], i)
	end
end

-- Dot animation on the "Loading match…" footer. Runs while the lobby is up.
function MatchLobby:_startLoadingAnimation()
	if self._loadingThread then return end
	local refs = self.refs
	self._loadingThread = task.spawn(function()
		local i = 1
		while refs.root and refs.root.Enabled do
			if refs.loading then
				refs.loading.Text = "Loading match" .. LOADING_DOTS[i]
			end
			i = (i % #LOADING_DOTS) + 1
			task.wait(0.35)
		end
		self._loadingThread = nil
	end)
end

function MatchLobby:Hide()
	if not self.refs.root then return end
	local wasShown = self.refs.root.Enabled
	self.refs.root.Enabled = false
	if wasShown and self._shownChangedHandler then
		self._shownChangedHandler(false)
	end
end

function MatchLobby:SetReadyHandler(fn)
	self._readyHandler = fn
end

-- Fired with `true` when the lobby first becomes visible and `false` once it
-- hides on RUNNING. Client uses this to suppress the altar spectate overlay
-- and planning UI panels underneath while the lobby is up.
function MatchLobby:SetShownChangedHandler(fn)
	self._shownChangedHandler = fn
end

return MatchLobby
