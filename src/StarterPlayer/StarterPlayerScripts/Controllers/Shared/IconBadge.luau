--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: IconBadge
--[[@description:
	Paints an ability/menu icon onto a slot: prefers a Roblox image asset, falls back to the
	emoji glyph. `apply(label, image, emoji)` handles two kinds of slot:
	  ImageLabel -- IS the icon, so its Image is set directly (one instance, no overlay).
	  TextLabel  -- can only render a glyph, so an image needs a reused "IconImage" ImageLabel
	                overlaid inside it; without one it just writes the emoji.
	`prefix(label, image, emoji, text)` is the OTHER shape: a mark AND a value in one centred
	label, for price slots that were authored as a single "⚡ 900" string.
	Plain helper (no Init/Start).
]]

local ShadowText = require(script.Parent.ShadowText)

local IconBadge = {}

-- Every string this module writes goes through the twin writer, never straight to `.Text`. A price
-- slot is usually a shadow pair, and writing the outer alone leaves the copy behind it reading
-- whatever the last price -- or the designer's sample -- said. The MARK still goes on the outer only
-- (see prefix): duplicating an ImageLabel a few px off its twin is a smear, not a shadow.
local setText = ShadowText.set

local function overlay(label: GuiObject): ImageLabel
	local img = label:FindFirstChild("IconImage") :: ImageLabel?
	if not img then
		img = Instance.new("ImageLabel")
		img.Name = "IconImage"
		img.BackgroundTransparency = 1
		img.AnchorPoint = Vector2.new(0.5, 0.5)
		img.Position = UDim2.fromScale(0.5, 0.5)
		img.Size = UDim2.fromScale(1, 1)
		img.ScaleType = Enum.ScaleType.Fit
		img.ZIndex = label.ZIndex + 1
		img.Parent = label
	end
	return img
end

-- `label` is the icon slot: an ImageLabel (painted directly) or a TextLabel/TextButton
-- showing an emoji glyph (which needs the overlay to display an image).
function IconBadge.apply(label: GuiObject?, image: string?, emoji: string?)
	if not label then return end
	-- An ImageLabel slot IS the icon. Nesting an IconImage inside it stacks a second icon
	-- on top of the authored one. Left alone when no image is given, so a slot keeps its
	-- authored art (callers blank it explicitly when they want it empty).
	if label:IsA("ImageLabel") then
		-- Forced visible for the same reason bindButton forces Active: the authored art ships slots
		-- toggled off, and a tile cloned from one of those renders permanently blank with nothing in
		-- the log. Passing a slot here means it IS an icon, so it shows.
		label.Visible = true
		if image and image ~= "" then
			(label :: ImageLabel).Image = image
		end
		return
	end
	if image and image ~= "" then
		local img = overlay(label)
		img.Image = image
		img.Visible = true
		setText(label, "")
	else
		local existing = label:FindFirstChild("IconImage") :: ImageLabel?
		if existing then existing.Visible = false end
		setText(label, emoji or "")
	end
end

-- A currency mark IN FRONT of a value, both inside one centred TextLabel.
--
-- The price slots ship as a single centred label holding "⚡ 900" — one string, no second slot for a
-- mark and no layout to add one to without moving authored art. So the mark is an ImageLabel parked
-- against the text, measured off TextBounds and re-parked whenever those change: a repaint from
-- "900" to "12500" is wider, and a fixed offset would leave the bolt sitting on the digits.
--
-- MARK AND TEXT CENTRE AS ONE BLOCK. Hanging the mark off the left of text that stays centred is
-- what makes a pill look broken -- the digits sit dead centre and the bolt drifts out to the rounded
-- edge, so the composition's weight is left of the button it's in. Reserving the mark's width as
-- PaddingLeft pushes the centred text right by half of it, which is exactly the offset that puts the
-- combined block back on the button's centre line.
--
-- Falls back to writing "<glyph> <text>" when there's no image, so a missing upload degrades to
-- exactly what this replaced rather than to a bare number.
local GAP = 4 -- px between the mark and the first digit
-- Of the label's height; the aspect constraint squares it. Flush with the line rather than inset: the
-- text slots this lands in are TextScaled, so the box height IS the digits' height, and anything under
-- 1 draws a mark visibly smaller than the number it marks. Matches the stock shop's authored icon,
-- which is drawn a touch TALLER than its price text.
local MARK_SCALE = 1

-- Where a slot is a shadow TWIN (the shop's Price[Shadow] > Price[Text]), call this on the OUTER one.
-- The string reaches both halves on its own; what stays outer-only is the PADDING and the MARK.
-- UIPadding cascades to children, so the inner inherits the identical shift for free -- padding it as
-- well would shift it twice, and marking it as well would put a second white bolt a few px off the
-- first, which is a smear rather than a shadow.
local function mark(label: TextLabel?, image: string?, glyph: string?, text: string, after: boolean)
	if not label then
		return
	end
	local pad = label:FindFirstChildOfClass("UIPadding")
	if not (image and image ~= "") then
		setText(label, if glyph and glyph ~= "" then (if after then `{text} {glyph}` else `{glyph} {text}`) else text)
		local existing = label:FindFirstChild("IconMark")
		if existing then
			(existing :: ImageLabel).Visible = false
		end
		if pad then
			pad.PaddingLeft = UDim.new(0, 0)
			pad.PaddingRight = UDim.new(0, 0)
		end
		return
	end
	setText(label, text)

	if not pad then
		local p = Instance.new("UIPadding")
		p.Parent = label
		pad = p
	end
	local badge = label:FindFirstChild("IconMark") :: ImageLabel?
	if not badge then
		local img = Instance.new("ImageLabel")
		img.Name = "IconMark"
		img.BackgroundTransparency = 1
		img.AnchorPoint = Vector2.new(if after then 0 else 1, 0.5)
		-- BOTH axes carry a real scale even though the mark is square. A UIAspectRatioConstraint does not
		-- DERIVE a zero axis from the other -- it clamps what is there, so a width of 0 collapses the
		-- whole icon to 0x0 whatever DominantAxis says (measured, not assumed). Height is dominant, so
		-- the constraint squares this down to the label's line height rather than out to its full width.
		img.Size = UDim2.fromScale(MARK_SCALE, MARK_SCALE)
		img.ScaleType = Enum.ScaleType.Fit
		img.ZIndex = label.ZIndex
		local ratio = Instance.new("UIAspectRatioConstraint")
		ratio.AspectRatio = 1
		ratio.DominantAxis = Enum.DominantAxis.Height
		ratio.Parent = img
		img.Parent = label
		badge = img
	end

	-- Both the reserved room and the mark's spot come from the CURRENT bounds, so this runs again on
	-- every bounds change: the text is TextScaled inside a scrolling card, so it re-flows on resize as
	-- well as on a new price.
	local room = pad :: UIPadding
	-- The reserved room only applies where the text is free to move: an edge-aligned label is already
	-- parked against that edge, and padding it would drag the string off the edge it was authored to.
	local function reflow()
		if not (label and label.Parent) then
			return
		end
		-- A REUSED slot that has gone back to a plain word. This runs off TextBounds, which keeps firing
		-- long after the mark was taken down, and re-reserving room for a hidden bolt is what leaves the
		-- next string sitting off its own centre line.
		if not (badge and badge.Parent and badge.Visible) then
			room.PaddingLeft = UDim.new(0, 0)
			room.PaddingRight = UDim.new(0, 0)
			return
		end
		local block = label.AbsoluteSize.Y * MARK_SCALE + GAP
		local align = label.TextXAlignment
		-- The room goes on the side the mark sits, and only where the text is free to move: an
		-- edge-aligned label is already parked against that edge on the mark's own side.
		local edge = if after then Enum.TextXAlignment.Left else Enum.TextXAlignment.Right
		local room_ = if align == edge then 0 else block
		room.PaddingLeft = UDim.new(0, if after then 0 else room_)
		room.PaddingRight = UDim.new(0, if after then room_ else 0)
		-- The mark is a CHILD of the padded label, so its scale offsets are already measured inside the
		-- padding -- compensating for that again here would shift the whole block by it a second time.
		if align == Enum.TextXAlignment.Right then
			badge.Position = if after
				then UDim2.new(1, GAP, 0.5, 0)
				else UDim2.new(1, -label.TextBounds.X - GAP, 0.5, 0)
		elseif align == Enum.TextXAlignment.Left then
			badge.Position = if after
				then UDim2.new(0, label.TextBounds.X + GAP, 0.5, 0)
				else UDim2.new(0, -GAP, 0.5, 0)
		else
			-- 0.5 is the padded centre, the same point the text centres on, so parking the mark one GAP
			-- past the text from there leaves the pair centred as one block.
			badge.Position = if after
				then UDim2.new(0.5, label.TextBounds.X / 2 + GAP, 0.5, 0)
				else UDim2.new(0.5, -label.TextBounds.X / 2 - GAP, 0.5, 0)
		end
	end
	if not label:GetAttribute("IconMarkBound") then
		label:SetAttribute("IconMarkBound", true)
		label:GetPropertyChangedSignal("TextBounds"):Connect(reflow)
	end
	if badge then
		badge.Image = image
		badge.Visible = true
	end
	reflow()
	-- A card painted before its first render has AbsoluteSize 0 and TextBounds 0, so the pass above
	-- lays out against nothing. One deferred re-run catches the real numbers without waiting on a
	-- TextBounds change that may already have happened.
	task.defer(reflow)
end

function IconBadge.prefix(label: TextLabel?, image: string?, glyph: string?, text: string)
	mark(label, image, glyph, text, false)
end

-- The same block, mark LAST: "+3 🏆". The win card's volt row is authored this way round, so a
-- number the player reads as earned wears its currency on the right.
function IconBadge.suffix(label: TextLabel?, image: string?, glyph: string?, text: string)
	mark(label, image, glyph, text, true)
end

return IconBadge
