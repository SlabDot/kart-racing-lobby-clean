--!strict
--@title: AdminKit
--[[@description:
	Shared plumbing behind the authored admin panel (StarterGui.DebugUI.Admin): the Ctx every page is
	handed, placeholder-to-template extraction, and the row maths that keeps a grown grid's cells the
	size the artist drew them.
]]

local AdminKit = {}

export type Ctx = {
	-- Passing `confirm` (or aiming at EVERYONE) makes the call cost two clicks: the first reports
	-- what it is about to do and sends nothing, the second within ARM_WINDOW fires it. This design
	-- has no confirm dialog, so the status line is the whole safety net -- keep it the only one.
	send: (payload: { [string]: any }, confirm: string?) -> (),
	status: (msg: string, good: boolean?) -> (),
	targetLabel: () -> string,
	target: () -> (number | string),
	onTargetChange: (() -> ()) -> (),
	track: (Instance) -> (),
	bind: (RBXScriptConnection) -> (),
	motion: (GuiButton) -> (),
	show: (screen: string) -> (),
}

AdminKit.ARM_WINDOW = 5

-- The art draws a click surface three ways: the widget IS an ImageButton, it hides a full-bleed
-- TextButton, or (ability cards) it is a plain Frame with nothing clickable at all. One accessor so
-- no page has to know which of the three it was handed.
function AdminKit.clicker(node: GuiObject): GuiButton
	if node:IsA("GuiButton") then
		return node
	end
	local existing = node:FindFirstChildWhichIsA("GuiButton")
	if existing then
		return existing
	end
	local btn = Instance.new("TextButton")
	btn.Name = "ClickSurface"
	btn.BackgroundTransparency = 1
	btn.Text = ""
	btn.Size = UDim2.fromScale(1, 1)
	btn.ZIndex = node.ZIndex + 10
	btn.Parent = node
	return btn
end

-- The `Title` TextLabel every authored widget carries, wherever it sits.
function AdminKit.title(node: Instance, name: string?): TextLabel?
	local lbl = node:FindFirstChild(name or "Title")
	return if lbl and lbl:IsA("TextLabel") then lbl else nil
end

-- The Action card's Title is TextScaled with no ceiling, so every card sizes its text to its OWN
-- string: "Disco 5m" fills the card edge to edge while "Speed Off: Everyone" wraps to two small
-- lines, and a grid of them reads as ransom-note rather than as a menu. A max size makes the short
-- labels stop growing; the long ones still shrink to fit, which is what TextScaled is for.
local CARD_TEXT_MAX = 20

function AdminKit.capText(label: TextLabel?, max: number?)
	if not label then
		return
	end
	local existing = label:FindFirstChildWhichIsA("UITextSizeConstraint")
	local cap = existing or Instance.new("UITextSizeConstraint")
	cap.MaxTextSize = max or CARD_TEXT_MAX
	cap.MinTextSize = math.min(8, cap.MaxTextSize)
	cap.Parent = label
end

-- Seconds as a clock an admin can read at a glance. Minutes:seconds under an hour, because "1m left"
-- is the moment you most want to know whether it is 1:59 or 0:04.
function AdminKit.clock(seconds: number): string
	local whole = math.max(0, math.floor(seconds))
	if whole >= 3600 then
		return string.format("%dh%02dm", whole // 3600, (whole % 3600) // 60)
	end
	return string.format("%d:%02d", whole // 60, whole % 60)
end

-- Designs ship several copies of a row as placeholders. Keep the first as the template (hidden, so
-- the layout skips it) and drop the rest. `className` matters where the art reuses one name for two
-- classes -- the gift grid holds both an Ability card and an Ability caption label.
function AdminKit.template(parent: Instance, name: string, className: string?): GuiObject?
	local first: GuiObject? = nil
	for _, child in parent:GetChildren() do
		if child:IsA("GuiObject") and child.Name == name and (not className or child.ClassName == className) then
			if first then
				child:Destroy()
			else
				first = child
			end
		end
	end
	if first then
		first.Visible = false
	end
	return first
end

-- The card art ships a balloon glyph as its placeholder, which reads as a real (wrong) icon for the
-- abilities that have no uploaded image. Blank it and draw a "?" instead.
function AdminKit.icon(node: Instance, image: string?)
	local main = node:FindFirstChild("Main")
	local icon = main and main:FindFirstChild("AbilityIcon")
	if not (icon and icon:IsA("ImageLabel")) then
		return
	end
	local existing = icon:FindFirstChild("MissingIcon")
	if image and image ~= "" then
		icon.Image = image
		icon.ImageTransparency = 0
		if existing then
			existing:Destroy()
		end
		return
	end
	icon.Image = ""
	icon.ImageTransparency = 1
	if existing then
		return
	end
	local mark = Instance.new("TextLabel")
	mark.Name = "MissingIcon"
	mark.BackgroundTransparency = 1
	mark.Size = UDim2.fromScale(1, 1)
	mark.Font = Enum.Font.GothamBlack
	mark.Text = "?"
	mark.TextScaled = true
	mark.TextColor3 = Color3.fromRGB(255, 255, 255)
	mark.TextTransparency = 0.25
	mark.ZIndex = icon.ZIndex
	mark.Parent = icon
end

-- Authoring scaffolding: spacer cells and notes-to-self that hold a grid open in Studio and must
-- not survive into a built list.
function AdminKit.hideAll(parent: Instance, name: string)
	for _, child in parent:GetChildren() do
		if child:IsA("GuiObject") and child.Name == name then
			child.Visible = false
		end
	end
end

function AdminKit.clone(template: GuiObject, parent: Instance, name: string, order: number): GuiObject
	local copy = template:Clone()
	copy.Name = name
	copy.Visible = true
	copy.LayoutOrder = order
	copy.Parent = parent
	return copy
end

-- An authored section is sized for exactly the rows it ships with, and its cells are a SCALE of that
-- height -- so adding cards would stretch every card rather than add a row. Snapshot the authored
-- proportions once, then re-derive section height and cell scale from the row count, which keeps a
-- cell at its drawn size for any list length.
function AdminKit.rowFitter(section: GuiObject, grid: UIGridLayout): (count: number) -> ()
	local cell, pad, size = grid.CellSize, grid.CellPadding, section.Size
	local cols = math.max(1, math.floor((1 + pad.X.Scale) / (cell.X.Scale + pad.X.Scale) + 1e-3))
	return function(count: number)
		local rows = math.max(1, math.ceil(count / cols))
		local span = cell.Y.Scale * rows + pad.Y.Scale * (rows - 1)
		section.Size = UDim2.new(size.X.Scale, size.X.Offset, size.Y.Scale * span, size.Y.Offset)
		grid.CellSize = UDim2.new(cell.X.Scale, cell.X.Offset, cell.Y.Scale / span, cell.Y.Offset)
		grid.CellPadding = UDim2.new(pad.X.Scale, pad.X.Offset, pad.Y.Scale / span, pad.Y.Offset)
	end
end

-- AutomaticCanvasSize lands SHORT on these lists, so the last rows can't be scrolled to (Roles:
-- 722px of content, 697px of canvas). This adds a fixed invisible tail so the missing stretch is
-- inside the canvas.
--
-- It has to be a child with an OFFSET height, not a canvas we write ourselves: every row in this
-- panel is sized in Scale, and a Scale child only resolves against the frame's window while
-- AutomaticCanvasSize is on. Turning it off flips them to resolving against the canvas, and then
-- canvas and content feed each other — measured, a row went 84 -> 119 -> 164px over three passes.
function AdminKit.scrollSlack(scroll: ScrollingFrame, px: number?)
	local existing = scroll:FindFirstChild("ScrollSlack")
	if existing then
		return
	end
	local slack = Instance.new("Frame")
	slack.Name = "ScrollSlack"
	slack.BackgroundTransparency = 1
	slack.Size = UDim2.new(1, 0, 0, px or 40)
	slack.LayoutOrder = 2 ^ 30 -- always last, whatever the page numbers its rows
	slack.Parent = scroll
end

return AdminKit
