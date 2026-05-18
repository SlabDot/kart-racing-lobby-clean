--[[
	AugmentDisplay — TFT-faithful top-left augment pills.

	Three 60×60 circular pills stacked vertically. Each pill shows only the
	augment's icon glyph; its rarity color drives the stroke ring. Hovering
	a pill pops a panel beside it with the augment name (rarity-colored)
	and the formatted description.

	Pills appear one at a time as the player gains augments — an unfilled
	slot stays hidden, so the panel grows from 1 → 2 → 3 pills across the
	match. That matches how real TFT augment slots show up.

	Public API (unchanged from the previous panel version, so client wiring
	doesn't need to change):
	  :Show(augmentIds)          -- array of augment id strings
	  :Hide()
	  :Toggle(augmentIds)
	  :UpdateIfVisible(augmentIds)
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService      = game:GetService("TweenService")

local Framework  = script.Parent.Parent:WaitForChild("Framework")
local e          = require(Framework:WaitForChild("Create"))
local Component  = require(Framework:WaitForChild("Component"))
local Primitives = require(Framework:WaitForChild("Primitives"))
local Theme      = require(Framework:WaitForChild("Theme"))
local Layout     = require(Framework:WaitForChild("Layout"))

local Augments = require(ReplicatedStorage:WaitForChild("Scripts"):WaitForChild("Lists"):WaitForChild("Augments"))

local RARITY_COLOR = {
	silver    = Color3.fromRGB(180, 195, 215),
	gold      = Color3.fromRGB(255, 196,  64),
	prismatic = Color3.fromRGB(200, 130, 255),
}

local MAX_ROWS    = 3
local PILL_SIZE   = 60
local PILL_GAP    = 8
local TOOLTIP_W   = 280
local TOOLTIP_GAP = 12  -- gap between pill's right edge and tooltip's left edge
local POP_TWEEN   = TweenInfo.new(0.18, Enum.EasingStyle.Back, Enum.EasingDirection.Out)
local TIP_FADE    = TweenInfo.new(0.10, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)

local AugmentDisplay = Component.extend("AugmentDisplay")
Component.bindNew(AugmentDisplay)

AugmentDisplay.Transitions = { enter = "Fade", exit = "Fade" }

-- Build one 60×60 circular pill. `self` is captured so the hover handlers
-- can reach the component's tooltip helpers.
local function buildPill(self, i)
	local refs = self.refs
	local pillRefs = {}
	refs.pills[i] = pillRefs

	return e("Frame", {
		Name = "Pill_" .. i,
		BackgroundColor3 = Color3.fromRGB(20, 24, 36),
		BorderSizePixel = 0,
		Size = UDim2.fromOffset(PILL_SIZE, PILL_SIZE),
		Visible = false,
		LayoutOrder = i,
		Corner = UDim.new(1, 0),
		Ref = function(inst) pillRefs.frame = inst end,
		Children = {
			-- UIScale drives the pop-in animation when the slot gets its
			-- first augment. Independent of layout sizing.
			e("UIScale", {
				Scale = 1,
				Ref = function(inst) pillRefs.scale = inst end,
			}),
			-- The icon glyph. Augments.lua stores an emoji/character per
			-- augment in `def.icon`; we display it as text.
			e("TextLabel", {
				Name = "Icon",
				Size = UDim2.fromScale(1, 1),
				BackgroundTransparency = 1,
				Font = Enum.Font.GothamBold,
				TextSize = 28,
				TextXAlignment = Enum.TextXAlignment.Center,
				TextYAlignment = Enum.TextYAlignment.Center,
				TextColor3 = Theme.Colors.Accent,
				Text = "?",
				Ref = function(inst) pillRefs.icon = inst end,
			}),
			-- Stroke handle exposed so populatePills can recolor by rarity.
			e("UIStroke", {
				Color = RARITY_COLOR.silver,
				Thickness = 2.5,
				Transparency = 0.15,
				ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
				Ref = function(inst) pillRefs.stroke = inst end,
			}),
			-- Hover capture. Sized to the pill so the round corner is
			-- visually consistent — the rectangular hit area extends a
			-- few pixels past the circle but that's fine for ergonomics.
			e("TextButton", {
				BackgroundTransparency = 1,
				Size = UDim2.fromScale(1, 1),
				Text = "",
				AutoButtonColor = false,
				Ref = function(btn)
					-- Touch.BindHover keeps the hover→tooltip behavior on
					-- desktop and gives touch players a tap-to-open
					-- tooltip (tap again or outside to dismiss).
					local Touch = require(script.Parent.Parent:WaitForChild("Framework"):WaitForChild("Touch"))
					self:Track(Touch.BindHover(btn,
						function() self:_showTooltipForPill(i) end,
						function() self:_hideTooltip() end))
				end,
			}),
		},
	})
end

function AugmentDisplay:Render()
	local refs = self.refs
	refs.pills = {}

	local pillChildren = {}
	for i = 1, MAX_ROWS do
		table.insert(pillChildren, buildPill(self, i))
	end

	-- The pill rail: 60-wide vertical strip with PILL_GAP between pills.
	-- AutomaticSize.Y lets the rail collapse when slots are hidden.
	local rail = e("Frame", {
		Name = "PillRail",
		AnchorPoint = Layout.Regions.LeftRailAugments.AnchorPoint,
		Position    = Layout.Regions.LeftRailAugments.Position,
		Size = UDim2.fromOffset(PILL_SIZE, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		Layout = {
			Type = "UIListLayout",
			FillDirection = Enum.FillDirection.Vertical,
			SortOrder = Enum.SortOrder.LayoutOrder,
			Padding = UDim.new(0, PILL_GAP),
		},
		Children = pillChildren,
	})

	-- Hover tooltip. Parented to the ScreenGui (not the rail) so it can
	-- float freely beside whichever pill is hovered without being
	-- constrained by the rail's UIListLayout. Positioned dynamically in
	-- _showTooltipForPill from the hovered pill's AbsolutePosition.
	local tooltip = e("Frame", {
		Name = "Tooltip",
		BackgroundColor3 = Color3.fromRGB(18, 22, 30),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Visible = false,
		AnchorPoint = Vector2.new(0, 0.5),
		AutomaticSize = Enum.AutomaticSize.Y,
		Size = UDim2.fromOffset(TOOLTIP_W, 0),
		Position = UDim2.fromOffset(0, 0),
		ZIndex = Layout.Z.Tooltip,
		Corner = UDim.new(0, 6),
		Stroke = {
			Color = Color3.fromRGB(80, 100, 140),
			Thickness = 1,
			Transparency = 1,
		},
		Padding = {
			PaddingLeft = UDim.new(0, 10),
			PaddingRight = UDim.new(0, 10),
			PaddingTop = UDim.new(0, 8),
			PaddingBottom = UDim.new(0, 8),
		},
		Layout = {
			Type = "UIListLayout",
			FillDirection = Enum.FillDirection.Vertical,
			SortOrder = Enum.SortOrder.LayoutOrder,
			Padding = UDim.new(0, 4),
		},
		Ref = function(inst)
			refs.tooltip = inst
			refs.tipStroke = inst:FindFirstChildOfClass("UIStroke")
		end,
		Children = {
			e("TextLabel", {
				LayoutOrder = 1,
				BackgroundTransparency = 1,
				Size = UDim2.new(1, 0, 0, 18),
				Font = Enum.Font.GothamBold,
				TextSize = 14,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextColor3 = Theme.Colors.Text,
				TextTransparency = 1,
				Text = "",
				ZIndex = Layout.Z.Tooltip + 1,
				Ref = function(inst) refs.tipName = inst end,
			}),
			e("TextLabel", {
				LayoutOrder = 2,
				BackgroundTransparency = 1,
				Size = UDim2.new(1, 0, 0, 0),
				AutomaticSize = Enum.AutomaticSize.Y,
				Font = Enum.Font.Gotham,
				TextSize = 12,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextYAlignment = Enum.TextYAlignment.Top,
				TextColor3 = Theme.Colors.TextMuted,
				TextTransparency = 1,
				TextWrapped = true,
				Text = "",
				ZIndex = Layout.Z.Tooltip + 1,
				Ref = function(inst) refs.tipDesc = inst end,
			}),
		},
	})

	return e("ScreenGui", {
		Name = "AugmentDisplay",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		DisplayOrder = Layout.Z.PermanentHUD,
		-- Always enabled — pills are individually Visible based on
		-- whether their slot has an augment, so an empty player just
		-- sees no rail. Removes the old "shrine-click to toggle"
		-- gating that ran counter to TFT's always-on augment display.
		Enabled = true,
		Ref = function(inst) refs.root = inst end,
		Children = { rail, tooltip },
	})
end

-- Populate the pills from a list of augment ids. Each filled slot pops in
-- with a Back/Out scale tween the first time it transitions hidden→shown,
-- so a freshly-picked augment reads as arriving rather than appearing.
local function populatePills(refs, augmentIds)
	for i = 1, MAX_ROWS do
		local pillRefs = refs.pills[i]
		if not pillRefs then continue end
		local id = augmentIds and augmentIds[i]
		local def = id and Augments.Get(id)
		if def then
			local rarityColor = RARITY_COLOR[def.rarity] or RARITY_COLOR.silver
			local accentColor = (type(def.color) == "table")
				and Color3.new(def.color[1], def.color[2], def.color[3])
				or rarityColor
			pillRefs.icon.Text      = def.icon or "?"
			pillRefs.icon.TextColor3 = accentColor
			if pillRefs.stroke then
				pillRefs.stroke.Color = rarityColor
			end
			pillRefs._def = def
			pillRefs._rarityColor = rarityColor
			pillRefs._accentColor = accentColor
			-- Pop-in on first reveal: scale 0 → 1 with Back/Out overshoot.
			-- Subsequent re-Shows (state pushes for an already-revealed
			-- slot) skip the animation by checking the prev visible flag.
			if not pillRefs.frame.Visible then
				pillRefs.frame.Visible = true
				pillRefs.scale.Scale = 0
				TweenService:Create(pillRefs.scale, POP_TWEEN, { Scale = 1 }):Play()
			end
		else
			pillRefs.frame.Visible = false
			pillRefs._def = nil
		end
	end
end

-- Show the tooltip for pill `i` next to the pill's right edge. Pulls the
-- pill's stored def to avoid re-querying Augments. No-op for empty pills.
function AugmentDisplay:_showTooltipForPill(i)
	local refs = self.refs
	local pillRefs = refs.pills and refs.pills[i]
	if not pillRefs or not pillRefs._def then return end
	local def = pillRefs._def

	refs.tipName.Text = def.name or "?"
	refs.tipName.TextColor3 = pillRefs._rarityColor or Theme.Colors.Text
	refs.tipDesc.Text = Augments.FormatDescription(def)

	-- Position: anchor at left-center of tooltip, place at pill's right
	-- edge + small gap, vertical center aligned with pill center.
	local ap = pillRefs.frame.AbsolutePosition
	local sz = pillRefs.frame.AbsoluteSize
	refs.tooltip.Position = UDim2.fromOffset(ap.X + sz.X + TOOLTIP_GAP, ap.Y + sz.Y / 2)
	refs.tooltip.Visible = true

	-- Fade-in: bg, stroke, and the two text labels in sync.
	if self._tipTween then self._tipTween:Cancel() end
	self._tipTween = TweenService:Create(refs.tooltip, TIP_FADE, { BackgroundTransparency = 0.05 })
	self._tipTween:Play()
	if refs.tipStroke then
		TweenService:Create(refs.tipStroke, TIP_FADE, { Transparency = 0.15 }):Play()
	end
	TweenService:Create(refs.tipName, TIP_FADE, { TextTransparency = 0 }):Play()
	TweenService:Create(refs.tipDesc, TIP_FADE, { TextTransparency = 0 }):Play()
end

-- Fade the tooltip out and hide once fully transparent. Captures the
-- tooltip ref so a fast re-hover doesn't get clobbered by a late hide.
function AugmentDisplay:_hideTooltip()
	local refs = self.refs
	local tip = refs.tooltip
	if not tip or not tip.Visible then return end

	if self._tipTween then self._tipTween:Cancel() end
	self._tipTween = TweenService:Create(tip, TIP_FADE, { BackgroundTransparency = 1 })
	self._tipTween:Play()
	if refs.tipStroke then
		TweenService:Create(refs.tipStroke, TIP_FADE, { Transparency = 1 }):Play()
	end
	TweenService:Create(refs.tipName, TIP_FADE, { TextTransparency = 1 }):Play()
	TweenService:Create(refs.tipDesc, TIP_FADE, { TextTransparency = 1 }):Play()

	task.delay(TIP_FADE.Time, function()
		if tip and tip.BackgroundTransparency >= 0.99 then
			tip.Visible = false
		end
	end)
end

-- API preserved for client wiring compatibility. The TFT-style rail is
-- always-on, so Show/Toggle just populate; Hide is kept as a no-op so
-- legacy callers (empty-click handler etc.) don't break the always-on
-- contract.
function AugmentDisplay:Show(augmentIds)
	local refs = self.refs
	if not refs.root then return end
	populatePills(refs, augmentIds or {})
end

function AugmentDisplay:Hide()
	-- Intentionally no-op: TFT-style augments stay visible once gained.
	-- The empty-click handler in Client.client.lua used to call this to
	-- dismiss the old toggle-able panel; with the always-on rail, the
	-- dismiss has no work to do.
end

function AugmentDisplay:Toggle(augmentIds)
	-- Repurposed: shrine click now just re-syncs the rail content.
	-- Future polish hook: could pulse a pill for attention.
	self:Show(augmentIds)
end

function AugmentDisplay:UpdateIfVisible(augmentIds)
	-- "Visible" is no longer a meaningful gate (always-on rail), so this
	-- is equivalent to Show. Kept for API parity.
	self:Show(augmentIds)
end

return AugmentDisplay
