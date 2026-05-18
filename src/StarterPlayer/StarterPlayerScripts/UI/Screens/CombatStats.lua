--[[
	CombatStats — TFT-style post-combat stats panel.

	Shows per-unit Damage Dealt / Defense (damage taken) / Healing Done
	for the local player after a combat round ends.

	Layout (right-anchored, sits left of the leaderboard rail):

	  ┌──────────────────────────┐
	  │ [●] 77  Catalinz9        │  ← header: avatar circle, HP, name
	  │ Damage Dealt             │  ← tab label
	  ├──────────────────────────┤
	  │ [●] 3240 ████████████   │  ← unit row (circle + number + bar)
	  │   …up to 9 rows…         │
	  ├──────────────────────────┤
	  │  [⚔ DMG]  [🛡 DEF]  [♥ HEAL] │  ← tab buttons
	  └──────────────────────────┘

	Public API:
	  CombatStats.new():Mount(parent)
	  :Show(payload)   -- populate data and make visible, resets to tab 1
	  :Hide()          -- hide the panel
	  :SetTab(index)   -- 1=damage, 2=defense, 3=healing
	  :Update(patch)   -- raw state patch (Component base)
--]]

local Players       = game:GetService("Players")

local Framework     = script.Parent.Parent:WaitForChild("Framework")
local e             = require(Framework:WaitForChild("Create"))
local Component     = require(Framework:WaitForChild("Component"))
local Primitives    = require(Framework:WaitForChild("Primitives"))
local Theme         = require(Framework:WaitForChild("Theme"))

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Champions     = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Champions"))

---------------------------------------------------------------------------
-- Constants
---------------------------------------------------------------------------

local PANEL_W        = 210
local HEADER_H       = 48
local TAB_LABEL_H    = 20
local ROW_H          = 32
local TAB_BAR_H      = 36
local MAX_ROWS       = 9
local CIRCLE_SIZE    = 28
local BAR_H          = 8
local NUM_LABEL_W    = 54   -- right-aligned number column width

local PADDING_H      = 10   -- horizontal inner padding
local PADDING_V      = 6    -- vertical inner padding

local TAB_DEFS = {
	{ label = "Damage Dealt",  icon = "\xe2\x9a\x94", short = "DMG",  key = "damageDealt",  color = Color3.fromRGB(240, 120, 40)  },
	{ label = "Defense",       icon = "\xf0\x9f\x9b\xa1", short = "DEF",  key = "damageTaken",  color = Color3.fromRGB(80, 160, 240)  },
	{ label = "Healing",       icon = "\xe2\x99\xa5", short = "HEAL", key = "healingDone",  color = Color3.fromRGB(80, 210, 110)  },
}

local TAB_ACTIVE_BG     = Color3.fromRGB(45, 38, 15)
local TAB_INACTIVE_BG   = Color3.fromRGB(22, 26, 36)
local TAB_ACTIVE_STROKE = Color3.fromRGB(255, 196, 64)
local TAB_INACTIVE_STROKE = Color3.fromRGB(60, 70, 95)

local FALLBACK_COLOR    = Color3.fromRGB(110, 120, 140)

---------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------

local championCache = {}
local function getChampion(id)
	if championCache[id] then return championCache[id] end
	local ok, data = pcall(function() return Champions.Get(id) end)
	local result = (ok and data) or nil
	championCache[id] = result or false
	return result
end

local function champColor(id)
	local data = getChampion(id)
	return (data and data.color) or FALLBACK_COLOR
end

local function champLetter(id)
	local data = getChampion(id)
	if data and data.name and #data.name > 0 then
		return string.upper(string.sub(data.name, 1, 1))
	end
	return "?"
end

local function fmtNumber(n)
	-- Compact display: 1 234 → "1234", no separator needed at this scale.
	return tostring(math.floor(n or 0))
end

---------------------------------------------------------------------------
-- Panel height helper (for dynamic sizing)
---------------------------------------------------------------------------

local function panelH(nRows)
	-- header + tab-label row + divider(1) + rows + divider(1) + tab bar
	return HEADER_H
		+ PADDING_V
		+ TAB_LABEL_H
		+ PADDING_V
		+ 1   -- divider
		+ (nRows * ROW_H) + (math.max(0, nRows - 1) * 2)  -- rows + gaps
		+ PADDING_V
		+ 1   -- divider
		+ PADDING_V
		+ TAB_BAR_H
		+ PADDING_V
end

---------------------------------------------------------------------------
-- Build helpers for sub-elements
---------------------------------------------------------------------------

-- Thin horizontal rule
local function Divider()
	return e("Frame", {
		Size = UDim2.new(1, 0, 0, 1),
		BackgroundColor3 = Theme.Colors.PanelStroke,
		BackgroundTransparency = 0.5,
		BorderSizePixel = 0,
	})
end

-- Colored circle with optional letter label
local function Circle(size, color, letter, refFn)
	return e("Frame", {
		Size = UDim2.fromOffset(size, size),
		BackgroundColor3 = color or FALLBACK_COLOR,
		BorderSizePixel = 0,
		Corner = UDim.new(1, 0),
		Ref = refFn,
		Children = letter and {
			Primitives.Label({
				Text = letter,
				Font = Theme.Font,
				TextSize = math.floor(size * 0.5),
				TextColor3 = Color3.new(1, 1, 1),
				Size = UDim2.fromScale(1, 1),
				TextXAlignment = Enum.TextXAlignment.Center,
				TextYAlignment = Enum.TextYAlignment.Center,
			}),
		} or nil,
	})
end

---------------------------------------------------------------------------
-- CombatStats component
---------------------------------------------------------------------------

local CombatStats = Component.extend("CombatStats")
Component.bindNew(CombatStats)

CombatStats.Transitions = { enter = "Fade", exit = "Fade" }

function CombatStats:Render()
	local refs = self.refs

	-- Pre-build MAX_ROWS unit row bags so we can mutate them in-place.
	local rowBags   = {}
	local rowFrames = {}

	for i = 1, MAX_ROWS do
		local bag = {}
		rowBags[i] = bag

		local row = e("Frame", {
			Name = "UnitRow" .. i,
			Size = UDim2.new(1, 0, 0, ROW_H),
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			Visible = false,
			LayoutOrder = i,
			Ref = function(inst) bag.frame = inst end,
			Children = {
				-- Left circle (champion color + letter)
				e("Frame", {
					Name = "CircleWrap",
					Size = UDim2.fromOffset(CIRCLE_SIZE, CIRCLE_SIZE),
					AnchorPoint = Vector2.new(0, 0.5),
					Position = UDim2.new(0, 0, 0.5, 0),
					BackgroundColor3 = FALLBACK_COLOR,
					BorderSizePixel = 0,
					Corner = UDim.new(1, 0),
					Ref = function(inst) bag.circle = inst end,
					Children = {
						Primitives.Label({
							Name = "Letter",
							Text = "?",
							Font = Theme.Font,
							TextSize = math.floor(CIRCLE_SIZE * 0.5),
							TextColor3 = Color3.new(1, 1, 1),
							Size = UDim2.fromScale(1, 1),
							TextXAlignment = Enum.TextXAlignment.Center,
							TextYAlignment = Enum.TextYAlignment.Center,
							Ref = function(inst) bag.letter = inst end,
						}),
					},
				}),

				-- Number label (right-aligned)
				Primitives.Label({
					Name = "DamageNum",
					Text = "0",
					Font = Theme.Font,
					TextSize = 14,
					TextColor3 = Color3.new(1, 1, 1),
					AnchorPoint = Vector2.new(0, 0.5),
					Position = UDim2.new(0, CIRCLE_SIZE + 6, 0.5, 0),
					Size = UDim2.fromOffset(NUM_LABEL_W, ROW_H),
					TextXAlignment = Enum.TextXAlignment.Right,
					TextYAlignment = Enum.TextYAlignment.Center,
					Ref = function(inst) bag.numLabel = inst end,
				}),

				-- Bar track (dark bg)
				e("Frame", {
					Name = "BarTrack",
					AnchorPoint = Vector2.new(0, 0.5),
					Position = UDim2.new(0, CIRCLE_SIZE + 6 + NUM_LABEL_W + 6, 0.5, 0),
					Size = UDim2.new(1, -(CIRCLE_SIZE + 6 + NUM_LABEL_W + 6 + 2), 0, BAR_H),
					BackgroundColor3 = Color3.fromRGB(18, 22, 30),
					BorderSizePixel = 0,
					Corner = UDim.new(1, 0),
					Children = {
						-- Filled portion
						e("Frame", {
							Name = "BarFill",
							Size = UDim2.fromScale(1, 1),
							BackgroundColor3 = TAB_DEFS[1].color,
							BorderSizePixel = 0,
							Corner = UDim.new(1, 0),
							Ref = function(inst) bag.barFill = inst end,
						}),
					},
				}),
			},
		})

		rowFrames[i] = row
	end

	refs.rowBags   = rowBags

	-- Tab buttons
	local tabButtons = {}
	refs.tabButtons = {}
	for ti, tabDef in ipairs(TAB_DEFS) do
		local tabBag = {}
		refs.tabButtons[ti] = tabBag

		local btn = e("TextButton", {
			Name = "Tab" .. ti,
			Size = UDim2.new(1/3, -4, 1, 0),
			BackgroundColor3 = TAB_INACTIVE_BG,
			BorderSizePixel = 0,
			Text = "",
			AutoButtonColor = false,
			Corner = UDim.new(0, 4),
			Stroke = {
				Color = TAB_INACTIVE_STROKE,
				Thickness = 1,
				Transparency = 0,
			},
			Ref = function(inst)
				tabBag.btn    = inst
				tabBag.stroke = inst:FindFirstChildOfClass("UIStroke")
			end,
			Events = {
				Activated = function()
					self:SetTab(ti)
				end,
			},
			Children = {
				e("Frame", {
					BackgroundTransparency = 1,
					Size = UDim2.fromScale(1, 1),
					Layout = {
						Type = "UIListLayout",
						FillDirection = Enum.FillDirection.Vertical,
						HorizontalAlignment = Enum.HorizontalAlignment.Center,
						VerticalAlignment = Enum.VerticalAlignment.Center,
						Padding = UDim.new(0, 1),
					},
					Children = {
						Primitives.Label({
							Text = tabDef.icon,
							Font = Theme.Font,
							TextSize = 16,
							TextColor3 = Theme.Colors.Text,
							Size = UDim2.new(1, 0, 0, 18),
							TextXAlignment = Enum.TextXAlignment.Center,
							LayoutOrder = 1,
							Ref = function(inst) tabBag.iconLabel = inst end,
						}),
						Primitives.Label({
							Text = tabDef.short,
							Font = Theme.FontRegular,
							TextSize = 10,
							TextColor3 = Theme.Colors.TextMuted,
							Size = UDim2.new(1, 0, 0, 12),
							TextXAlignment = Enum.TextXAlignment.Center,
							LayoutOrder = 2,
							Ref = function(inst) tabBag.shortLabel = inst end,
						}),
					},
				}),
			},
		})

		table.insert(tabButtons, btn)
	end

	-- Main panel frame (everything sits inside this)
	local panel = Primitives.Panel({
		Name = "CombatStatsPanel",
		Size = UDim2.fromOffset(PANEL_W, panelH(MAX_ROWS)),
		BackgroundColor3 = Color3.fromRGB(20, 24, 34),
		BackgroundTransparency = 0.08,
		Padding = {
			PaddingLeft  = UDim.new(0, PADDING_H),
			PaddingRight = UDim.new(0, PADDING_H),
			PaddingTop   = UDim.new(0, PADDING_V),
			PaddingBottom = UDim.new(0, PADDING_V),
		},
		Stroke = {
			Color = Theme.Colors.PanelStroke,
			Thickness = 1,
			Transparency = 0.25,
		},
		Layout = {
			Type = "UIListLayout",
			FillDirection = Enum.FillDirection.Vertical,
			SortOrder = Enum.SortOrder.LayoutOrder,
			HorizontalAlignment = Enum.HorizontalAlignment.Left,
			Padding = UDim.new(0, PADDING_V),
		},
		Children = {
			-- Header row (avatar circle + HP + name)
			e("Frame", {
				Name = "Header",
				Size = UDim2.new(1, 0, 0, HEADER_H),
				BackgroundTransparency = 1,
				LayoutOrder = 1,
				Children = {
					-- Player avatar circle (color or thumbnail)
					e("Frame", {
						Name = "PlayerCircle",
						Size = UDim2.fromOffset(32, 32),
						AnchorPoint = Vector2.new(0, 0.5),
						Position = UDim2.new(0, 0, 0.5, 0),
						BackgroundColor3 = Theme.Colors.Accent,
						BorderSizePixel = 0,
						Corner = UDim.new(1, 0),
						Ref = function(inst) refs.playerCircle = inst end,
						Children = {
							-- Image label for rbxthumb (hidden until userId available)
							e("ImageLabel", {
								Name = "Avatar",
								Size = UDim2.fromScale(1, 1),
								BackgroundTransparency = 1,
								Image = "",
								ScaleType = Enum.ScaleType.Fit,
								Corner = UDim.new(1, 0),
								Ref = function(inst) refs.playerAvatar = inst end,
							}),
						},
					}),

					-- HP number
					Primitives.Label({
						Name = "HPLabel",
						Text = "—",
						Font = Theme.Font,
						TextSize = 20,
						TextColor3 = Color3.new(1, 1, 1),
						AnchorPoint = Vector2.new(0, 0.5),
						Position = UDim2.new(0, 40, 0.5, 0),
						Size = UDim2.fromOffset(46, HEADER_H),
						TextXAlignment = Enum.TextXAlignment.Left,
						Ref = function(inst) refs.hpLabel = inst end,
					}),

					-- Separator "/"
					Primitives.Label({
						Name = "Slash",
						Text = "/",
						Font = Theme.FontRegular,
						TextSize = 14,
						TextColor3 = Theme.Colors.TextMuted,
						AnchorPoint = Vector2.new(0, 0.5),
						Position = UDim2.new(0, 86, 0.5, 0),
						Size = UDim2.fromOffset(10, HEADER_H),
						TextXAlignment = Enum.TextXAlignment.Center,
					}),

					-- Player name
					Primitives.Label({
						Name = "NameLabel",
						Text = "—",
						Font = Theme.FontRegular,
						TextSize = 13,
						TextColor3 = Theme.Colors.TextMuted,
						AnchorPoint = Vector2.new(0, 0.5),
						Position = UDim2.new(0, 98, 0.5, 0),
						Size = UDim2.new(1, -98, 1, 0),
						TextXAlignment = Enum.TextXAlignment.Left,
						TextTruncate = Enum.TextTruncate.AtEnd,
						Ref = function(inst) refs.nameLabel = inst end,
					}),
				},
			}),

			-- Active tab label
			Primitives.Label({
				Name = "TabLabel",
				Text = TAB_DEFS[1].label,
				Font = Theme.FontRegular,
				TextSize = 12,
				TextColor3 = Theme.Colors.TextMuted,
				Size = UDim2.new(1, 0, 0, TAB_LABEL_H),
				TextXAlignment = Enum.TextXAlignment.Left,
				LayoutOrder = 2,
				Ref = function(inst) refs.tabLabel = inst end,
			}),

			-- Top divider
			e("Frame", {
				Name = "DividerTop",
				Size = UDim2.new(1, 0, 0, 1),
				BackgroundColor3 = Theme.Colors.PanelStroke,
				BackgroundTransparency = 0.5,
				BorderSizePixel = 0,
				LayoutOrder = 3,
			}),

			-- Unit rows container
			e("Frame", {
				Name = "RowsContainer",
				Size = UDim2.new(1, 0, 0, MAX_ROWS * ROW_H + math.max(0, MAX_ROWS - 1) * 2),
				BackgroundTransparency = 1,
				LayoutOrder = 4,
				Layout = {
					Type = "UIListLayout",
					FillDirection = Enum.FillDirection.Vertical,
					SortOrder = Enum.SortOrder.LayoutOrder,
					HorizontalAlignment = Enum.HorizontalAlignment.Left,
					Padding = UDim.new(0, 2),
				},
				Children = rowFrames,
				Ref = function(inst) refs.rowsContainer = inst end,
			}),

			-- Bottom divider
			e("Frame", {
				Name = "DividerBottom",
				Size = UDim2.new(1, 0, 0, 1),
				BackgroundColor3 = Theme.Colors.PanelStroke,
				BackgroundTransparency = 0.5,
				BorderSizePixel = 0,
				LayoutOrder = 5,
			}),

			-- Tab bar
			e("Frame", {
				Name = "TabBar",
				Size = UDim2.new(1, 0, 0, TAB_BAR_H),
				BackgroundTransparency = 1,
				LayoutOrder = 6,
				Layout = {
					Type = "UIListLayout",
					FillDirection = Enum.FillDirection.Horizontal,
					SortOrder = Enum.SortOrder.LayoutOrder,
					VerticalAlignment = Enum.VerticalAlignment.Center,
					Padding = UDim.new(0, 4),
				},
				Children = tabButtons,
			}),
		},
	})

	-- Root ScreenGui: hidden by default, right-anchored
	-- Panel is positioned inside the ScreenGui using scale + offset so it
	-- sits just left of the leaderboard rail (~220px from the right edge).
	panel.AnchorPoint = Vector2.new(1, 0.5)
	panel.Position    = UDim2.new(1, -240, 0.5, 0)
	refs.panel        = panel

	return e("ScreenGui", {
		Name = "CombatStats",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		Enabled = false,
		Ref = function(inst) refs.root = inst end,
		Children = { panel },
	})
end

---------------------------------------------------------------------------
-- Internal: apply active-tab highlight to tab buttons
---------------------------------------------------------------------------

function CombatStats:_applyTabHighlight(activeIndex)
	local refs = self.refs
	if not refs.tabButtons then return end
	for i, bag in ipairs(refs.tabButtons) do
		if bag.btn then
			bag.btn.BackgroundColor3 = (i == activeIndex)
				and TAB_ACTIVE_BG
				or  TAB_INACTIVE_BG
		end
		if bag.stroke then
			bag.stroke.Color = (i == activeIndex)
				and TAB_ACTIVE_STROKE
				or  TAB_INACTIVE_STROKE
			bag.stroke.Thickness = (i == activeIndex) and 1.5 or 1
		end
		if bag.iconLabel then
			bag.iconLabel.TextColor3 = (i == activeIndex)
				and Theme.Colors.Accent
				or  Theme.Colors.Text
		end
		if bag.shortLabel then
			bag.shortLabel.TextColor3 = (i == activeIndex)
				and Theme.Colors.Accent
				or  Theme.Colors.TextMuted
		end
	end
end

---------------------------------------------------------------------------
-- Internal: render rows for the given tab
---------------------------------------------------------------------------

function CombatStats:_renderRows(tabIndex)
	local refs    = self.refs
	local units   = self.state.units or {}
	local tabDef  = TAB_DEFS[tabIndex]
	if not tabDef then return end

	-- Build a sorted list of { unit, value } entries (desc)
	local sorted = {}
	for _, unit in ipairs(units) do
		table.insert(sorted, {
			unit  = unit,
			value = unit[tabDef.key] or 0,
		})
	end
	table.sort(sorted, function(a, b) return a.value > b.value end)

	-- Find max value so the top scorer fills 100% of the bar
	local maxValue = 0
	for _, entry in ipairs(sorted) do
		if entry.value > maxValue then maxValue = entry.value end
	end
	if maxValue <= 0 then maxValue = 1 end

	local barColor = tabDef.color
	local rowBags  = refs.rowBags

	for i = 1, MAX_ROWS do
		local bag   = rowBags[i]
		local entry = sorted[i]

		if bag and entry then
			local unit   = entry.unit
			local val    = entry.value
			local frac   = val / maxValue
			local chId   = unit.championId or ""
			local color  = champColor(chId)
			local letter = champLetter(chId)

			-- Update circle color + letter
			if bag.circle then
				bag.circle.BackgroundColor3 = color
			end
			if bag.letter then
				bag.letter.Text = letter
			end

			-- Number
			if bag.numLabel then
				bag.numLabel.Text = fmtNumber(val)
			end

			-- Bar fill proportion + color
			if bag.barFill then
				bag.barFill.Size = UDim2.fromScale(frac, 1)
				bag.barFill.BackgroundColor3 = barColor
			end

			-- Show row
			if bag.frame then
				bag.frame.Visible = true
			end
		elseif bag and bag.frame then
			bag.frame.Visible = false
		end
	end

	-- Update the tab label text
	if refs.tabLabel then
		refs.tabLabel.Text = tabDef.label
	end
end

---------------------------------------------------------------------------
-- Public API
---------------------------------------------------------------------------

function CombatStats:SetTab(tabIndex)
	self.state._activeTab = tabIndex
	self:_applyTabHighlight(tabIndex)
	self:_renderRows(tabIndex)
end

function CombatStats:Show(payload)
	if not self._mounted then return end
	local refs = self.refs

	-- Merge payload into state
	self.state.playerName   = payload.playerName   or "—"
	self.state.playerHealth = payload.playerHealth or 0
	self.state.userId       = payload.userId
	self.state.units        = payload.units        or {}
	self.state.playerColor  = payload.playerColor

	-- Header: avatar circle color
	local circleColor = payload.playerColor or Theme.Colors.Accent
	if refs.playerCircle then
		refs.playerCircle.BackgroundColor3 = circleColor
	end

	-- Avatar thumbnail (rbxthumb URL) if userId is provided
	if refs.playerAvatar then
		if payload.userId and payload.userId > 0 then
			refs.playerAvatar.Image = string.format(
				"rbxthumb://type=AvatarHeadShot&id=%d&w=60&h=60",
				payload.userId
			)
			refs.playerAvatar.Visible = true
		else
			refs.playerAvatar.Image = ""
			refs.playerAvatar.Visible = false
		end
	end

	-- HP
	if refs.hpLabel then
		refs.hpLabel.Text = tostring(math.floor(payload.playerHealth or 0))
	end

	-- Name
	if refs.nameLabel then
		refs.nameLabel.Text = payload.playerName or "—"
	end

	-- Default to tab 1 (damage)
	self:SetTab(1)

	-- Make visible
	if refs.root then
		refs.root.Enabled = true
	end
end

function CombatStats:Hide()
	local refs = self.refs
	if refs.root then
		refs.root.Enabled = false
	end
end

---------------------------------------------------------------------------
-- Component lifecycle
---------------------------------------------------------------------------

function CombatStats:OnMount()
	-- Pre-highlight tab 1 visually so first Show() looks correct
	self:_applyTabHighlight(1)
end

function CombatStats:OnUpdate(state)
	-- Allow external callers to push individual fields via :Update({...})
	-- without going through :Show(). We reconcile whatever changed.
	local refs = self.refs

	if state.playerName ~= nil and refs.nameLabel then
		refs.nameLabel.Text = state.playerName
	end
	if state.playerHealth ~= nil and refs.hpLabel then
		refs.hpLabel.Text = tostring(math.floor(state.playerHealth))
	end
	if state.playerColor ~= nil and refs.playerCircle then
		refs.playerCircle.BackgroundColor3 = state.playerColor
	end
	if state.units ~= nil then
		local activeTab = state._activeTab or self.state._activeTab or 1
		self:_renderRows(activeTab)
	end
end

return CombatStats
