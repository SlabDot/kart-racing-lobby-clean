--[[
	Themed primitives built on top of Create. Each returns an Instance.
	Edit this file to reskin the entire UI — Screens reach for these, not raw
	Instance.new.
--]]

local e = require(script.Parent:WaitForChild("Create"))
local Theme = require(script.Parent:WaitForChild("Theme"))

local Primitives = {}

function Primitives.Panel(props)
	props = props or {}
	props.BackgroundColor3 = props.BackgroundColor3 or Theme.Colors.Panel
	props.BorderSizePixel = 0
	props.Corner = props.Corner or Theme.CornerRadius
	props.Stroke = props.Stroke or {
		Color = Theme.Colors.PanelStroke,
		Thickness = Theme.StrokeThickness,
		Transparency = 0.3,
	}
	return e("Frame", props)
end

function Primitives.Label(props)
	props = props or {}
	props.BackgroundTransparency = props.BackgroundTransparency or 1
	props.Font = props.Font or Theme.FontRegular
	props.TextColor3 = props.TextColor3 or Theme.Colors.Text
	props.TextSize = props.TextSize or 16
	props.TextXAlignment = props.TextXAlignment or Enum.TextXAlignment.Left
	props.TextYAlignment = props.TextYAlignment or Enum.TextYAlignment.Center
	return e("TextLabel", props)
end

function Primitives.Stat(props)
	-- props: { caption, value, valueColor, valueRef, frameProps }
	local frameProps = props.frameProps or {}
	frameProps.BackgroundTransparency = 1
	frameProps.Layout = {
		Type = "UIListLayout",
		FillDirection = Enum.FillDirection.Vertical,
		SortOrder = Enum.SortOrder.LayoutOrder,
		Padding = UDim.new(0, 2),
	}
	frameProps.Children = {
		Primitives.Label({
			Text = props.caption or "",
			TextColor3 = Theme.Colors.TextMuted,
			TextSize = 12,
			Size = UDim2.new(1, 0, 0, 14),
			LayoutOrder = 1,
		}),
		Primitives.Label({
			Text = tostring(props.value or ""),
			TextColor3 = props.valueColor or Theme.Colors.Text,
			Font = Theme.Font,
			TextSize = 22,
			Size = UDim2.new(1, 0, 0, 26),
			LayoutOrder = 2,
			Ref = props.valueRef,
		}),
	}
	return e("Frame", frameProps)
end

function Primitives.Button(props)
	props = props or {}
	props.BackgroundColor3 = props.BackgroundColor3 or Theme.Colors.Accent
	props.AutoButtonColor = props.AutoButtonColor ~= false
	props.BorderSizePixel = 0
	props.Font = props.Font or Theme.Font
	props.TextColor3 = props.TextColor3 or Theme.Colors.Background
	props.TextSize = props.TextSize or 16
	props.Corner = props.Corner or Theme.CornerRadius
	return e("TextButton", props)
end

return Primitives
