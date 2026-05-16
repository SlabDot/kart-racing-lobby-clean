--[[
	Portrait strip across the top edge.

	State shape consumed by :Update:
	  {
	    snapshot = { [slot] = { name, userId, level, health, eliminated } },
	    selfSlot = number,    -- highlight which portrait is "you"
	  }

	Renders one portrait per occupied slot, sorted by HP desc. Each portrait
	shows: avatar circle (with thumbnail when userId is known), level pill,
	tiny HP bar underneath.

	Server source: RoundManager.BroadcastLeaderboard fires LeaderboardChanged
	after every phase transition and on PlayerAdded/Removing.
--]]

local Players = game:GetService("Players")

local Framework  = script.Parent.Parent:WaitForChild("Framework")
local e          = require(Framework:WaitForChild("Create"))
local Component  = require(Framework:WaitForChild("Component"))
local Primitives = require(Framework:WaitForChild("Primitives"))
local Theme      = require(Framework:WaitForChild("Theme"))

local MAX_SLOTS  = 8
local CELL_W     = 64
local CELL_H     = 64
local AVATAR_PX  = 36

local Leaderboard = Component.extend("Leaderboard")
Component.bindNew(Leaderboard)

local function thumbUrl(userId)
	if not userId then return "" end
	-- AvatarHeadShot returns a CDN URL on the server; on the client we use
	-- rbxthumb so the client image service caches it.
	return ("rbxthumb://type=AvatarHeadShot&id=%d&w=48&h=48"):format(userId)
end

local function hpColor(hp)
	hp = math.clamp(hp or 0, 0, 100)
	if hp >= 60 then return Color3.fromRGB(120, 220, 130) end
	if hp >= 30 then return Color3.fromRGB(240, 200, 110) end
	return Color3.fromRGB(230, 90, 90)
end

local function buildCell(self, index)
	local cellRefs = {}
	self.refs.cells[index] = cellRefs

	local cell = e("Frame", {
		Size = UDim2.fromOffset(CELL_W, CELL_H),
		BackgroundTransparency = 1,
		LayoutOrder = index,
		Visible = false,
		Ref = function(i) cellRefs.frame = i end,
		Children = {
			-- Avatar
			e("ImageLabel", {
				AnchorPoint = Vector2.new(0.5, 0),
				Position = UDim2.new(0.5, 0, 0, 2),
				Size = UDim2.fromOffset(AVATAR_PX, AVATAR_PX),
				BackgroundColor3 = Theme.Colors.Panel,
				BorderSizePixel = 0,
				Image = "",
				ScaleType = Enum.ScaleType.Crop,
				Corner = UDim.new(1, 0),
				Stroke = {
					Color = Theme.Colors.PanelStroke,
					Thickness = 1.5,
					Transparency = 0.2,
				},
				Ref = function(i)
					cellRefs.avatar = i
					cellRefs.avatarStroke = i:FindFirstChildOfClass("UIStroke")
				end,
			}),
			-- Level pill at bottom-right of avatar
			Primitives.Panel({
				AnchorPoint = Vector2.new(1, 1),
				Position = UDim2.new(0.5 + (AVATAR_PX / 2) / CELL_W, 0, 0, AVATAR_PX + 2),
				Size = UDim2.fromOffset(18, 14),
				BackgroundColor3 = Color3.fromRGB(20, 24, 32),
				Stroke = {
					Color = Theme.Colors.Accent,
					Thickness = 1,
					Transparency = 0.3,
				},
				Children = {
					Primitives.Label({
						Text = "1",
						Font = Theme.Font,
						TextSize = 10,
						TextColor3 = Theme.Colors.Accent,
						Size = UDim2.fromScale(1, 1),
						TextXAlignment = Enum.TextXAlignment.Center,
						Ref = function(i) cellRefs.level = i end,
					}),
				},
			}),
			-- HP bar under avatar
			e("Frame", {
				AnchorPoint = Vector2.new(0.5, 0),
				Position = UDim2.new(0.5, 0, 0, AVATAR_PX + 6),
				Size = UDim2.fromOffset(CELL_W - 16, 5),
				BackgroundColor3 = Color3.fromRGB(40, 46, 60),
				BorderSizePixel = 0,
				Corner = UDim.new(1, 0),
				Children = {
					e("Frame", {
						Size = UDim2.new(1, 0, 1, 0),
						BackgroundColor3 = Theme.Colors.Health,
						BorderSizePixel = 0,
						Corner = UDim.new(1, 0),
						Ref = function(i) cellRefs.hpFill = i end,
					}),
				},
			}),
			-- HP number
			Primitives.Label({
				AnchorPoint = Vector2.new(0.5, 0),
				Position = UDim2.new(0.5, 0, 0, AVATAR_PX + 12),
				Size = UDim2.fromOffset(CELL_W, 12),
				Font = Theme.Font,
				TextSize = 11,
				Text = "100",
				TextXAlignment = Enum.TextXAlignment.Center,
				Ref = function(i) cellRefs.hpText = i end,
			}),
		},
	})
	return cell
end

function Leaderboard:Render()
	self.refs.cells = {}
	local cells = {}
	for i = 1, MAX_SLOTS do
		table.insert(cells, buildCell(self, i))
	end

	return e("ScreenGui", {
		Name = "Leaderboard",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		Children = {
			-- TFT-style: vertical rail of portraits anchored to the right edge,
			-- vertically centered. Each cell stays at CELL_W × CELL_H from the
			-- old horizontal layout so the portrait visuals are unchanged.
			e("Frame", {
				Name = "PortraitRail",
				AnchorPoint = Vector2.new(1, 0.5),
				Position = UDim2.new(1, -8, 0.5, 0),
				Size = UDim2.fromOffset(CELL_W + 8, CELL_H * MAX_SLOTS + 6 * (MAX_SLOTS - 1)),
				BackgroundTransparency = 1,
				Layout = {
					Type = "UIListLayout",
					FillDirection = Enum.FillDirection.Vertical,
					SortOrder = Enum.SortOrder.LayoutOrder,
					HorizontalAlignment = Enum.HorizontalAlignment.Center,
					VerticalAlignment = Enum.VerticalAlignment.Center,
					Padding = UDim.new(0, 6),
				},
				Children = cells,
			}),
		},
	})
end

local function sortedEntries(snapshot)
	local entries = {}
	for slot, info in pairs(snapshot or {}) do
		entries[#entries + 1] = {
			slot = slot,
			name = info.name,
			userId = info.userId,
			level = info.level or 1,
			health = info.health or 0,
			eliminated = info.eliminated,
		}
	end
	-- Living first (sorted by HP desc), eliminated last.
	table.sort(entries, function(a, b)
		if a.eliminated ~= b.eliminated then return not a.eliminated end
		if a.health ~= b.health then return a.health > b.health end
		return a.slot < b.slot
	end)
	return entries
end

function Leaderboard:OnUpdate(state)
	local entries = sortedEntries(state.snapshot)
	local selfSlot = state.selfSlot or self.state.selfSlot

	for i = 1, MAX_SLOTS do
		local cell = self.refs.cells[i]
		local entry = entries[i]
		if entry then
			cell.frame.Visible = true
			cell.avatar.Image = thumbUrl(entry.userId)
			cell.avatar.ImageTransparency = entry.eliminated and 0.6 or 0
			cell.avatarStroke.Color = (entry.slot == selfSlot)
				and Theme.Colors.Accent
				or Theme.Colors.PanelStroke
			cell.avatarStroke.Thickness = (entry.slot == selfSlot) and 2 or 1.5

			cell.level.Text = tostring(entry.level)
			cell.hpFill.Size = UDim2.new(math.clamp(entry.health / 100, 0, 1), 0, 1, 0)
			cell.hpFill.BackgroundColor3 = hpColor(entry.health)
			cell.hpText.Text = entry.eliminated and "—" or tostring(entry.health)
			cell.hpText.TextColor3 = entry.eliminated
				and Theme.Colors.TextMuted
				or Theme.Colors.Text
		else
			cell.frame.Visible = false
		end
	end
end

return Leaderboard
