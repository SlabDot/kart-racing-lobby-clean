--[[
	Minimap — 3×3 square grid, bottom-right corner.

	Layout:
	  [1][2][3]
	  [4][✦][5]
	  [6][7][8]

	Center cell = God Altar (the central stage where SpaceGod offerings happen).
	Outer 8 cells = player portrait squares, sorted by slot number.

	Each portrait square shows:
	  • Avatar thumbnail (square, cropped)
	  • Thin HP-color stroke border
	  • Gold self-ring for local player
	  • Red ring for current/predicted opponent
	  • Semi-transparent dark tint + ✕ when eliminated
	  • Clicking fires the row-click handler (slot number) for spectating

	Altar cell highlights gold when the teleport is active.

	State shape:
	  {
	    snapshot         = { [slot] = { name, userId, level, health, eliminated } },
	    selfSlot         = number,
	    nextOpponentSlot = number?,
	    altarActive      = bool?,    -- true during SpaceGod teleport round
	  }

	API:
	  minimap:SetPortraitClickHandler(fn)  -- fn(slot)
	  minimap:SetAltarActive(bool)
--]]

local Framework  = script.Parent.Parent:WaitForChild("Framework")
local e          = require(Framework:WaitForChild("Create"))
local Component  = require(Framework:WaitForChild("Component"))
local Primitives = require(Framework:WaitForChild("Primitives"))
local Theme      = require(Framework:WaitForChild("Theme"))
local Tokens     = require(Framework:WaitForChild("Tokens"))

local MAX_SLOTS = 8

-- All platform-conditional sizing in Tokens.Minimap.
local CELL_SZ   = Tokens.Pick(Tokens.Minimap.CellSize)
local GAP       = Tokens.Pick(Tokens.Minimap.Gap)
local PAD       = Tokens.Pick(Tokens.Minimap.Pad)
local PANEL_SZ  = PAD * 2 + CELL_SZ * 3 + GAP * 2

-- Slot → grid position (col, row) in 3×3, center = (2,2) = altar.
-- Slots fill the ring going left→right, top→bottom, skipping center.
local SLOT_GRID = {
	[1] = {1,1}, [2] = {2,1}, [3] = {3,1},
	[4] = {1,2},              [5] = {3,2},
	[6] = {1,3}, [7] = {2,3}, [8] = {3,3},
}

local function cellX(col) return PAD + (col - 1) * (CELL_SZ + GAP) end
local function cellY(row) return PAD + (row - 1) * (CELL_SZ + GAP) end

local function thumbUrl(userId)
	if not userId then return "" end
	return ("rbxthumb://type=AvatarHeadShot&id=%d&w=60&h=60"):format(userId)
end

local function hpColor(hp)
	hp = math.clamp(hp or 0, 0, 100)
	if hp >= 60 then return Color3.fromRGB(90, 210, 110) end
	if hp >= 30 then return Color3.fromRGB(235, 185, 60) end
	return Color3.fromRGB(220, 65, 65)
end

local Minimap = Component.extend("Minimap")
Component.bindNew(Minimap)

Minimap.Transitions = { enter = "Fade", exit = "Fade" }

function Minimap:SetPortraitClickHandler(fn)
	self._onClick = fn
end

function Minimap:SetAltarActive(on)
	local altar = self.refs.altar
	if not altar then return end
	if on then
		altar.BackgroundColor3  = Color3.fromRGB(50, 40, 12)
		local stroke = altar:FindFirstChildOfClass("UIStroke")
		if stroke then
			stroke.Color        = Theme.Colors.Accent
			stroke.Transparency = 0
		end
		if altar:FindFirstChild("AltarIcon") then
			altar.AltarIcon.TextColor3 = Theme.Colors.Accent
		end
	else
		altar.BackgroundColor3  = Color3.fromRGB(28, 32, 44)
		local stroke = altar:FindFirstChildOfClass("UIStroke")
		if stroke then
			stroke.Color        = Color3.fromRGB(100, 110, 140)
			stroke.Transparency = 0.5
		end
		if altar:FindFirstChild("AltarIcon") then
			altar.AltarIcon.TextColor3 = Color3.fromRGB(150, 165, 200)
		end
	end
end

local function buildCell(self, slot)
	local r = {}
	self.refs.portraits[slot] = r

	local gp  = SLOT_GRID[slot]
	local x   = cellX(gp[1])
	local y   = cellY(gp[2])

	return e("TextButton", {
		Name             = "Slot" .. slot,
		Position         = UDim2.fromOffset(x, y),
		Size             = UDim2.fromOffset(CELL_SZ, CELL_SZ),
		BackgroundColor3 = Color3.fromRGB(22, 26, 36),
		BackgroundTransparency = 0.1,
		BorderSizePixel  = 0,
		AutoButtonColor  = false,
		Text             = "",
		Corner           = UDim.new(0, 4),
		Stroke = {
			Color        = hpColor(100),
			Thickness    = 1.5,
			Transparency = 0.2,
		},
		Ref = function(i)
			r.frame  = i
			r.stroke = i:FindFirstChildOfClass("UIStroke")
			i.Activated:Connect(function()
				if r.slot and self._onClick then self._onClick(r.slot) end
			end)
			i.MouseEnter:Connect(function()
				i.BackgroundTransparency = 0.0
			end)
			i.MouseLeave:Connect(function()
				i.BackgroundTransparency = 0.1
			end)
		end,
		Children = {
			-- Avatar image fills the cell.
			e("ImageLabel", {
				Size              = UDim2.fromScale(1, 1),
				BackgroundTransparency = 1,
				Image             = "",
				ScaleType         = Enum.ScaleType.Crop,
				Corner            = UDim.new(0, 4),
				Ref               = function(i) r.avatar = i end,
			}),

			-- Self / opponent accent border (overlaid on top of avatar).
			e("Frame", {
				Name             = "AccentBorder",
				Size             = UDim2.fromScale(1, 1),
				BackgroundTransparency = 1,
				Corner           = UDim.new(0, 4),
				Stroke = {
					Color        = Color3.fromRGB(255,255,255),
					Thickness    = 2.5,
					Transparency = 1,
				},
				Ref = function(i)
					r.accent = i
					r.accentStroke = i:FindFirstChildOfClass("UIStroke")
				end,
			}),

			-- Eliminated overlay: dark tint + ✕.
			e("Frame", {
				Name             = "EliminatedOverlay",
				Size             = UDim2.fromScale(1, 1),
				BackgroundColor3 = Color3.fromRGB(0,0,0),
				BackgroundTransparency = 0.45,
				BorderSizePixel  = 0,
				Corner           = UDim.new(0, 4),
				Visible          = false,
				Ref              = function(i) r.elimOverlay = i end,
				Children = {
					e("Frame", {
						AnchorPoint      = Vector2.new(0.5, 0.5),
						Position         = UDim2.fromScale(0.5, 0.5),
						Size             = UDim2.new(0.65, 0, 0, 3),
						BackgroundColor3 = Color3.fromRGB(220, 50, 50),
						BorderSizePixel  = 0,
						Rotation         = 45,
						Corner           = UDim.new(1, 0),
					}),
					e("Frame", {
						AnchorPoint      = Vector2.new(0.5, 0.5),
						Position         = UDim2.fromScale(0.5, 0.5),
						Size             = UDim2.new(0.65, 0, 0, 3),
						BackgroundColor3 = Color3.fromRGB(220, 50, 50),
						BorderSizePixel  = 0,
						Rotation         = -45,
						Corner           = UDim.new(1, 0),
					}),
				},
			}),

			-- HP label at the bottom of the cell.
			Primitives.Label({
				Name             = "HpLabel",
				AnchorPoint      = Vector2.new(0.5, 1),
				Position         = UDim2.new(0.5, 0, 1, -3),
				Size             = UDim2.new(1, -4, 0, 14),
				Font             = Theme.Font,
				TextSize         = 11,
				TextColor3       = Color3.fromRGB(235, 240, 248),
				TextXAlignment   = Enum.TextXAlignment.Center,
				Text             = "",
				Ref              = function(i) r.hpLabel = i end,
			}),
			-- Level chip — small pill in the top-left corner. Lets the
			-- player scout opponent leveling cadence at a glance without
			-- opening the spectate view. Hidden until OnUpdate populates.
			e("Frame", {
				Name             = "LevelChip",
				AnchorPoint      = Vector2.new(0, 0),
				Position         = UDim2.fromOffset(2, 2),
				Size             = UDim2.fromOffset(18, 12),
				BackgroundColor3 = Color3.fromRGB(40, 50, 70),
				BackgroundTransparency = 0.15,
				BorderSizePixel  = 0,
				Corner           = UDim.new(0, 3),
				Visible          = false,
				Ref              = function(i) r.levelChip = i end,
				Children = {
					Primitives.Label({
						Size             = UDim2.fromScale(1, 1),
						Font             = Theme.Font,
						TextSize         = 10,
						TextColor3       = Color3.fromRGB(255, 220, 100),
						TextXAlignment   = Enum.TextXAlignment.Center,
						TextYAlignment   = Enum.TextYAlignment.Center,
						Text             = "",
						Ref              = function(i) r.levelLabel = i end,
					}),
				},
			}),
		},
	})
end

local function buildAltarCell(self)
	local x = cellX(2)
	local y = cellY(2)

	return e("Frame", {
		Name             = "AltarCell",
		Position         = UDim2.fromOffset(x, y),
		Size             = UDim2.fromOffset(CELL_SZ, CELL_SZ),
		BackgroundColor3 = Color3.fromRGB(28, 32, 44),
		BorderSizePixel  = 0,
		Corner           = UDim.new(0, 4),
		Stroke = {
			Color        = Color3.fromRGB(100, 110, 140),
			Thickness    = 1.5,
			Transparency = 0.5,
		},
		Ref = function(i) self.refs.altar = i end,
		Children = {
			Primitives.Label({
				Name             = "AltarIcon",
				Size             = UDim2.fromScale(1, 1),
				Font             = Theme.Font,
				TextSize         = 22,
				TextColor3       = Color3.fromRGB(150, 165, 200),
				TextXAlignment   = Enum.TextXAlignment.Center,
				Text             = "✦",
			}),
			-- Subtle radial glow behind the icon.
			e("Frame", {
				Name             = "Glow",
				AnchorPoint      = Vector2.new(0.5, 0.5),
				Position         = UDim2.fromScale(0.5, 0.5),
				Size             = UDim2.fromOffset(CELL_SZ + 10, CELL_SZ + 10),
				BackgroundColor3 = Theme.Colors.Accent,
				BackgroundTransparency = 0.92,
				BorderSizePixel  = 0,
				Corner           = UDim.new(1, 0),
				ZIndex           = 0,
			}),
		},
	})
end

function Minimap:Render()
	self.refs.portraits = {}
	local cells = {}
	for slot = 1, MAX_SLOTS do
		table.insert(cells, buildCell(self, slot))
	end
	table.insert(cells, buildAltarCell(self))

	return e("ScreenGui", {
		Name            = "Minimap",
		ResetOnSpawn    = false,
		IgnoreGuiInset  = true,
		ZIndexBehavior  = Enum.ZIndexBehavior.Sibling,
		Children = {
			e("Frame", {
				Name             = "Panel",
				AnchorPoint      = Vector2.new(1, 1),
				-- Phone: pulled inward from the bottom-right corner so the
				-- minimap clears the jump-button safe zone and sits above
				-- the MobileShell tab bar.
				Position         = UDim2.new(
					1, -Tokens.Pick(Tokens.Minimap.OffsetX),
					1, -Tokens.Pick(Tokens.Minimap.OffsetY)),
				Size             = UDim2.fromOffset(PANEL_SZ, PANEL_SZ),
				BackgroundColor3 = Color3.fromRGB(14, 17, 24),
				BackgroundTransparency = 0.15,
				BorderSizePixel  = 0,
				Corner           = UDim.new(0, 8),
				Stroke = {
					Color        = Color3.fromRGB(55, 68, 95),
					Thickness    = 1.5,
					Transparency = 0.3,
				},
				Children = cells,
			}),
		},
	})
end

function Minimap:OnUpdate(state)
	local snapshot = state.snapshot or {}
	local selfSlot = state.selfSlot         or self.state.selfSlot
	local nextOpp  = state.nextOpponentSlot or self.state.nextOpponentSlot

	if state.altarActive ~= nil then
		self:SetAltarActive(state.altarActive)
	end

	for slot = 1, MAX_SLOTS do
		local r     = self.refs.portraits[slot]
		local entry = snapshot[slot]
		if not r or not r.frame then continue end

		r.slot = slot

		if entry then
			r.frame.Visible = true

			local hp     = entry.health or 0
			local isElim = entry.eliminated == true
			local hpFrac = math.clamp(hp / 100, 0, 1)
			local color  = hpColor(hp)

			-- Avatar.
			if r.avatar then
				r.avatar.Image             = thumbUrl(entry.userId)
				r.avatar.ImageTransparency = isElim and 0.55 or 0
			end

			-- Cell border = HP color.
			if r.stroke then
				r.stroke.Color        = isElim and Color3.fromRGB(100, 40, 40) or color
				r.stroke.Transparency = isElim and 0.4 or (1 - hpFrac) * 0.5
			end

			-- Accent ring: self = gold, next opponent = red, else hidden.
			if r.accentStroke then
				if slot == selfSlot then
					r.accentStroke.Color        = Theme.Colors.Accent
					r.accentStroke.Thickness    = 2.5
					r.accentStroke.Transparency = 0
				elseif nextOpp and slot == nextOpp then
					r.accentStroke.Color        = Color3.fromRGB(230, 75, 75)
					r.accentStroke.Thickness    = 2
					r.accentStroke.Transparency = 0.1
				else
					r.accentStroke.Transparency = 1
				end
			end

			-- Elim overlay.
			if r.elimOverlay then
				r.elimOverlay.Visible = isElim
			end

			-- HP label.
			if r.hpLabel then
				r.hpLabel.Text       = isElim and "✕" or tostring(hp)
				r.hpLabel.TextColor3 = isElim and Color3.fromRGB(200, 60, 60) or color
			end

			-- Level chip — visible only when we have a level value AND the
			-- player isn't out. Helps the player track opponent leveling
			-- cadence without opening spectate.
			if r.levelChip and r.levelLabel then
				if isElim or not entry.level then
					r.levelChip.Visible = false
				else
					r.levelChip.Visible = true
					r.levelLabel.Text = tostring(entry.level)
				end
			end
		else
			r.frame.Visible = false
		end
	end
end

return Minimap
