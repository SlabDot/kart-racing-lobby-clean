--@title: TopbarText
--[[@description: A plain text readout in the Roblox topbar strip. It parents into TopbarPlus's own
	inset-aware holder so it lines up and orders against the real icons, but it is a bare TextLabel:
	an Icon widget recomputes its width, spawns three tweens and re-sorts every icon on the topbar
	each time its label changes, which is not a price a number that repaints on a timer should pay.
	Client-only. ]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Icon = require(ReplicatedStorage.Scripts.Utilities.ClientModuleUtils._Icon) -- TopbarPlus v3

local TopbarText = {}

-- Matches the default topbar theme so a readout reads as a sibling of the buttons, not a stray label.
local FONT = Font.new("rbxasset://fonts/families/BuilderSans.json", Enum.FontWeight.Bold)
-- Icon:setOrder multiplies by 100 to leave room for fractional increments; the holder's UIListLayout
-- sorts us against those widgets, so we have to use the same scale.
local ORDER_SCALE = 100

export type Readout = {
	setText: (text: string) -> (),
	setVisible: (visible: boolean) -> (),
	destroy: () -> (),
}

export type Options = {
	name: string,
	align: "Left" | "Right",
	order: number,
	textSize: number,
	color: Color3?,
}

function TopbarText.new(options: Options): Readout
	-- `container` is built at require time but is absent from Icon's exported type. Indexed rather than
	-- FindFirstChild'd so a holder that moved errors here instead of parenting the label to nil.
	local holder = (Icon :: any).container.TopbarStandard.Holders[options.align]

	local label = Instance.new("TextLabel")
	label.Name = options.name
	label.BackgroundTransparency = 1
	label.Size = UDim2.new(0, 0, 1, 0)
	label.AutomaticSize = Enum.AutomaticSize.X
	label.LayoutOrder = options.order * ORDER_SCALE
	label.FontFace = FONT
	label.TextSize = options.textSize
	label.TextColor3 = options.color or Color3.new(1, 1, 1)
	label.Text = ""
	label.Visible = false
	label.Active = false
	label.Selectable = false
	label.Parent = holder

	local readout = {}

	function readout.setText(text: string)
		label.Text = text
	end

	function readout.setVisible(visible: boolean)
		label.Visible = visible
	end

	function readout.destroy()
		label:Destroy()
	end

	return readout
end

return TopbarText
