--[[
	FavoredGods — right-side HUD panel that mirrors TFT Set 17's
	"Favored Gods" widget.

	Top row: the god you're currently most aligned with (highest
	`godAffinity` count), with their title and a colored accent matching
	the god's identity. Once `activeBoon` is set (Stage 5+), that god is
	pinned here permanently and gets a glowing crown.

	Below: an upcoming-rounds list of every remaining X-4 Space God round
	this match, so the player can see how many more "Choose offering"
	moments they have left to lock in alignment.

	State shape consumed by :Update:
	  {
	    stage        = number,
	    round        = number,
	    godAffinity  = { [godId] = number },
	    activeBoon   = godId | nil,
	  }
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local SpaceGods   = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("SpaceGods"))
local RoundFormat = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Configs"):WaitForChild("RoundFormat"))

local Framework  = script.Parent.Parent:WaitForChild("Framework")
local e          = require(Framework:WaitForChild("Create"))
local Component  = require(Framework:WaitForChild("Component"))
local Primitives = require(Framework:WaitForChild("Primitives"))
local Theme      = require(Framework:WaitForChild("Theme"))

local FavoredGods = Component.extend("FavoredGods")
Component.bindNew(FavoredGods)

FavoredGods.Transitions = { enter = "Fade", exit = "Fade" }

local PANEL_W    = 220
local UPCOMING_N = 4         -- how many future X-4 rounds to list

local function colorFromTuple(t)
	if typeof(t) == "table" and #t >= 3 then
		return Color3.fromRGB(t[1], t[2], t[3])
	end
	return Theme.Colors.Accent
end

-- Pick the god with the highest affinity count. Ties broken alphabetically
-- by godId for stable display. Returns (godId, count) or (nil, 0).
local function topGod(affinity)
	if not affinity then return nil, 0 end
	local ids = {}
	for id in pairs(affinity) do table.insert(ids, id) end
	table.sort(ids)
	local bestId, bestCount = nil, 0
	for _, id in ipairs(ids) do
		if (affinity[id] or 0) > bestCount then
			bestId, bestCount = id, affinity[id]
		end
	end
	return bestId, bestCount
end

-- Walk the round schedule forward from (stage, round+1) and collect up to
-- `n` upcoming `kind = "spacegod"` rounds. Stops at stage 10 as a sanity
-- cap (matches how RoundManager rolls past the declared stages).
local function upcomingSpaceGodRounds(stage, round, n)
	local out = {}
	local s, r = stage, round
	for _ = 1, 200 do
		r = r + 1
		if r > RoundFormat.RoundsInStage(s) then
			r = 1
			s = s + 1
		end
		if s > 10 then break end
		local def = RoundFormat.GetRound(s, r)
		if def and RoundFormat.IsSpaceGod(def) then
			table.insert(out, { stage = s, round = r })
			if #out >= n then break end
		end
	end
	return out
end

function FavoredGods:Render()
	local refs = self.refs
	refs.upcomingRows = {}

	-- Pre-build a fixed number of upcoming-round rows; show/hide via
	-- Visible + text update on each refresh.
	local upcomingChildren = {}
	for i = 1, UPCOMING_N do
		local rowRefs = {}
		refs.upcomingRows[i] = rowRefs
		table.insert(upcomingChildren, e("Frame", {
			Size = UDim2.new(1, 0, 0, 22),
			BackgroundTransparency = 1,
			LayoutOrder = i,
			Visible = false,
			Ref = function(inst) rowRefs.frame = inst end,
			Children = {
				Primitives.Label({
					Text = "?-?",
					Font = Theme.Font,
					TextSize = 13,
					TextColor3 = Theme.Colors.Accent,
					Size = UDim2.new(0, 36, 1, 0),
					Position = UDim2.fromOffset(0, 0),
					Ref = function(inst) rowRefs.label = inst end,
				}),
				Primitives.Label({
					Text = "Choose offering",
					Font = Theme.FontRegular,
					TextSize = 13,
					TextColor3 = Theme.Colors.TextMuted,
					Size = UDim2.new(1, -40, 1, 0),
					Position = UDim2.fromOffset(40, 0),
				}),
			},
		}))
	end

	local panel = Primitives.Panel({
		Size = UDim2.fromOffset(PANEL_W, 260),
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -16, 0, 90),    -- below leaderboard rail
		BackgroundColor3 = Color3.fromRGB(18, 22, 32),
		Padding = {
			PaddingTop    = UDim.new(0, 10),
			PaddingBottom = UDim.new(0, 10),
			PaddingLeft   = UDim.new(0, 12),
			PaddingRight  = UDim.new(0, 12),
		},
		Layout = {
			Type = "UIListLayout",
			SortOrder = Enum.SortOrder.LayoutOrder,
			Padding = UDim.new(0, 6),
		},
		Ref = function(inst) refs.panel = inst end,
		Children = {
			-- Header row.
			Primitives.Label({
				Text = "FAVORED GODS",
				Font = Theme.Font,
				TextSize = 14,
				TextColor3 = Theme.Colors.TextMuted,
				Size = UDim2.new(1, 0, 0, 18),
				LayoutOrder = 1,
			}),

			-- Top god block.
			e("Frame", {
				Name = "TopGod",
				Size = UDim2.new(1, 0, 0, 48),
				BackgroundColor3 = Color3.fromRGB(28, 32, 46),
				BorderSizePixel = 0,
				Corner = UDim.new(0, 6),
				LayoutOrder = 2,
				Stroke = {
					Color = Theme.Colors.PanelStroke,
					Thickness = 1.5,
					Transparency = 0.4,
				},
				Padding = {
					PaddingLeft  = UDim.new(0, 8),
					PaddingRight = UDim.new(0, 8),
				},
				Ref = function(inst)
					refs.topGod = inst
					refs.topGodStroke = inst:FindFirstChildOfClass("UIStroke")
				end,
				Children = {
					-- Icon glyph.
					Primitives.Label({
						Text = "✦",
						Font = Theme.Font,
						TextSize = 28,
						TextColor3 = Theme.Colors.Accent,
						TextXAlignment = Enum.TextXAlignment.Center,
						AnchorPoint = Vector2.new(0, 0.5),
						Position = UDim2.new(0, 0, 0.5, 0),
						Size = UDim2.fromOffset(32, 32),
						Ref = function(inst) refs.icon = inst end,
					}),
					-- Name.
					Primitives.Label({
						Text = "—",
						Font = Theme.Font,
						TextSize = 16,
						TextColor3 = Theme.Colors.Text,
						AnchorPoint = Vector2.new(0, 0),
						Position = UDim2.new(0, 40, 0, 4),
						Size = UDim2.new(1, -80, 0, 18),
						Ref = function(inst) refs.godName = inst end,
					}),
					-- Title.
					Primitives.Label({
						Text = "Choose a god",
						Font = Theme.FontRegular,
						TextSize = 12,
						TextColor3 = Theme.Colors.TextMuted,
						AnchorPoint = Vector2.new(0, 0),
						Position = UDim2.new(0, 40, 0, 24),
						Size = UDim2.new(1, -80, 0, 16),
						Ref = function(inst) refs.title = inst end,
					}),
					-- Affinity count (top right).
					Primitives.Label({
						Text = "",
						Font = Theme.Font,
						TextSize = 14,
						TextColor3 = Theme.Colors.Accent,
						TextXAlignment = Enum.TextXAlignment.Right,
						AnchorPoint = Vector2.new(1, 0.5),
						Position = UDim2.new(1, 0, 0.5, 0),
						Size = UDim2.fromOffset(40, 20),
						Ref = function(inst) refs.affinityBadge = inst end,
					}),
				},
			}),

			-- Boon description (what unlocks at alignment — or what's already active).
			Primitives.Label({
				Text = "",
				Font = Theme.FontRegular,
				TextSize = 12,
				TextWrapped = true,
				TextColor3 = Color3.fromRGB(200, 205, 220),
				TextXAlignment = Enum.TextXAlignment.Left,
				Size = UDim2.new(1, 0, 0, 30),
				LayoutOrder = 3,
				Ref = function(inst) refs.boonDesc = inst end,
			}),

			-- Alignment progress (e.g. "1 / 2 to align", "Aligned ✓", "Awakened").
			Primitives.Label({
				Text = "",
				Font = Theme.Font,
				TextSize = 12,
				TextColor3 = Theme.Colors.TextMuted,
				TextXAlignment = Enum.TextXAlignment.Left,
				Size = UDim2.new(1, 0, 0, 16),
				LayoutOrder = 4,
				Ref = function(inst) refs.progress = inst end,
			}),

			-- Awakened-boon banner (hidden unless activeBoon is set).
			Primitives.Label({
				Text = "★ BOON AWAKENED ★",
				Font = Theme.Font,
				TextSize = 12,
				TextColor3 = Color3.fromRGB(255, 220, 100),
				TextXAlignment = Enum.TextXAlignment.Center,
				Size = UDim2.new(1, 0, 0, 16),
				LayoutOrder = 5,
				Visible = false,
				Ref = function(inst) refs.boonBanner = inst end,
			}),

			-- Upcoming list header.
			Primitives.Label({
				Text = "UPCOMING OFFERINGS",
				Font = Theme.Font,
				TextSize = 11,
				TextColor3 = Theme.Colors.TextMuted,
				Size = UDim2.new(1, 0, 0, 14),
				LayoutOrder = 6,
			}),

			-- Upcoming rows container.
			e("Frame", {
				Size = UDim2.new(1, 0, 0, UPCOMING_N * 24),
				BackgroundTransparency = 1,
				LayoutOrder = 7,
				Layout = {
					Type = "UIListLayout",
					SortOrder = Enum.SortOrder.LayoutOrder,
					Padding = UDim.new(0, 2),
				},
				Children = upcomingChildren,
			}),
		},
	})

	return e("ScreenGui", {
		Name = "FavoredGodsOverlay",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		DisplayOrder = 12,
		Enabled = false,    -- hidden until Show() opens it
		Ref = function(inst) refs.root = inst end,
		Children = { panel },
	})
end

function FavoredGods:Show(state)
	if state then self:Update(state) end
	if self.refs and self.refs.root then self.refs.root.Enabled = true end
end

function FavoredGods:Hide()
	if self.refs and self.refs.root then self.refs.root.Enabled = false end
end

function FavoredGods:Toggle(state)
	if not self.refs or not self.refs.root then return end
	if self.refs.root.Enabled then
		self:Hide()
	else
		self:Show(state)
	end
end

-- Preview mode for an opponent's patron — we don't replicate other players'
-- godAffinity, so just show the god identity + boon description.
function FavoredGods:ShowPreview(godId)
	if not self.refs or not self.refs.panel then return end
	local SpaceGods = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("SpaceGods"))
	local def = SpaceGods.Get(godId)
	if not def then return end
	local refs = self.refs
	local color = colorFromTuple(def.color)
	refs.icon.Text = def.icon or "✦"
	refs.icon.TextColor3 = color
	refs.godName.Text = def.name or "?"
	refs.title.Text   = def.title or ""
	refs.affinityBadge.Text = "RIVAL"
	refs.affinityBadge.TextColor3 = color
	if refs.topGodStroke then refs.topGodStroke.Color = color end
	if refs.boonDesc then
		refs.boonDesc.Text = (def.boon and def.boon.desc) or ""
	end
	if refs.progress then
		refs.progress.Text = "Opponent's patron"
		refs.progress.TextColor3 = Theme.Colors.TextMuted
	end
	if refs.boonBanner then refs.boonBanner.Visible = false end
	-- Hide the upcoming list for opponent preview — irrelevant to them.
	for i = 1, UPCOMING_N do
		local rowRefs = refs.upcomingRows[i]
		if rowRefs and rowRefs.frame then rowRefs.frame.Visible = false end
	end
	refs.root.Enabled = true
end

function FavoredGods:Update(state)
	if not self.refs or not self.refs.panel then return end
	local refs = self.refs

	local godId, count = topGod(state.godAffinity)
	local activeId = state.activeBoon
	local displayId = activeId or godId

	if displayId then
		local def = SpaceGods.Get(displayId)
		if def then
			local color = colorFromTuple(def.color)
			refs.icon.Text = def.icon or "✦"
			refs.icon.TextColor3 = color
			refs.godName.Text = def.name or "?"
			refs.title.Text   = def.title or ""
			refs.affinityBadge.Text = count > 0 and ("×" .. count) or ""
			refs.affinityBadge.TextColor3 = color
			if refs.topGodStroke then refs.topGodStroke.Color = color end
			-- Boon description: what this god grants on alignment. Pulled
			-- straight from SpaceGods.Defs[id].boon.desc.
			if refs.boonDesc then
				refs.boonDesc.Text = (def.boon and def.boon.desc) or ""
			end
			-- Alignment progress line. Threshold is 2 picks (patron counts
			-- as 1). Three states: building → ready → awakened.
			if refs.progress then
				if activeId then
					refs.progress.Text = "★ Awakened"
					refs.progress.TextColor3 = Color3.fromRGB(255, 220, 100)
				elseif count >= 2 then
					refs.progress.Text = "Aligned ✓  (awakens at Stage 5)"
					refs.progress.TextColor3 = Color3.fromRGB(120, 220, 140)
				else
					refs.progress.Text = ("%d / 2 to align"):format(count or 0)
					refs.progress.TextColor3 = Theme.Colors.TextMuted
				end
			end
		end
	else
		refs.icon.Text = "✦"
		refs.icon.TextColor3 = Theme.Colors.TextMuted
		refs.godName.Text = "—"
		refs.title.Text   = "Pick from an altar to begin"
		refs.affinityBadge.Text = ""
		if refs.boonDesc then refs.boonDesc.Text = "" end
		if refs.progress then refs.progress.Text = "" end
	end

	if refs.boonBanner then
		refs.boonBanner.Visible = activeId ~= nil
	end

	-- Upcoming X-4 rounds.
	local upcoming = upcomingSpaceGodRounds(state.stage or 1, state.round or 0, UPCOMING_N)
	for i = 1, UPCOMING_N do
		local rowRefs = refs.upcomingRows[i]
		local entry = upcoming[i]
		if rowRefs and rowRefs.frame then
			if entry then
				rowRefs.frame.Visible = true
				rowRefs.label.Text = ("%d-%d"):format(entry.stage, entry.round)
			else
				rowRefs.frame.Visible = false
			end
		end
	end
end

return FavoredGods
