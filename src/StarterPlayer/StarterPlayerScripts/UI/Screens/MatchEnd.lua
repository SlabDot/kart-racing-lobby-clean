--[[
	MatchEnd — fullscreen post-game screen.

	Server fires MatchEnded once with a placement list and a winner. We
	render VICTORY (gold) for the winner and DEFEAT (red) for everyone
	else, with the placement strip beneath so you see where you finished
	out of N.

	The screen is purely informational — there's no "play again" wiring;
	the lobby teleport (when it exists) is what brings players back. The
	overlay sits on top of every other UI by using a high DisplayOrder.
--]]

local Framework  = script.Parent.Parent:WaitForChild("Framework")
local e          = require(Framework:WaitForChild("Create"))
local Component  = require(Framework:WaitForChild("Component"))
local Primitives = require(Framework:WaitForChild("Primitives"))
local Theme      = require(Framework:WaitForChild("Theme"))

local MatchEnd = Component.extend("MatchEnd")
Component.bindNew(MatchEnd)
MatchEnd.SkipResponsiveScale = true  -- full-screen modal: avoid double-shrinking

MatchEnd.Transitions = { enter = "FadeScale", exit = "Fade", stagger = 0.04 }

local ROW_H = 32

local function ordinal(n)
	if not n then return "?" end
	local mod100 = n % 100
	if mod100 >= 11 and mod100 <= 13 then return tostring(n) .. "th" end
	local mod10 = n % 10
	if mod10 == 1 then return tostring(n) .. "st" end
	if mod10 == 2 then return tostring(n) .. "nd" end
	if mod10 == 3 then return tostring(n) .. "rd" end
	return tostring(n) .. "th"
end

function MatchEnd:Render()
	local refs = self.refs

	local headline = Primitives.Label({
		Text = "—",
		Font = Theme.Font,
		TextSize = 96,
		TextXAlignment = Enum.TextXAlignment.Center,
		TextColor3 = Theme.Colors.Accent,
		TextStrokeTransparency = 0.3,
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 80),
		Size = UDim2.new(0, 700, 0, 110),
		Ref = function(i) refs.headline = i end,
	})

	local subtitle = Primitives.Label({
		Text = "",
		Font = Theme.FontRegular,
		TextSize = 22,
		TextXAlignment = Enum.TextXAlignment.Center,
		TextColor3 = Theme.Colors.TextMuted,
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 200),
		Size = UDim2.new(0, 700, 0, 30),
		Ref = function(i) refs.subtitle = i end,
	})

	local panel = Primitives.Panel({
		Name = "Standings",
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 260),
		Size = UDim2.fromOffset(420, 360),
		Padding = {
			PaddingTop    = UDim.new(0, 12),
			PaddingBottom = UDim.new(0, 12),
			PaddingLeft   = UDim.new(0, 14),
			PaddingRight  = UDim.new(0, 14),
		},
		Children = {
			Primitives.Label({
				Text = "STANDINGS",
				Font = Theme.Font,
				TextSize = 18,
				TextColor3 = Theme.Colors.Accent,
				TextXAlignment = Enum.TextXAlignment.Center,
				Size = UDim2.new(1, 0, 0, 22),
				LayoutOrder = 1,
			}),
			e("Frame", {
				Position = UDim2.new(0, 0, 0, 30),
				Size = UDim2.new(1, 0, 1, -30),
				BackgroundTransparency = 1,
				Layout = {
					Type = "UIListLayout",
					SortOrder = Enum.SortOrder.LayoutOrder,
					Padding = UDim.new(0, 4),
				},
				Ref = function(i) refs.standingsList = i end,
			}),
		},
		Layout = {
			Type = "UIListLayout",
			SortOrder = Enum.SortOrder.LayoutOrder,
			Padding = UDim.new(0, 6),
		},
	})

	local dim = e("Frame", {
		Name = "Dim",
		Size = UDim2.fromScale(1, 1),
		BackgroundColor3 = Color3.fromRGB(0, 0, 0),
		BackgroundTransparency = 0.25,
		BorderSizePixel = 0,
		ZIndex = 0,
	})

	return e("ScreenGui", {
		Name = "MatchEndOverlay",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		Enabled = false,
		DisplayOrder = 100,
		Ref = function(i) refs.root = i end,
		Children = { dim, headline, subtitle, panel },
	})
end

local function placeRowColor(placement, isMe)
	if placement == 1 then return Color3.fromRGB(255, 196, 64) end
	if isMe then return Color3.fromRGB(120, 200, 255) end
	return Color3.fromRGB(200, 210, 225)
end

function MatchEnd:Show(payload, selfSlot)
	if not payload then return end
	local refs = self.refs
	local mySlot = selfSlot
	local won = (payload.winnerSlot ~= nil) and (mySlot == payload.winnerSlot)
	if won then
		refs.headline.Text = "VICTORY"
		refs.headline.TextColor3 = Color3.fromRGB(255, 220, 110)
	else
		refs.headline.Text = "DEFEAT"
		refs.headline.TextColor3 = Color3.fromRGB(240, 110, 110)
	end

	local myPlacement
	for _, p in ipairs(payload.placements or {}) do
		if p.slot == mySlot then myPlacement = p.placement end
	end
	if won then
		refs.subtitle.Text = "Last legend standing."
	elseif myPlacement then
		refs.subtitle.Text = ("You placed %s out of %d"):format(
			ordinal(myPlacement), #payload.placements)
	else
		refs.subtitle.Text = "Match complete."
	end

	for _, child in ipairs(refs.standingsList:GetChildren()) do
		if child:IsA("Frame") or child:IsA("TextLabel") then child:Destroy() end
	end
	for i, p in ipairs(payload.placements or {}) do
		local isMe = (p.slot == mySlot)
		local row = Primitives.Panel({
			Size = UDim2.new(1, 0, 0, ROW_H),
			LayoutOrder = i,
			BackgroundColor3 = isMe and Color3.fromRGB(50, 60, 80) or Color3.fromRGB(28, 32, 46),
			Padding = {
				PaddingLeft  = UDim.new(0, 10),
				PaddingRight = UDim.new(0, 10),
			},
			Layout = {
				Type = "UIListLayout",
				FillDirection = Enum.FillDirection.Horizontal,
				SortOrder = Enum.SortOrder.LayoutOrder,
				VerticalAlignment = Enum.VerticalAlignment.Center,
				Padding = UDim.new(0, 10),
			},
			Children = {
				Primitives.Label({
					Text = ordinal(p.placement or i),
					Font = Theme.Font,
					TextSize = 18,
					TextColor3 = placeRowColor(p.placement, isMe),
					Size = UDim2.new(0, 60, 1, 0),
					LayoutOrder = 1,
				}),
				Primitives.Label({
					Text = p.name or "?",
					Font = Theme.FontRegular,
					TextSize = 16,
					TextColor3 = Theme.Colors.Text,
					Size = UDim2.new(1, -80, 1, 0),
					LayoutOrder = 2,
				}),
			},
		})
		row.Parent = refs.standingsList
	end

	refs.root.Enabled = true
end

function MatchEnd:Hide()
	if self.refs.root then self.refs.root.Enabled = false end
end

return MatchEnd
