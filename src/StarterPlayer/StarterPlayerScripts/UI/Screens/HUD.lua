--[[
	HUD — TFT-style chrome around the board.

	Layout:
	  TopBar (center)   Stage X-Y · Phase chip · Countdown · Round pips

	Traits rail (left) lives in Traits.lua; Shop / Level / XP / Gold lives in Shop.lua.
--]]

local Framework  = script.Parent.Parent:WaitForChild("Framework")
local e          = require(Framework:WaitForChild("Create"))
local Component  = require(Framework:WaitForChild("Component"))
local Primitives = require(Framework:WaitForChild("Primitives"))
local Theme      = require(Framework:WaitForChild("Theme"))
local Platform   = require(Framework:WaitForChild("Platform"))
local Tokens     = require(Framework:WaitForChild("Tokens"))

local HUD = Component.extend("HUD")
Component.bindNew(HUD)

-- Subtle fade-in for persistent chrome — too aggressive an entrance would
-- be distracting given the HUD shows on every round transition.
HUD.Transitions = { enter = "Fade", exit = "Fade" }

local PHASE_LABEL = {
	planning   = "PLANNING",
	combat     = "COMBAT",
}

local PHASE_COLOR = {
	planning   = Color3.fromRGB(120, 200, 255),
	combat     = Color3.fromRGB(255, 110, 110),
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
	-- Phone shrink driven by Tokens.HUD.BannerScale — see Tokens.lua.
	-- (Previous code multiplied by 1.15 on mobile, which combined with
	--  the global UIScale was the "way over big" regression.)
	local scale = Tokens.Pick(Tokens.HUD.BannerScale)
	local barW = math.floor(Tokens.HUD.BannerW * scale)
	local barH = math.floor(Tokens.HUD.BannerH * scale)

	local topBar = Primitives.Panel({
		Name = "TopBar",
		AnchorPoint = Vector2.new(0.5, 0),
		-- Leaderboard is now a right-side vertical rail, so TopBar sits near
		-- the top-center with a small inset. Keep width narrower than the
		-- screen so it doesn't collide with the right rail (~220px wide).
		Position = UDim2.new(0.5, 0, 0, 8),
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

	local opponentBanner = e("Frame", {
		Name = "OpponentBanner",
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, barH + 14),
		Size = UDim2.fromOffset(220, 32),
		BackgroundColor3 = Color3.fromRGB(15, 10, 20),
		BackgroundTransparency = 0.25,
		BorderSizePixel = 0,
		Visible = false,
		Ref = function(i) refs.opponentBanner = i end,
		Corner = UDim.new(0, 6),
		Children = {
			Primitives.Label({
				Text = "",
				Font = Theme.Font,
				TextSize = 16,
				TextColor3 = Color3.new(1, 1, 1),
				Size = UDim2.new(1, 0, 1, 0),
				TextXAlignment = Enum.TextXAlignment.Center,
				Ref = function(i) refs.opponentLabel = i end,
			}),
		},
	})

	return e("ScreenGui", {
		Name = "HUD",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		Children = { topBar, opponentBanner },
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
	-- opponent field: truthy string shows the "vs." banner; nil/false hides it.
	if state.opponent ~= nil then
		if r.opponentBanner and r.opponentLabel then
			if state.opponent then
				r.opponentLabel.Text = "\xe2\x9a\x94 vs. " .. tostring(state.opponent)
				r.opponentBanner.Visible = true
			else
				r.opponentBanner.Visible = false
			end
		end
	end
end

return HUD
