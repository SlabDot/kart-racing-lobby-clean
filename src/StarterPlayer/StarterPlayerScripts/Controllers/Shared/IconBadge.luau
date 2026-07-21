--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: IconBadge
--[[@description:
	Paints an ability/menu icon onto a slot: prefers a Roblox image asset, falls back to the
	emoji glyph. `apply(label, image, emoji)` handles two kinds of slot:
	  ImageLabel -- IS the icon, so its Image is set directly (one instance, no overlay).
	  TextLabel  -- can only render a glyph, so an image needs a reused "IconImage" ImageLabel
	                overlaid inside it; without one it just writes the emoji.
	Plain helper (no Init/Start).
]]

local IconBadge = {}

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
		if label:IsA("TextLabel") or label:IsA("TextButton") then
			label.Text = ""
		end
	else
		local existing = label:FindFirstChild("IconImage") :: ImageLabel?
		if existing then existing.Visible = false end
		if label:IsA("TextLabel") or label:IsA("TextButton") then
			label.Text = emoji or ""
		end
	end
end

return IconBadge
