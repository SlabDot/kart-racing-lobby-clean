--[[
	Active traits / synergies rail (left side).

	State shape consumed by :Update:
	  { board = { [hexKey] = { championId, ... } | false } }

	Counts unique champion ids on the board (TFT rule: star level and duplicate
	copies don't double-count toward a trait). Rows that haven't reached the
	first breakpoint render dimmed with "N/threshold". Active rows are colored
	by tier (bronze → silver → gold → chromatic).

	Sort: tier desc → count desc → name.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Framework  = script.Parent.Parent:WaitForChild("Framework")
local e          = require(Framework:WaitForChild("Create"))
local Component  = require(Framework:WaitForChild("Component"))
local Primitives = require(Framework:WaitForChild("Primitives"))
local Theme      = require(Framework:WaitForChild("Theme"))

local Champions = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Champions"))
local Traits    = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Traits"))

local MAX_ROWS = 10

local TraitsScreen = Component.extend("Traits")
Component.bindNew(TraitsScreen)

-- Hover handler set by the client. Called as fn(traitName, count, anchorY) on
-- enter, fn(nil) on leave. Kept optional so the screen still works if unwired.
function TraitsScreen:SetHoverHandler(fn)
	self._onHover = fn
end

local function buildRow(self, index)
	local rowRefs = {}
	self.refs.rows[index] = rowRefs

	local row = Primitives.Panel({
		Size = UDim2.new(1, 0, 0, 28),
		LayoutOrder = index,
		Visible = false,
		BackgroundColor3 = Color3.fromRGB(28, 34, 46),
		Stroke = {
			Color = Theme.Colors.PanelStroke,
			Thickness = 1,
			Transparency = 0.5,
		},
		Padding = {
			PaddingLeft = UDim.new(0, 8),
			PaddingRight = UDim.new(0, 8),
		},
		Layout = {
			Type = "UIListLayout",
			FillDirection = Enum.FillDirection.Horizontal,
			SortOrder = Enum.SortOrder.LayoutOrder,
			VerticalAlignment = Enum.VerticalAlignment.Center,
			Padding = UDim.new(0, 6),
		},
		Ref = function(i)
			rowRefs.frame = i
			i.MouseEnter:Connect(function()
				if self._onHover and rowRefs.traitName then
					local absPos = i.AbsolutePosition
					local absSize = i.AbsoluteSize
					self._onHover(rowRefs.traitName, rowRefs.traitCount, absPos.Y + absSize.Y / 2)
				end
			end)
			i.MouseLeave:Connect(function()
				if self._onHover then self._onHover(nil) end
			end)
		end,
		Children = {
			-- Tier badge: a small chip whose fill = tier color (silver/gold etc.)
			e("Frame", {
				Size = UDim2.fromOffset(8, 18),
				BackgroundColor3 = Theme.Colors.Accent,
				BorderSizePixel = 0,
				LayoutOrder = 1,
				Corner = UDim.new(0, 2),
				Ref = function(i) rowRefs.tierBadge = i end,
			}),
			Primitives.Label({
				Text = "",
				Font = Theme.Font,
				TextSize = 14,
				Size = UDim2.new(1, -60, 1, 0),
				LayoutOrder = 2,
				Ref = function(i) rowRefs.name = i end,
			}),
			Primitives.Label({
				Text = "",
				Font = Theme.Font,
				TextSize = 13,
				TextColor3 = Theme.Colors.Accent,
				TextXAlignment = Enum.TextXAlignment.Right,
				Size = UDim2.fromOffset(38, 18),
				LayoutOrder = 3,
				Ref = function(i) rowRefs.count = i end,
			}),
		},
	})
	return row
end

function TraitsScreen:Render()
	self.refs.rows = {}
	local rows = {}
	for i = 1, MAX_ROWS do
		table.insert(rows, buildRow(self, i))
	end

	return e("ScreenGui", {
		Name = "Traits",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		Children = {
			Primitives.Panel({
				Name = "TraitsRail",
				AnchorPoint = Vector2.new(0, 0.5),
				-- Sits immediately to the right of the InventoryPanel
				-- (inventory: x=12, width ≈ 56, gap 8 → ~76).
				Position = UDim2.new(0, 80, 0.5, 0),
				Size = UDim2.fromOffset(190, 360),
				Padding = {
					PaddingTop = UDim.new(0, 28),
					PaddingBottom = UDim.new(0, 10),
					PaddingLeft = UDim.new(0, 8),
					PaddingRight = UDim.new(0, 8),
				},
				Layout = {
					Type = "UIListLayout",
					FillDirection = Enum.FillDirection.Vertical,
					SortOrder = Enum.SortOrder.LayoutOrder,
					Padding = UDim.new(0, 6),
				},
				Children = {
					Primitives.Label({
						Text = "TRAITS",
						Font = Theme.Font,
						TextSize = 13,
						TextColor3 = Theme.Colors.TextMuted,
						TextXAlignment = Enum.TextXAlignment.Center,
						Size = UDim2.new(1, 0, 0, 16),
						Position = UDim2.fromOffset(0, 8),
						LayoutOrder = 0,
					}),
					table.unpack(rows),
				},
			}),
		},
	})
end

local function tallyTraits(board)
	local counts = {}
	if type(board) ~= "table" then return counts end
	local seen = {}
	for _, slot in pairs(board) do
		if type(slot) == "table" and slot.championId and not seen[slot.championId] then
			seen[slot.championId] = true
			local champ = Champions.Get(slot.championId)
			if champ and champ.traits then
				for _, t in ipairs(champ.traits) do
					counts[t] = (counts[t] or 0) + 1
				end
			end
		end
	end
	return counts
end

local function buildEntries(counts)
	local entries = {}
	for name, count in pairs(counts) do
		local tier, nextThreshold = Traits.TierFor(name, count)
		table.insert(entries, {
			name = name,
			count = count,
			tier = tier,
			nextThreshold = nextThreshold,
		})
	end
	table.sort(entries, function(a, b)
		if a.tier ~= b.tier then return a.tier > b.tier end
		if a.count ~= b.count then return a.count > b.count end
		return a.name < b.name
	end)
	return entries
end

function TraitsScreen:OnUpdate(state)
	local entries = buildEntries(tallyTraits(state.board))

	for i = 1, MAX_ROWS do
		local row = self.refs.rows[i]
		local entry = entries[i]
		if entry then
			local tierColor = Traits.TierColors[entry.tier] or Theme.Colors.Accent
			local def = Traits.Get(entry.name)
			local nameColor = (entry.tier > 0 and def) and def.color or Theme.Colors.TextMuted

			row.frame.Visible = true
			row.traitName = entry.name
			row.traitCount = entry.count
			row.tierBadge.BackgroundColor3 = tierColor
			row.name.Text = entry.name
			row.name.TextColor3 = nameColor

			if entry.tier > 0 then
				row.count.Text = tostring(entry.count)
				row.count.TextColor3 = tierColor
			else
				row.count.Text = string.format("%d/%d", entry.count, entry.nextThreshold or entry.count)
				row.count.TextColor3 = Theme.Colors.TextMuted
			end
		else
			row.frame.Visible = false
		end
	end
end

return TraitsScreen
