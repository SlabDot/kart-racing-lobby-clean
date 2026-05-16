--[[
	HUD — TFT-style chrome around the board.

	Layout:
	  TopBar (center)   Stage X-Y · Phase chip · Countdown · Round pips
	  TopRight          Health · Player tag (placeholder leaderboard rail)

	Traits rail (left) lives in Traits.lua; Shop / Level / XP / Gold lives in Shop.lua.
--]]

local UserInputService  = game:GetService("UserInputService")

local Framework  = script.Parent.Parent:WaitForChild("Framework")
local e          = require(Framework:WaitForChild("Create"))
local Component  = require(Framework:WaitForChild("Component"))
local Primitives = require(Framework:WaitForChild("Primitives"))
local Theme      = require(Framework:WaitForChild("Theme"))

local HUD = Component.extend("HUD")
Component.bindNew(HUD)

local PHASE_LABEL = {
	planning   = "PLANNING",
	combat     = "COMBAT",
	postcombat = "RESULT",
}

local PHASE_COLOR = {
	planning   = Color3.fromRGB(120, 200, 255),
	combat     = Color3.fromRGB(255, 110, 110),
	postcombat = Color3.fromRGB(255, 200, 120),
}

local ROUNDS_PER_STAGE = 5

-- Round-type → visual style. See docs/tft-ui-reference.md §3.
-- shape: "circle" (full corner radius) | "diamond" (square rotated 45°)
-- filled: true = colored fill; false = ring (transparent fill, stroke only)
local PIP_TYPE = {
	pvp      = { color = Color3.fromRGB(255, 196, 64),  shape = "diamond", filled = true,  size = 14 },
	pve      = { color = Color3.fromRGB(140, 165, 195), shape = "circle",  filled = true,  size = 14 },
	carousel = { color = Color3.fromRGB(190, 130, 230), shape = "circle",  filled = false, size = 16 },
	boss     = { color = Color3.fromRGB(230, 90, 90),   shape = "diamond", filled = true,  size = 18 },
}

-- Stage-1 is the PvE warm-up in TFT canon; later stages are the standard
-- PvP/carousel/boss cadence. Even though our combat is just a coin-flip,
-- the pips should still read the schedule so players know what's coming.
local function roundTypeFor(stage, roundIdx)
	if stage <= 1 then
		if roundIdx <= 3 then return "pve" end
		return "carousel"
	end
	if roundIdx <= 3 then return "pvp" end
	if roundIdx == 4 then return "carousel" end
	return "boss"
end

local function isMobile()
	return UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled
end

local function applyPipType(pip, roundType)
	local style = PIP_TYPE[roundType] or PIP_TYPE.pvp
	pip.frame.Size = UDim2.fromOffset(style.size, style.size)
	pip.frame.Rotation = (style.shape == "diamond") and 45 or 0
	pip.frame.BackgroundColor3 = style.color
	pip.frame.BackgroundTransparency = style.filled and 0 or 1
	-- Round corners only for "circle"; "diamond" keeps square corners so
	-- the rotation reads as a sharp lozenge.
	pip.corner.CornerRadius = (style.shape == "circle") and UDim.new(1, 0) or UDim.new(0, 2)
	pip.stroke.Color = style.color
	pip.stroke.Thickness = style.filled and 1 or 2
	pip.baseColor = style.color
	pip.filled = style.filled
end

local function applyPipState(pip, isPast, isCurrent, phase)
	if not pip.baseColor then return end
	if isCurrent then
		local hi = PHASE_COLOR[phase] or pip.baseColor
		pip.frame.BackgroundColor3 = pip.filled and hi or pip.baseColor
		pip.frame.BackgroundTransparency = pip.filled and 0 or 1
		pip.stroke.Color = hi
		pip.stroke.Transparency = 0
	elseif isPast then
		pip.frame.BackgroundColor3 = pip.baseColor
		pip.frame.BackgroundTransparency = pip.filled and 0.55 or 1
		pip.stroke.Color = pip.baseColor
		pip.stroke.Transparency = 0.55
	else
		pip.frame.BackgroundColor3 = pip.baseColor
		pip.frame.BackgroundTransparency = pip.filled and 0.15 or 1
		pip.stroke.Color = pip.baseColor
		pip.stroke.Transparency = 0.15
	end
end

local function buildPipRow(self)
	local pips = {}
	self.refs.pips = {}
	for i = 1, ROUNDS_PER_STAGE do
		local pipBag = {}
		-- Wrap each pip in a fixed-size cell so size/rotation changes
		-- (diamond vs circle) don't shift neighbors.
		local cell = e("Frame", {
			Size = UDim2.fromOffset(32, 32),
			BackgroundTransparency = 1,
			LayoutOrder = i,
			Children = {
				e("Frame", {
					AnchorPoint = Vector2.new(0.5, 0.5),
					Position = UDim2.fromScale(0.5, 0.5),
					Size = UDim2.fromOffset(22, 22),
					BackgroundColor3 = Color3.fromRGB(60, 70, 90),
					BorderSizePixel = 0,
					Corner = UDim.new(1, 0),
					Stroke = {
						Color = Theme.Colors.PanelStroke,
						Thickness = 1,
						Transparency = 0.4,
					},
					Ref = function(inst)
						pipBag.frame = inst
						pipBag.corner = inst:FindFirstChildOfClass("UICorner")
						pipBag.stroke = inst:FindFirstChildOfClass("UIStroke")
					end,
				}),
			},
		})
		self.refs.pips[i] = pipBag
		table.insert(pips, cell)
	end
	return e("Frame", {
		BackgroundTransparency = 1,
		Size = UDim2.fromOffset(32 * ROUNDS_PER_STAGE + 6 * (ROUNDS_PER_STAGE - 1), 34),
		LayoutOrder = 3,
		Layout = {
			Type = "UIListLayout",
			FillDirection = Enum.FillDirection.Horizontal,
			SortOrder = Enum.SortOrder.LayoutOrder,
			Padding = UDim.new(0, 4),
			VerticalAlignment = Enum.VerticalAlignment.Center,
		},
		Children = pips,
	})
end

function HUD:Render()
	local refs = self.refs
	local scale = isMobile() and 1.15 or 1.0
	-- Hero-sized round banner. Reads across the whole arena instead of
	-- hiding in a small chip — stage label is huge, phase + timer next to
	-- it, pip row underneath.
	local barW = math.floor(720 * scale)
	local barH = math.floor(110 * scale)

	local topBar = Primitives.Panel({
		Name = "TopBar",
		AnchorPoint = Vector2.new(0.5, 0),
		-- Sits below the leaderboard portrait strip (~78 px tall, anchored at
		-- top). Don't shrink this — the round indicator is the player's main
		-- "where am I in the game" read.
		Position = UDim2.new(0.5, 0, 0, 84),
		Size = UDim2.fromOffset(barW, barH),
		Padding = {
			PaddingLeft = UDim.new(0, 24),
			PaddingRight = UDim.new(0, 24),
			PaddingTop = UDim.new(0, 8),
			PaddingBottom = UDim.new(0, 8),
		},
		Layout = {
			Type = "UIListLayout",
			FillDirection = Enum.FillDirection.Horizontal,
			SortOrder = Enum.SortOrder.LayoutOrder,
			Padding = UDim.new(0, 20),
			VerticalAlignment = Enum.VerticalAlignment.Center,
		},
		Children = {
			Primitives.Label({
				Text = "1-1",
				Font = Theme.Font,
				TextSize = math.floor(56 * scale),
				TextColor3 = Theme.Colors.Accent,
				TextXAlignment = Enum.TextXAlignment.Center,
				Size = UDim2.fromOffset(math.floor(160 * scale), math.floor(70 * scale)),
				LayoutOrder = 1,
				Ref = function(i) refs.stageLabel = i end,
			}),
			e("Frame", {
				BackgroundTransparency = 1,
				Size = UDim2.fromOffset(math.floor(220 * scale), math.floor(80 * scale)),
				LayoutOrder = 2,
				Layout = {
					Type = "UIListLayout",
					FillDirection = Enum.FillDirection.Vertical,
					SortOrder = Enum.SortOrder.LayoutOrder,
					HorizontalAlignment = Enum.HorizontalAlignment.Center,
					Padding = UDim.new(0, 4),
				},
				Children = {
					Primitives.Label({
						Text = "PLANNING",
						Font = Theme.Font,
						TextSize = math.floor(22 * scale),
						TextColor3 = PHASE_COLOR.planning,
						Size = UDim2.new(1, 0, 0, math.floor(26 * scale)),
						TextXAlignment = Enum.TextXAlignment.Center,
						LayoutOrder = 1,
						Ref = function(i) refs.phaseLabel = i end,
					}),
					Primitives.Label({
						Text = "--",
						Font = Theme.Font,
						TextSize = math.floor(40 * scale),
						TextColor3 = Theme.Colors.Text,
						Size = UDim2.new(1, 0, 0, math.floor(48 * scale)),
						TextXAlignment = Enum.TextXAlignment.Center,
						LayoutOrder = 2,
						Ref = function(i) refs.timerLabel = i end,
					}),
				},
			}),
			buildPipRow(self),
		},
	})

	local topRight = Primitives.Panel({
		Name = "PlayerBadge",
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -12, 0, 78),
		Size = UDim2.fromOffset(math.floor(190 * scale), barH),
		Padding = {
			PaddingLeft = UDim.new(0, 12),
			PaddingRight = UDim.new(0, 12),
		},
		Layout = {
			Type = "UIListLayout",
			FillDirection = Enum.FillDirection.Horizontal,
			SortOrder = Enum.SortOrder.LayoutOrder,
			VerticalAlignment = Enum.VerticalAlignment.Center,
			Padding = UDim.new(0, 12),
		},
		Children = {
			-- HP intentionally not duplicated here — the leaderboard rail
			-- on the right edge is the canonical player-HP display (TFT
			-- pattern). HUD keeps only the player-identity tag and the
			-- team-size pill so players can see the team_cap at a glance.
			Primitives.Stat({
				caption = "BOARD", value = "0/1",
				valueRef = function(i) refs.boardSize = i end,
				frameProps = { Size = UDim2.fromOffset(72, 44), LayoutOrder = 1 },
			}),
			Primitives.Stat({
				caption = "PLAYER", value = "—",
				valueRef = function(i) refs.name = i end,
				frameProps = { Size = UDim2.fromOffset(100, 44), LayoutOrder = 2 },
			}),
		},
	})

	return e("ScreenGui", {
		Name = "HUD",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		Children = { topBar, topRight },
	})
end

local function paintPipTypes(refs, stage)
	if not refs.pips then return end
	for i, pip in ipairs(refs.pips) do
		applyPipType(pip, roundTypeFor(stage, i))
	end
end

local function paintPipStates(refs, currentRound, phase)
	if not refs.pips then return end
	for i, pip in ipairs(refs.pips) do
		applyPipState(pip, i < currentRound, i == currentRound, phase)
	end
end

function HUD:OnUpdate(state)
	local r = self.refs
	if state.stage ~= nil or state.round ~= nil then
		local s = state.stage or self.state.stage or 1
		local rd = state.round or self.state.round or 1
		r.stageLabel.Text = string.format("%d-%d", s, rd)
	end
	if state.phase ~= nil then
		r.phaseLabel.Text = PHASE_LABEL[state.phase] or string.upper(state.phase)
		r.phaseLabel.TextColor3 = PHASE_COLOR[state.phase] or Theme.Colors.Text
	end
	if state.stage ~= nil and state.stage ~= self._lastStage then
		paintPipTypes(r, state.stage)
		self._lastStage = state.stage
	end
	if state.round ~= nil or state.phase ~= nil then
		paintPipStates(r, state.round or 1, state.phase or "planning")
	end
	if state.timer ~= nil then r.timerLabel.Text = tostring(state.timer) end
	-- (state.health intentionally not written here — leaderboard rail owns HP.)
	if state.playerName ~= nil or state.slot ~= nil then
		local slot = state.slot or self.state.slot
		local name = state.playerName or self.state.playerName or ""
		r.name.Text = slot and string.format("[%d] %s", slot, name) or name
	end
	if r.boardSize and (state.boardCount ~= nil or state.level ~= nil) then
		local count = state.boardCount or self.state.boardCount or 0
		local lvl   = state.level or self.state.level or 1
		r.boardSize.Text = string.format("%d/%d", count, lvl)
		-- Red when full so the player can see the cap at a glance.
		r.boardSize.TextColor3 = (count >= lvl)
			and Color3.fromRGB(255, 140, 140)
			or Theme.Colors.Text
	end
end

return HUD
