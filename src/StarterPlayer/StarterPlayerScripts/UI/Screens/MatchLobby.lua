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

local BOT_AVATAR = "rbxasset://textures/ui/GuiImagePlaceholder.png"
local function avatarUri(slotData)
	if slotData.isBot or not slotData.userId then return BOT_AVATAR end
	return string.format("rbxthumb://type=AvatarHeadShot&id=%d&w=150&h=150", slotData.userId)
end

local MatchLobby = Component.extend("MatchLobby")
Component.bindNew(MatchLobby)

local CARD_SIZE   = Vector2.new(240, 320)
local CARD_GAP    = 24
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

	return e("Frame", {
		Name = "Card_" .. index,
		Size = UDim2.fromOffset(CARD_SIZE.X, CARD_SIZE.Y),
		BackgroundColor3 = STATUS_COLOR.empty,
		BorderSizePixel = 0,
		LayoutOrder = index,
		Ref = function(i) cardRefs.frame = i end,
		Children = {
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
end

function MatchLobby:Render()
	local refs = self.refs
	refs.cards = {}

	local gridWidth  = GRID_COLS * CARD_SIZE.X + (GRID_COLS - 1) * CARD_GAP
	local gridHeight = GRID_ROWS * CARD_SIZE.Y + (GRID_ROWS - 1) * CARD_GAP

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
			-- Title (top center).
			Primitives.Label({
				Name = "Title",
				Text = "Match Lobby",
				Font = Theme.Font,
				TextSize = 40,
				TextColor3 = Theme.Colors.Accent,
				TextXAlignment = Enum.TextXAlignment.Center,
				AnchorPoint = Vector2.new(0.5, 0),
				Position = UDim2.new(0.5, 0, 0, 48),
				Size = UDim2.new(1, 0, 0, 48),
				BackgroundTransparency = 1,
			}),

			-- Countdown / status line.
			Primitives.Label({
				Name = "Countdown",
				Text = "Waiting for players…",
				Font = Theme.Font,
				TextSize = 24,
				TextColor3 = Theme.Colors.Text,
				TextXAlignment = Enum.TextXAlignment.Center,
				AnchorPoint = Vector2.new(0.5, 0),
				Position = UDim2.new(0.5, 0, 0, 104),
				Size = UDim2.new(1, 0, 0, 32),
				BackgroundTransparency = 1,
				Ref = function(i) refs.countdown = i end,
			}),

			-- 2×4 card grid — centered.
			e("Frame", {
				Name = "Grid",
				AnchorPoint = Vector2.new(0.5, 0.5),
				Position = UDim2.fromScale(0.5, 0.5),
				Size = UDim2.fromOffset(gridWidth, gridHeight),
				BackgroundTransparency = 1,
				Children = {
					e("UIGridLayout", {
						CellSize = UDim2.fromOffset(CARD_SIZE.X, CARD_SIZE.Y),
						CellPadding = UDim2.fromOffset(CARD_GAP, CARD_GAP),
						SortOrder = Enum.SortOrder.LayoutOrder,
						HorizontalAlignment = Enum.HorizontalAlignment.Center,
					}),
					unpack(cardChildren),
				},
			}),

			-- Ready button — pinned bottom center. Toggle: starts the match
			-- once half of the present players are ready (bots fill the rest).
			Primitives.Button({
				Name = "ReadyButton",
				Text = "Ready",
				TextSize = 20,
				AnchorPoint = Vector2.new(0.5, 1),
				Position = UDim2.new(0.5, 0, 1, -120),
				Size = UDim2.fromOffset(260, 52),
				Ref = function(i) refs.readyBtn = i end,
				Children = {
					e("UICorner", { CornerRadius = UDim.new(0, 8) }),
				},
			}),

			-- "Ready X / Y" tally, just under the Ready button.
			Primitives.Label({
				Name = "ReadyTally",
				Text = "",
				Font = Theme.Font,
				TextSize = 16,
				TextColor3 = Theme.Colors.TextMuted,
				TextXAlignment = Enum.TextXAlignment.Center,
				AnchorPoint = Vector2.new(0.5, 1),
				Position = UDim2.new(0.5, 0, 1, -84),
				Size = UDim2.new(1, 0, 0, 22),
				BackgroundTransparency = 1,
				Ref = function(i) refs.readyTally = i end,
			}),

			-- Footer "Loading…" line — animated dots while the lifecycle
			-- spins up. Visible across waiting / loading / countdown so the
			-- screen always looks alive.
			Primitives.Label({
				Name = "LoadingText",
				Text = "Loading match",
				Font = Theme.FontRegular,
				TextSize = 18,
				TextColor3 = Theme.Colors.TextMuted,
				TextXAlignment = Enum.TextXAlignment.Center,
				AnchorPoint = Vector2.new(0.5, 1),
				Position = UDim2.new(0.5, 0, 1, -48),
				Size = UDim2.new(1, 0, 0, 24),
				BackgroundTransparency = 1,
				Ref = function(i) refs.loading = i end,
			}),
		},
	})

	if refs.readyBtn then
		refs.readyBtn.MouseButton1Click:Connect(function()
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
