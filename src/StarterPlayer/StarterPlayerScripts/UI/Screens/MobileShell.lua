--[[
	MobileShell — bottom tab bar that toggles drawer panels on phones.

	Desktop & tablet: the shell mounts but stays hidden. Registered panels
	keep their normal edge-anchored layout and are visible by default.

	Phone: the shell renders a bottom-center bar with one button per
	registered panel. Tapping a button hides every other registered panel
	and shows the tapped one; tapping the active button again hides all.
	Panels start hidden on phone so the board view is uncluttered.

	Wiring (Client.client.lua):
	    local shell = UI.MountMobileShell()
	    shell:RegisterPanel("traits",  traits,        { label = "Traits" })
	    shell:RegisterPanel("score",   rightPanel,    { label = "Score"  })
	    shell:RegisterPanel("items",   itemBench,     { label = "Items"  })
	    shell:RegisterPanel("augs",    augmentDisplay,{ label = "Augs"   })
	    shell:RegisterPanel("stats",   statsPanel,    { label = "Stats"  })

	The shell uses each component's existing :SetEnabled API — no panel
	needs to know the shell exists.
--]]

local Framework  = script.Parent.Parent:WaitForChild("Framework")
local e          = require(Framework:WaitForChild("Create"))
local Component  = require(Framework:WaitForChild("Component"))
local Theme      = require(Framework:WaitForChild("Theme"))
local Layout     = require(Framework:WaitForChild("Layout"))
local Platform   = require(Framework:WaitForChild("Platform"))
local Tokens     = require(Framework:WaitForChild("Tokens"))
local Anim       = require(Framework:WaitForChild("Anim"))

local TAB_WIDTH  = Tokens.Shell.TabWidth
local TAB_HEIGHT = Tokens.Shell.TabHeight
local TAB_GAP    = Tokens.Shell.TabGap

local MobileShell = Component.extend("MobileShell")
Component.bindNew(MobileShell)

function MobileShell:Render()
	local region = Layout.MobileRegions.BottomShellBar
	local root = e("ScreenGui", Layout.HUDProps("MobileShell", Layout.Z.PermanentHUD + 5))
	-- Shell's own scale would compete with the per-screen scales — opt out.
	root:SetAttribute("SkipResponsiveScale", true)

	local bar = e("Frame", {
		AnchorPoint = region.AnchorPoint,
		Position    = region.Position,
		Size        = UDim2.fromOffset(10, TAB_HEIGHT),  -- width is grown by AutomaticSize
		AutomaticSize = Enum.AutomaticSize.X,
		BackgroundColor3 = Theme.Colors.Panel,
		BackgroundTransparency = 0.1,
		BorderSizePixel = 0,
		Visible = false,  -- toggled on by ApplyVisibility()
		Corner = UDim.new(0, 10),
		Stroke = { Color = Theme.Colors.PanelStroke, Thickness = 1, Transparency = 0.4 },
		Padding = {
			PaddingLeft   = UDim.new(0, Tokens.Shell.PadX),
			PaddingRight  = UDim.new(0, Tokens.Shell.PadX),
			PaddingTop    = UDim.new(0, Tokens.Shell.PadY),
			PaddingBottom = UDim.new(0, Tokens.Shell.PadY),
		},
		Layout = {
			Type           = "UIListLayout",
			FillDirection  = Enum.FillDirection.Horizontal,
			Padding        = UDim.new(0, TAB_GAP),
			SortOrder      = Enum.SortOrder.LayoutOrder,
			VerticalAlignment = Enum.VerticalAlignment.Center,
		},
		Ref = function(inst) self.refs.bar = inst end,
		Parent = root,
	})

	self.refs.root    = root
	self.refs.bar     = bar
	self.refs.tabs    = {}    -- id → TextButton
	self._panels      = {}    -- id → { component, label, allowed = bool }
	self._panelOrder  = {}    -- ordered list of ids
	self._activeId    = nil
	self._order       = 0
	return root
end

-- Mode logic (Client.client.lua) calls this to mark whether a panel is
-- currently allowed to be visible at all. Shell respects this on mobile:
-- a not-allowed panel is hidden and its tab is greyed out; tapping it is
-- a no-op. Desktop ignores allowance — mode logic still hides directly.
function MobileShell:SetPanelAllowed(id, allowed)
	local entry = self._panels[id]
	if not entry then return end
	entry.allowed = allowed and true or false
	if not entry.allowed and self._activeId == id then
		self._activeId = nil
	end
	self:_applyPanelVisibility()
	self:_applyTabHighlight()
end

-- Convenience: gate every registered panel at once (e.g., on phase change).
function MobileShell:SetAllPanelsAllowed(allowed)
	for id in pairs(self._panels) do
		self:SetPanelAllowed(id, allowed)
	end
end

function MobileShell:OnMount()
	self:_applyShellVisibility()
	self:Track(Platform.OnBucketChanged(function()
		self:_applyShellVisibility()
		self:_applyPanelVisibility()
	end))
end

function MobileShell:_isShellActive()
	return Platform.IsMobile()
end

function MobileShell:_applyShellVisibility()
	if not self.refs.bar then return end
	self.refs.bar.Visible = self:_isShellActive()
end

function MobileShell:_buildTab(id, label)
	self._order += 1
	local order = self._order
	local btn = e("TextButton", {
		Size = UDim2.fromOffset(TAB_WIDTH, TAB_HEIGHT - 8),
		LayoutOrder = order,
		BackgroundColor3 = Theme.Colors.Background,
		BackgroundTransparency = 0.2,
		AutoButtonColor = true,
		BorderSizePixel = 0,
		Font = Theme.Font,
		TextColor3 = Theme.Colors.Text,
		TextSize = 14,
		Text = label,
		Corner = UDim.new(0, 8),
		Stroke = { Color = Theme.Colors.PanelStroke, Thickness = 1, Transparency = 0.6 },
		Parent = self.refs.bar,
		Events = {
			Activated = function() self:_onTabActivated(id) end,
		},
	})
	-- Every shell tab gets the standard press/hover feedback so taps feel
	-- tactile (touch press dips the scale, release springs back).
	Anim.BindButton(btn)
	self.refs.tabs[id] = btn
end

function MobileShell:_onTabActivated(id)
	local entry = self._panels[id]
	if not entry or entry.allowed == false then return end
	if self._activeId == id then
		self._activeId = nil
	else
		self._activeId = id
	end
	self:_applyPanelVisibility()
	self:_applyTabHighlight()
end

function MobileShell:_applyTabHighlight()
	for id, btn in pairs(self.refs.tabs) do
		local entry = self._panels[id]
		local allowed = not entry or entry.allowed ~= false
		local active = (id == self._activeId)
		if not allowed then
			btn.BackgroundColor3 = Theme.Colors.Background
			btn.BackgroundTransparency = 0.6
			btn.TextColor3 = Theme.Colors.TextMuted
		elseif active then
			btn.BackgroundColor3 = Theme.Colors.Accent
			btn.BackgroundTransparency = 0
			btn.TextColor3 = Theme.Colors.Background
		else
			btn.BackgroundColor3 = Theme.Colors.Background
			btn.BackgroundTransparency = 0.2
			btn.TextColor3 = Theme.Colors.Text
		end
	end
end

-- Mobile: panel is enabled only when its tab is active AND mode allows it.
-- Desktop: shell stays out of the way — mode logic owns SetEnabled directly.
function MobileShell:_applyPanelVisibility()
	if not self:_isShellActive() then return end
	for id, entry in pairs(self._panels) do
		local allowed = entry.allowed ~= false
		entry.component:SetEnabled(allowed and id == self._activeId)
	end
end

-- Public API. opts = { label = string, order = number? }
function MobileShell:RegisterPanel(id, component, opts)
	assert(type(id) == "string", "MobileShell:RegisterPanel id must be string")
	assert(component and component.SetEnabled, "MobileShell:RegisterPanel component must support SetEnabled")
	opts = opts or {}
	local label = opts.label or id

	self._panels[id] = { component = component, label = label, allowed = true }
	table.insert(self._panelOrder, id)
	self:_buildTab(id, label)
	self:_applyPanelVisibility()
	self:_applyTabHighlight()
	return self
end

function MobileShell:CloseAll()
	self._activeId = nil
	self:_applyPanelVisibility()
	self:_applyTabHighlight()
end

return MobileShell
