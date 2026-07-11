--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: IconBadge
--[[@description:
	Paints an ability/menu icon onto a slot: prefers a Roblox image asset, falls back to the
	emoji glyph. `apply(label, image, emoji)` overlays a reused "IconImage" ImageLabel inside the
	given TextLabel when an image is present and blanks the text; otherwise it hides the overlay
	and writes the emoji. Plain helper (no Init/Start).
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

-- `label` is the TextLabel/TextButton that shows the emoji glyph today.
function IconBadge.apply(label: GuiObject?, image: string?, emoji: string?)
	if not label then return end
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
