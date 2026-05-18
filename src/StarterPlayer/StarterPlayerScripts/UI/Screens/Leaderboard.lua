--[[
	Leaderboard — vertical right-rail, HP-sorted, TFT-style.

	Each row: [name] [hp] [avatar circle]
	Local player row is larger and highlighted at their true rank position.
	Eliminated players are dimmed with a red X over their avatar.

	State:
	  { snapshot = { [slot] = { name, userId, health, eliminated } }, selfSlot }
--]]

local Players = game:GetService("Players")

local Framework  = script.Parent.Parent:WaitForChild("Framework")
local e          = require(Framework:WaitForChild("Create"))
local Component  = require(Framework:WaitForChild("Component"))
local Primitives = require(Framework:WaitForChild("Primitives"))
local Theme      = require(Framework:WaitForChild("Theme"))

local MAX_SLOTS = 8

-- Compact row (other players)
local ROW_W      = 200
local ROW_H      = 38
local AVATAR_SM  = 30

-- Hero row (local player)
local HERO_W     = 220
local HERO_H     = 56
local AVATAR_LG  = 46

local ROW_GAP    = 3

local Leaderboard = Component.extend("Leaderboard")
Component.bindNew(Leaderboard)

Leaderboard.Transitions = { enter = "Fade", exit = "Fade" }

function Leaderboard:SetRowClickHandler(fn)
	self._onRowClick = fn
end

local function thumbUrl(userId)
	if not userId then return "" end
	return ("rbxthumb://type=AvatarHeadShot&id=%d&w=48&h=48"):format(userId)
end

local function hpColor(hp)
	hp = math.clamp(hp or 0, 0, 100)
	if hp >= 60 then return Color3.fromRGB(90, 210, 110)  end
	if hp >= 30 then return Color3.fromRGB(235, 185, 60)  end
	return Color3.fromRGB(220, 65, 65)
end

-- Build one row. isSelf = whether this is the local player's hero row.
local function buildRow(self, index, isSelf)
	local r = {}
	local refs = isSelf and self.refs.hero or self.refs.rows
	refs[index] = r

	local W  = isSelf and HERO_W  or ROW_W
	local H  = isSelf and HERO_H  or ROW_H
	local AV = isSelf and AVATAR_LG or AVATAR_SM

	local nameSize  = isSelf and 15 or 13
	local hpNumSize = isSelf and 22 or 14

	local row = e("TextButton", {
		Size            = UDim2.fromOffset(W, H),
		BackgroundColor3 = isSelf
			and Color3.fromRGB(28, 32, 22)
			or  Color3.fromRGB(16, 20, 28),
		BackgroundTransparency = 0.08,
		BorderSizePixel = 0,
		LayoutOrder     = index,
		Visible         = false,
		Text            = "",
		AutoButtonColor = false,
		Corner          = UDim.new(0, isSelf and 8 or 5),
		Stroke = isSelf and {
			Color       = Theme.Colors.Accent,
			Thickness   = 1.5,
			Transparency = 0.35,
		} or {
			Color       = Color3.fromRGB(60, 72, 95),
			Thickness   = 1,
			Transparency = 0.5,
		},
		Ref = function(i)
			r.frame = i
			i.Activated:Connect(function()
				if r.slot and self._onRowClick then
					self._onRowClick(r.slot)
				end
			end)
			i.MouseEnter:Connect(function()
				i.BackgroundTransparency = 0.0
			end)
			i.MouseLeave:Connect(function()
				i.BackgroundTransparency = 0.08
			end)
		end,
		Children = {
			-- Left gold accent bar (self only)
			isSelf and e("Frame", {
				Size             = UDim2.new(0, 3, 1, -10),
				Position         = UDim2.new(0, 0, 0.5, 0),
				AnchorPoint      = Vector2.new(0, 0.5),
				BackgroundColor3 = Theme.Colors.Accent,
				BorderSizePixel  = 0,
				Corner           = UDim.new(1, 0),
			}) or nil,

			-- Name label
			Primitives.Label({
				Name            = "Name",
				Position        = UDim2.new(0, isSelf and 10 or 8, 0, 0),
				Size            = UDim2.new(1, -(AV + 36), 0.5, 0),
				Font            = Theme.Font,
				TextSize        = nameSize,
				TextColor3      = isSelf and Theme.Colors.Accent or Theme.Colors.Text,
				TextXAlignment  = Enum.TextXAlignment.Left,
				TextTruncate    = Enum.TextTruncate.AtEnd,
				Ref             = function(i) r.nameLabel = i end,
			}),

			-- HP number
			Primitives.Label({
				Name            = "HpNum",
				Position        = UDim2.new(0, isSelf and 10 or 8, 0.5, 0),
				Size            = UDim2.new(1, -(AV + 36), 0.5, 0),
				Font            = Theme.Font,
				TextSize        = hpNumSize,
				TextColor3      = Theme.Colors.Text,
				TextXAlignment  = Enum.TextXAlignment.Left,
				Ref             = function(i) r.hpNum = i end,
			}),

			-- HP bar (thin strip along bottom edge)
			e("Frame", {
				Name             = "HpTrack",
				AnchorPoint      = Vector2.new(0, 1),
				Position         = UDim2.new(0, isSelf and 10 or 8, 1, -6),
				Size             = UDim2.new(1, -(AV + 20), 0, 3),
				BackgroundColor3 = Color3.fromRGB(35, 42, 55),
				BorderSizePixel  = 0,
				Corner           = UDim.new(1, 0),
				Children = {
					e("Frame", {
						Size             = UDim2.new(1, 0, 1, 0),
						BackgroundColor3 = Color3.fromRGB(90, 210, 110),
						BorderSizePixel  = 0,
						Corner           = UDim.new(1, 0),
						Ref              = function(i) r.hpFill = i end,
					}),
				},
			}),

			-- Avatar circle
			e("ImageLabel", {
				Name            = "Avatar",
				AnchorPoint     = Vector2.new(1, 0.5),
				Position        = UDim2.new(1, -8, 0.5, 0),
				Size            = UDim2.fromOffset(AV, AV),
				BackgroundColor3 = Color3.fromRGB(35, 42, 55),
				BorderSizePixel = 0,
				Image           = "",
				ScaleType       = Enum.ScaleType.Crop,
				Corner          = UDim.new(1, 0),
				Stroke = {
					Color       = isSelf and Theme.Colors.Accent or Color3.fromRGB(70, 88, 120),
					Thickness   = isSelf and 2 or 1.5,
					Transparency = 0.2,
				},
				Ref = function(i)
					r.avatar = i
					r.avatarStroke = i:FindFirstChildOfClass("UIStroke")
				end,
				Children = {
					-- Eliminated overlay: dark tint + red X
					e("Frame", {
						Name             = "EliminatedOverlay",
						Size             = UDim2.fromScale(1, 1),
						BackgroundColor3 = Color3.fromRGB(0, 0, 0),
						BackgroundTransparency = 0.45,
						BorderSizePixel  = 0,
						Corner           = UDim.new(1, 0),
						Visible          = false,
						Ref              = function(i) r.elimOverlay = i end,
						Children = {
							e("Frame", {
								AnchorPoint      = Vector2.new(0.5, 0.5),
								Position         = UDim2.fromScale(0.5, 0.5),
								Size             = UDim2.new(0.7, 0, 0, 3),
								BackgroundColor3 = Color3.fromRGB(220, 50, 50),
								BorderSizePixel  = 0,
								Rotation         = 45,
								Corner           = UDim.new(1, 0),
							}),
							e("Frame", {
								AnchorPoint      = Vector2.new(0.5, 0.5),
								Position         = UDim2.fromScale(0.5, 0.5),
								Size             = UDim2.new(0.7, 0, 0, 3),
								BackgroundColor3 = Color3.fromRGB(220, 50, 50),
								BorderSizePixel  = 0,
								Rotation         = -45,
								Corner           = UDim.new(1, 0),
							}),
						},
					}),
				},
			}),
		},
	})

	return row
end

function Leaderboard:Render()
	-- One pool of 8 rows. We tag which one is the hero row dynamically in
	-- OnUpdate by rebuilding slot→row mapping each update.
	self.refs.rows = {}
	local rows = {}
	for i = 1, MAX_SLOTS do
		-- Build all as compact rows; OnUpdate resizes the hero one.
		local r = {}
		self.refs.rows[i] = r

		local row = e("TextButton", {
			Size             = UDim2.fromOffset(ROW_W, ROW_H),
			BackgroundColor3 = Color3.fromRGB(16, 20, 28),
			BackgroundTransparency = 0.08,
			BorderSizePixel  = 0,
			LayoutOrder      = i,
			Visible          = false,
			Text             = "",
			AutoButtonColor  = false,
			Corner           = UDim.new(0, 5),
			Stroke = {
				Color        = Color3.fromRGB(60, 72, 95),
				Thickness    = 1,
				Transparency = 0.5,
			},
			Ref = function(inst)
				r.frame = inst
				inst.Activated:Connect(function()
					if r.slot and self._onRowClick then
						self._onRowClick(r.slot)
					end
				end)
				inst.MouseEnter:Connect(function()
					inst.BackgroundTransparency = 0.0
				end)
				inst.MouseLeave:Connect(function()
					inst.BackgroundTransparency = 0.08
				end)
			end,
			Children = {
				-- Self accent bar (hidden by default)
				e("Frame", {
					Name             = "SelfAccent",
					Size             = UDim2.new(0, 3, 1, -10),
					Position         = UDim2.new(0, 0, 0.5, 0),
					AnchorPoint      = Vector2.new(0, 0.5),
					BackgroundColor3 = Theme.Colors.Accent,
					BorderSizePixel  = 0,
					BackgroundTransparency = 1,
					Corner           = UDim.new(1, 0),
					Ref              = function(inst) r.selfAccent = inst end,
				}),

				Primitives.Label({
					Name           = "NameLabel",
					Position       = UDim2.new(0, 8, 0, 0),
					Size           = UDim2.new(1, -(AVATAR_SM + 36), 0.5, 0),
					Font           = Theme.Font,
					TextSize       = 13,
					TextColor3     = Theme.Colors.Text,
					TextXAlignment = Enum.TextXAlignment.Left,
					TextTruncate   = Enum.TextTruncate.AtEnd,
					Ref            = function(inst) r.nameLabel = inst end,
				}),

				Primitives.Label({
					Name           = "HpNum",
					Position       = UDim2.new(0, 8, 0.5, 0),
					Size           = UDim2.new(1, -(AVATAR_SM + 36), 0.5, 0),
					Font           = Theme.Font,
					TextSize       = 14,
					TextColor3     = Theme.Colors.Text,
					TextXAlignment = Enum.TextXAlignment.Left,
					Ref            = function(inst) r.hpNum = inst end,
				}),

				e("Frame", {
					Name             = "HpTrack",
					AnchorPoint      = Vector2.new(0, 1),
					Position         = UDim2.new(0, 8, 1, -6),
					Size             = UDim2.new(1, -(AVATAR_SM + 20), 0, 3),
					BackgroundColor3 = Color3.fromRGB(35, 42, 55),
					BorderSizePixel  = 0,
					Corner           = UDim.new(1, 0),
					Children = {
						e("Frame", {
							Size             = UDim2.new(1, 0, 1, 0),
							BackgroundColor3 = Color3.fromRGB(90, 210, 110),
							BorderSizePixel  = 0,
							Corner           = UDim.new(1, 0),
							Ref              = function(inst) r.hpFill = inst end,
						}),
					},
				}),

				e("ImageLabel", {
					Name             = "Avatar",
					AnchorPoint      = Vector2.new(1, 0.5),
					Position         = UDim2.new(1, -8, 0.5, 0),
					Size             = UDim2.fromOffset(AVATAR_SM, AVATAR_SM),
					BackgroundColor3 = Color3.fromRGB(35, 42, 55),
					BorderSizePixel  = 0,
					Image            = "",
					ScaleType        = Enum.ScaleType.Crop,
					Corner           = UDim.new(1, 0),
					Stroke = {
						Color        = Color3.fromRGB(70, 88, 120),
						Thickness    = 1.5,
						Transparency = 0.2,
					},
					Ref = function(inst)
						r.avatar = inst
						r.avatarStroke = inst:FindFirstChildOfClass("UIStroke")
					end,
					Children = {
						e("Frame", {
							Name             = "EliminatedOverlay",
							Size             = UDim2.fromScale(1, 1),
							BackgroundColor3 = Color3.fromRGB(0, 0, 0),
							BackgroundTransparency = 0.45,
							BorderSizePixel  = 0,
							Corner           = UDim.new(1, 0),
							Visible          = false,
							Ref              = function(inst) r.elimOverlay = inst end,
							Children = {
								e("Frame", {
									AnchorPoint      = Vector2.new(0.5, 0.5),
									Position         = UDim2.fromScale(0.5, 0.5),
									Size             = UDim2.new(0.7, 0, 0, 3),
									BackgroundColor3 = Color3.fromRGB(220, 50, 50),
									BorderSizePixel  = 0,
									Rotation         = 45,
									Corner           = UDim.new(1, 0),
								}),
								e("Frame", {
									AnchorPoint      = Vector2.new(0.5, 0.5),
									Position         = UDim2.fromScale(0.5, 0.5),
									Size             = UDim2.new(0.7, 0, 0, 3),
									BackgroundColor3 = Color3.fromRGB(220, 50, 50),
									BorderSizePixel  = 0,
									Rotation         = -45,
									Corner           = UDim.new(1, 0),
								}),
							},
						}),
					},
				}),
			},
		})

		table.insert(rows, row)
	end

	return e("ScreenGui", {
		Name            = "Leaderboard",
		ResetOnSpawn    = false,
		IgnoreGuiInset  = true,
		ZIndexBehavior  = Enum.ZIndexBehavior.Sibling,
		Children = {
			e("Frame", {
				Name        = "Rail",
				AnchorPoint = Vector2.new(1, 0.5),
				Position    = UDim2.new(1, -6, 0.5, 0),
				Size        = UDim2.fromOffset(HERO_W + 8, (ROW_H + ROW_GAP) * MAX_SLOTS + (HERO_H - ROW_H)),
				BackgroundTransparency = 1,
				Layout = {
					Type                = "UIListLayout",
					FillDirection       = Enum.FillDirection.Vertical,
					SortOrder           = Enum.SortOrder.LayoutOrder,
					HorizontalAlignment = Enum.HorizontalAlignment.Right,
					Padding             = UDim.new(0, ROW_GAP),
				},
				Children = rows,
			}),
		},
	})
end

local function sortedEntries(snapshot)
	local entries = {}
	for slot, info in pairs(snapshot or {}) do
		entries[#entries + 1] = {
			slot       = slot,
			name       = info.name      or "Player",
			userId     = info.userId,
			health     = info.health    or 0,
			eliminated = info.eliminated,
		}
	end
	-- Living players sorted HP desc, eliminated at bottom.
	table.sort(entries, function(a, b)
		if a.eliminated ~= b.eliminated then return not a.eliminated end
		if a.health ~= b.health then return a.health > b.health end
		return a.slot < b.slot
	end)
	return entries
end

function Leaderboard:OnUpdate(state)
	local entries  = sortedEntries(state.snapshot)
	local selfSlot = state.selfSlot or self.state.selfSlot

	for i = 1, MAX_SLOTS do
		local row   = self.refs.rows[i]
		local entry = entries[i]
		if not row or not row.frame then continue end

		if not entry then
			row.frame.Visible = false
			continue
		end

		local isSelf = (entry.slot == selfSlot)
		local isElim = entry.eliminated == true

		row.slot = entry.slot
		row.frame.Visible = true

		-- Resize: hero row is taller and wider.
		row.frame.Size = UDim2.fromOffset(
			isSelf and HERO_W or ROW_W,
			isSelf and HERO_H or ROW_H
		)
		row.frame.BackgroundColor3 = isSelf
			and Color3.fromRGB(28, 34, 20)
			or  Color3.fromRGB(16, 20, 28)

		-- Self accent bar + stroke
		if row.selfAccent then
			row.selfAccent.BackgroundTransparency = isSelf and 0 or 1
		end
		local stroke = row.frame:FindFirstChildOfClass("UIStroke")
		if stroke then
			stroke.Color       = isSelf and Theme.Colors.Accent or Color3.fromRGB(60, 72, 95)
			stroke.Thickness   = isSelf and 1.5 or 1
			stroke.Transparency = isSelf and 0.3 or 0.5
		end

		-- Name
		if row.nameLabel then
			row.nameLabel.Text       = entry.name
			row.nameLabel.TextSize   = isSelf and 15 or 13
			row.nameLabel.TextColor3 = isElim and Theme.Colors.TextMuted
				or (isSelf and Theme.Colors.Accent or Theme.Colors.Text)
		end

		-- HP number
		if row.hpNum then
			local hp = entry.health or 0
			row.hpNum.Text       = isElim and "—" or tostring(hp)
			row.hpNum.TextSize   = isSelf and 22 or 14
			row.hpNum.TextColor3 = isElim and Theme.Colors.TextMuted or hpColor(hp)
		end

		-- HP bar
		if row.hpFill then
			local frac = math.clamp((entry.health or 0) / 100, 0, 1)
			row.hpFill.Size             = UDim2.new(frac, 0, 1, 0)
			row.hpFill.BackgroundColor3 = hpColor(entry.health)
		end

		-- HP track width follows avatar size
		local track = row.frame:FindFirstChild("HpTrack")
		if track then
			local av = isSelf and AVATAR_LG or AVATAR_SM
			track.Size = UDim2.new(1, -(av + 20), 0, isSelf and 4 or 3)
		end

		-- Avatar
		if row.avatar then
			local av = isSelf and AVATAR_LG or AVATAR_SM
			row.avatar.Size  = UDim2.fromOffset(av, av)
			row.avatar.Image = thumbUrl(entry.userId)
			if row.avatarStroke then
				row.avatarStroke.Color     = isSelf and Theme.Colors.Accent
					or (isElim and Color3.fromRGB(160, 40, 40) or Color3.fromRGB(70, 88, 120))
				row.avatarStroke.Thickness = isSelf and 2.5 or 1.5
			end
		end

		-- Eliminated overlay
		if row.elimOverlay then
			row.elimOverlay.Visible = isElim
		end
	end
end

return Leaderboard
