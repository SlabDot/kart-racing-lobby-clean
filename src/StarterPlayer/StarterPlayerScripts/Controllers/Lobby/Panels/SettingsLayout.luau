--!nonstrict
--@title: SettingsLayout
--[[@description:
	Builds the Settings rows at runtime by cloning SharedUI.Settings.Templates, one group per tab.
	Content ships EMPTY: a row's shape, order and copy live in the TABS tables, so adding one is a
	code change rather than a Studio change. SettingsController binds behaviour to what this returns.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")


local SettingsLayout = {}

local TEMPLATE = {
	header = "Header",
	toggle = "ToggleOn",
	slider = "Slider",
	keybind = "Keybind",
	dropdown = "Dropdown",
}

-- KeybindConfig lists four devices, but the row art is drawn for two key cells and the header above
-- them for two icons. Gamepad and touch binds still exist and still fire; they just have no column.
local DEVICE_COLUMNS = 2
local DEVICE_ICONS = { "rbxassetid://81498619165487", "rbxassetid://115619160026226" }

-- Matches what every authored group carried. pinRowMetrics reads it back and recomputes the gap
-- against the live viewport, so it has to survive as an attribute rather than as the Scale itself.
local GROUP_PAD_SCALE = 0.035

-- The design draws each string twice, a Shadow behind the Title.
local function setPair(host: Instance?, text: string)
	if not host then
		return
	end
	if host:IsA("TextLabel") then
		host.Text = text
		return
	end
	for _, n in { "Title", "Shadow" } do
		local l = host:FindFirstChild(n)
		if l and l:IsA("TextLabel") then
			l.Text = text
		end
	end
end

local function paintHeader(frame: Frame, row: any)
	local plain = frame:FindFirstChild("Title")
	local devices = frame:FindFirstChild("TitleInputs")
	local icons = frame:FindFirstChild("Category")
	-- Two authored looks on one template: a plain section title, or the Controls variant whose title
	-- sits beside the device icons that head the key columns below it.
	if plain and plain:IsA("GuiObject") then
		plain.Visible = not row.devices
	end
	if devices and devices:IsA("GuiObject") then
		devices.Visible = row.devices == true
	end
	if icons and icons:IsA("GuiObject") then
		icons.Visible = row.devices == true
		for i = 1, 4 do
			local slot = icons:FindFirstChild("Icon" .. i)
			if slot and slot:IsA("GuiObject") then
				slot.Visible = i <= DEVICE_COLUMNS
				local img = slot:FindFirstChild("IconHolder")
				if img and img:IsA("ImageLabel") and DEVICE_ICONS[i] then
					img.Image = DEVICE_ICONS[i]
				end
			end
		end
	end
	setPair(if row.devices then devices else plain, row.title or "")
end

local function paintRow(frame: Frame, row: any)
	setPair(frame:FindFirstChild("Title"), row.title or "")
	local desc = frame:FindFirstChild("Description")
	if desc and desc:IsA("TextLabel") then
		desc.Text = row.desc or ""
	end
	-- Cells past the drawn columns are removed rather than hidden: the Configure list is
	-- horizontal, and a hidden cell still leaves its layout padding behind.
	local cfg = frame:FindFirstChild("Configure")
	if cfg then
		for i = DEVICE_COLUMNS + 1, 4 do
			local cell = cfg:FindFirstChild("Key" .. i)
			if cell then
				cell:Destroy()
			end
		end
	end
end

local function newGroup(name: string): Frame
	local group = Instance.new("Frame")
	group.Name = name
	group.Size = UDim2.fromScale(1, 0)
	group.AutomaticSize = Enum.AutomaticSize.Y
	group.BackgroundTransparency = 1
	group.Visible = false
	local list = Instance.new("UIListLayout")
	list.SortOrder = Enum.SortOrder.LayoutOrder
	list.HorizontalAlignment = Enum.HorizontalAlignment.Center
	list.Padding = UDim.new(GROUP_PAD_SCALE, 0)
	list:SetAttribute("PadScale", GROUP_PAD_SCALE)
	list.Parent = group
	return group
end

-- Builds one group per tab under `content`. A group already sitting there is left alone, so authored
-- art still wins over this and the Drift tab (cloned off Karts by DriftTuning) is not rebuilt.
function SettingsLayout.build(content: Instance, templates: Instance?, tabs: { any })
	if not templates then
		warn("[Settings] Templates missing; no rows can be built")
		return
	end
	for _, tab in tabs do
		if content:FindFirstChild(tab.name) then
			continue
		end
		local group = newGroup(tab.name)
		local order = 0
		for _, row in (if tab.rowsFn then tab.rowsFn() else tab.rows) do
			local proto = templates:FindFirstChild(TEMPLATE[row.kind])
			if not (proto and proto:IsA("Frame")) then
				warn(string.format("[Settings] Templates.%s missing; %q not built", tostring(TEMPLATE[row.kind]), tostring(row.inst)))
				continue
			end
			order += 1
			local frame = proto:Clone()
			frame.Name = row.inst
			frame.LayoutOrder = order
			frame.Visible = true
			frame:SetAttribute("SettingKind", row.kind)
			-- An aspect lock on a ROW fights pinRowMetrics, which already derives the height from the live
			-- viewport: FitWithinMaxSize answers the pinned height with a narrower row, and at this
			-- panel's aspect that is 75% of the content width. The row spans the group; only what sits
			-- INSIDE it keeps its proportions.
			for _, c in frame:GetChildren() do
				if c:IsA("UIAspectRatioConstraint") then
					c:Destroy()
				end
			end
			-- The template's authored height as a fraction of Content. pinRowMetrics turns it into the
			-- offset the row is actually laid out at; a Scale height would collapse the group.
			frame:SetAttribute("HScale", proto.Size.Y.Scale)
			if row.kind == "header" then
				paintHeader(frame, row)
			else
				paintRow(frame, row)
			end
			frame.Parent = group
		end
		group.Parent = content
	end
end

return SettingsLayout
