--!nonstrict
--@title: SettingsController
--[[@description:
	Tabbed settings modal on StarterGui.Settings. Categories (TABS) and their rows are data; the
	controller renders the active tab by cloning the authored row templates (SettingName = header,
	Setting2 = toggle, Setting4 = slider) into Content, and the tab strip (SelectionTab.Settings1..N)
	switches category. Prefs persist as LocalPlayer attributes (Setting_*, no server API) and drive
	real effects: audio (MusicController + SFX/Music SoundGroups), video (Lighting shadows/post-fx,
	FPS counter), interface (HudScale user multiplier, UIAnim reduced motion). Opened by a
	gear icon on the Roblox topbar (TopbarPlus); closed by Header.ExitButton.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")
local SoundService = game:GetService("SoundService")
local Lighting = game:GetService("Lighting")
local RunService = game:GetService("RunService")

local Config = ReplicatedStorage.Config
local MusicConfig = require(Config.MusicConfig)
local KeybindConfig = require(Config.KeybindConfig)

local Controllers = script:FindFirstAncestor("Controllers")
local SharedUI = Controllers:WaitForChild("Shared")
local UI = require(SharedUI:WaitForChild("UI"))
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local HudScale = require(SharedUI:WaitForChild("HudScale"))
local MenuManager = require(SharedUI:WaitForChild("MenuManager"))
local Icon = require(ReplicatedStorage.Scripts.Utilities.ClientModuleUtils._Icon) -- TopbarPlus v3
local Keybinds = require(SharedUI:WaitForChild("Keybinds"))
local Import = require(SharedUI:WaitForChild("Import"))
local SlotState = Import("AbilitySlotState")
local MusicController = require(Controllers:WaitForChild("Audio"):WaitForChild("MusicController"))

local SettingsController = {}

local player = Players.LocalPlayer

local ATTR_PREFIX = "Setting_"
local GEAR_ICON = "rbxassetid://78867782275280"
local HUD_SCALE_MIN, HUD_SCALE_MAX = 0.7, 1.3 -- slider 0..1 maps here (0.5 -> 1.0)

-- Derived from KeybindConfig, so adding an action there adds a Controls row (and adding a device
-- adds a column) with no change here. The header carries the device icons above the key cells.
-- Built per render rather than baked into TABS: the ability block has to match the LIVE slot count,
-- which the admin ">3 abilities" command widens mid-session.
local function controlRows(): { any }
	local rows: { any } = {}
	local function group(title: string, want: string, limit: number?)
		table.insert(rows, { kind = "header", title = title, devices = true })
		for _, action in KeybindConfig.Actions do
			if action.group == want and (not limit or (action.slot or 0) <= limit) then
				table.insert(rows, { kind = "keybind", action = action.id, title = action.title })
			end
		end
	end
	group("Movement", "movement")
	group("Abilities", "ability", SlotState.get())
	return rows
end

-- kind: "header" | "toggle" (bool pref) | "slider" (0..1 pref) | "keybind" (per-device binds).
-- Effects live in applyAll(); keybinds are read straight from Keybinds by InputGather.
local TABS = {
	{ name = "Audio", rows = {
		{ kind = "header", title = "Audio" },
		{ kind = "toggle", pref = "MusicEnabled", default = true, title = "Music", desc = "Background music" },
		{ kind = "slider", pref = "MusicVolume", default = MusicConfig.Volume, title = "Music Volume", desc = "How loud the music is" },
		{ kind = "toggle", pref = "SFXEnabled", default = true, title = "Sound Effects", desc = "In-game sound effects" },
		{ kind = "slider", pref = "SFXVolume", default = 1, title = "SFX Volume", desc = "How loud effects are" },
		{ kind = "toggle", pref = "MuteAll", default = false, title = "Mute All", desc = "Silence everything" },
	} },
	{ name = "Video", rows = {
		{ kind = "header", title = "Video" },
		{ kind = "dropdown", pref = "Quality", default = "high", title = "Graphics Quality", desc = "Shadows & post-processing",
			options = { { label = "Low", value = "low" }, { label = "Medium", value = "medium" }, { label = "High", value = "high" } } },
		{ kind = "toggle", pref = "FpsCounter", default = false, title = "FPS Counter", desc = "Show frames per second" },
		{ kind = "dropdown", pref = "Fov", default = 0, title = "Camera FOV", desc = "Field of view while driving",
			options = { { label = "Narrow", value = -10 }, { label = "Normal", value = 0 }, { label = "Wide", value = 10 }, { label = "Extra Wide", value = 20 } } },
	} },
	{ name = "Interface", rows = {
		{ kind = "header", title = "Interface" },
		{ kind = "slider", pref = "HudScaleHud", default = 0.5, title = "HUD Scale", desc = "Abilities, speed & standings" },
		{ kind = "slider", pref = "HudScaleMenu", default = 0.5, title = "Menu Scale", desc = "Menus & panels" },
		{ kind = "toggle", pref = "ReducedMotion", default = false, title = "Reduced Motion", desc = "Turn off UI animations" },
	} },
	{ name = "Controls", rowsFn = controlRows },
}

local root: Frame? -- SharedUI.SettingsPanel (context-agnostic: the topbar gear works in every zone)
local content: ScrollingFrame?
local tabStrip: Instance?
local templates: { [string]: Frame } = {}
local tabButtons: { Frame } = {}
local tabPainted = false -- the first paint snaps; only real tab switches animate
local liveRows: { { row: any, frame: Frame } } = {}
local activeTab = 1

local sfxGroup: SoundGroup?
local fpsGui: ScreenGui?
local fpsConn: RBXScriptConnection?

local function pathTo(node: Instance?, ...): any
	for _, name in { ... } do
		if not node then
			return nil
		end
		node = node:FindFirstChild(name)
	end
	return node
end

-- The design draws every string twice: a Title label and a Shadow behind it.
local function setPair(host: Instance?, text: string)
	if not host then
		return
	end
	for _, n in { "Title", "Shadow" } do
		local l = host:FindFirstChild(n)
		if l and l:IsA("TextLabel") then
			l.Text = text
		end
	end
end

-- Set both labels of an authored "Title"/"Desc" text group.
local function setGroup(rowFrame: Instance, groupName: string, text: string)
	setPair(rowFrame:FindFirstChild(groupName), text)
end

local function attrKey(pref: string): string
	return ATTR_PREFIX .. pref
end
local function getBool(pref: string, default: boolean): boolean
	local v = player:GetAttribute(attrKey(pref))
	return if v == nil then default else v == true
end
local function getNumber(pref: string, default: number): number
	return tonumber(player:GetAttribute(attrKey(pref))) or default
end
local function getString(pref: string, default: string): string
	local v = player:GetAttribute(attrKey(pref))
	return if type(v) == "string" then v else default
end

-- Current option label for a dropdown row (matches the stored value against row.options).
local function dropdownLabel(row: any): string
	local v = player:GetAttribute(attrKey(row.pref))
	if v == nil then
		v = row.default
	end
	for _, o in row.options do
		if o.value == v then
			return o.label
		end
	end
	return tostring(v)
end

-- ── effects ───────────────────────────────────────────────────────────────
local function setFpsVisible(on: boolean)
	if on and not fpsGui then
		local gui = Instance.new("ScreenGui")
		gui.Name = "FpsCounter"
		gui.ResetOnSpawn = false
		gui.DisplayOrder = 200
		gui.IgnoreGuiInset = false
		local label = Instance.new("TextLabel")
		label.Name = "Fps"
		label.AnchorPoint = Vector2.new(0, 0)
		label.Position = UDim2.fromOffset(12, 84)
		label.Size = UDim2.fromOffset(120, 26)
		label.BackgroundTransparency = 0.4
		label.BackgroundColor3 = Color3.fromRGB(0, 0, 0)
		label.TextColor3 = Color3.fromRGB(140, 240, 150)
		label.Font = Enum.Font.GothamBold
		label.TextScaled = true
		label.Text = "-- FPS"
		Instance.new("UICorner").Parent = label
		label.Parent = gui
		gui.Parent = player:WaitForChild("PlayerGui")
		fpsGui = gui
	end
	if fpsGui then
		fpsGui.Enabled = on
	end
	if on and not fpsConn then
		local ema = 60
		local acc, frames = 0, 0
		fpsConn = RunService.RenderStepped:Connect(function(dt)
			ema = ema + ((1 / math.max(dt, 1e-4)) - ema) * 0.1
			acc += dt
			frames += 1
			if acc >= 0.25 and fpsGui then
				local lbl = fpsGui:FindFirstChild("Fps") :: TextLabel?
				if lbl then
					lbl.Text = math.floor(ema + 0.5) .. " FPS"
				end
				acc, frames = 0, 0
			end
		end)
	elseif not on and fpsConn then
		fpsConn:Disconnect()
		fpsConn = nil
	end
end

local function applyAll()
	local muteAll = getBool("MuteAll", false)
	local musicOn = getBool("MusicEnabled", true) and not muteAll
	local sfxOn = getBool("SFXEnabled", true) and not muteAll
	MusicController:SetVolume(getNumber("MusicVolume", MusicConfig.Volume))
	MusicController:SetMuted(not musicOn)
	if sfxGroup then
		sfxGroup.Volume = if sfxOn then getNumber("SFXVolume", 1) else 0
	end

	-- Quality only drives GlobalShadows (a single safe global). Post-processing effects are owned by
	-- the lighting-preset / match-view systems, so we don't touch them here (that caused a join blur).
	Lighting.GlobalShadows = getString("Quality", "high") ~= "low"
	setFpsVisible(getBool("FpsCounter", false))

	-- Camera FOV (Setting_Fov) is read directly by KartCamera; nothing to apply here.
	local function mapScale(frac: number): number
		return HUD_SCALE_MIN + frac * (HUD_SCALE_MAX - HUD_SCALE_MIN)
	end
	HudScale.setGroupScale("hud", mapScale(getNumber("HudScaleHud", 0.5)))
	HudScale.setGroupScale("menu", mapScale(getNumber("HudScaleMenu", 0.5)))
	UIAnim.setReduced(getBool("ReducedMotion", false))
end

-- ── widget visuals ──────────────────────────────────────────────────────────
-- Knob endpoints, read off the authored on/off pair in Init.
local switchStates: UIAnim.SwitchStates = {}

local function paintToggle(frame: Instance, on: boolean, immediate: boolean?)
	local switch = frame:FindFirstChild("Toggle")
	if switch then
		UIAnim.setSwitch(switch, on, switchStates, immediate)
	end
end

-- The authored dragger may sit at Slider.Dragger or Slider.Main.Dragger; find it either way
-- and treat its parent as the track the fraction maps across.
local function sliderParts(frame: Instance): (GuiObject?, GuiObject?)
	local slider = frame:FindFirstChild("Slider")
	local dragger = slider and slider:FindFirstChild("Dragger", true)
	if not (dragger and dragger:IsA("GuiObject")) then
		return nil, nil
	end
	local track = dragger.Parent
	if not (track and track:IsA("GuiObject")) then
		track = slider
	end
	return dragger, track :: GuiObject
end

-- `immediate` is what a drag passes: a spring chasing the cursor reads as lag, not polish. Everything
-- else (build, Mute All repaints) springs the dragger across.
local function paintSlider(frame: Instance, frac: number, immediate: boolean?)
	local dragger = sliderParts(frame)
	if not dragger then
		return
	end
	local y = dragger.Position
	local pos = UDim2.new(math.clamp(frac, 0, 1), 0, y.Y.Scale, y.Y.Offset)
	if immediate then
		dragger.Position = pos
	else
		UIAnim.springTo(dragger, { Position = pos })
	end
end

-- The header's Category holds one icon per device column; only the Controls tab wants it.
-- A header that carries the device columns is authored with its own TitleInputs label, positioned to
-- clear the icon row; a plain header (Audio, Gameplay) keeps the default Title. Exactly one shows.
local function paintHeaderTitle(frame: Instance, on: boolean, title: string)
	local inputs = frame:FindFirstChild("TitleInputs")
	if inputs and inputs:IsA("GuiObject") then
		inputs.Visible = on
		if on then
			setPair(inputs, title)
		end
	end
	local plain = frame:FindFirstChild("Title")
	if plain and plain:IsA("GuiObject") then
		-- Only stand the default title down when there is a TitleInputs to stand in for it.
		plain.Visible = not (on and inputs ~= nil)
	end
end

local function paintHeaderDevices(frame: Instance, on: boolean, title: string)
	paintHeaderTitle(frame, on, title)
	local cat = frame:FindFirstChild("Category")
	if not (cat and cat:IsA("GuiObject")) then
		return
	end
	cat.Visible = on
	if not on then
		return
	end
	for i = 1, 4 do
		local icon = cat:FindFirstChild("Icon" .. i)
		if icon and icon:IsA("GuiObject") then
			local device = KeybindConfig.Devices[i]
			icon.Visible = device ~= nil
			if device then
				setPair(icon, device.icon)
			end
		end
	end
end

-- Column i is KeybindConfig.Devices[i]; a fixed device (touch) shows its state dimmed and isn't
-- clickable, since MobileHud owns those controls rather than a bind.
local function paintKeybind(frame: Instance, row: any)
	local cfg = frame:FindFirstChild("Configure")
	if not cfg then
		return
	end
	for i = 1, 4 do
		local cell = cfg:FindFirstChild("Key" .. i)
		if not (cell and cell:IsA("GuiObject")) then
			continue
		end
		local device = KeybindConfig.Devices[i]
		cell.Visible = device ~= nil
		if not device then
			continue
		end
		local box = cell:FindFirstChild("KeyHolder")
		if box and box:IsA("TextBox") then
			box.Text = Keybinds.label(row.action, device.id)
			box.TextTransparency = if KeybindConfig.FixedDevices[device.id] then 0.55 else 0
		end
	end
end

-- Content runs on AutomaticCanvasSize.Y, but the authored rows and the list padding are pure Scale.
-- The canvas measurement mis-reads those (12 Controls rows measured 1288px of content but produced a
-- 1200px canvas), so the last row sat ~88px past the end of the scroll and could not be reached.
-- Pinning both to window-derived offsets makes the measured canvas match the laid-out content exactly.
local listPadScale: number? = nil
local function pinRowMetrics()
	local c = content
	if not c then
		return
	end
	local h = c.AbsoluteSize.Y
	if h <= 0 then
		return
	end
	local lay = c:FindFirstChildOfClass("UIListLayout")
	if lay then
		if listPadScale == nil then
			listPadScale = lay.Padding.Scale
		end
		if (listPadScale :: number) > 0 then
			lay.Padding = UDim.new(0, math.round((listPadScale :: number) * h))
		end
	end
	for _, e in liveRows do
		local base = (e :: any).hScale
		if base and base > 0 then
			local s = e.frame.Size
			e.frame.Size = UDim2.new(s.X.Scale, s.X.Offset, 0, math.round(base * h))
		end
	end
end

local function repaintRow(entry: any, immediate: boolean?)
	if entry.row.kind == "toggle" then
		paintToggle(entry.frame, getBool(entry.row.pref, entry.row.default), immediate)
	elseif entry.row.kind == "slider" then
		paintSlider(entry.frame, getNumber(entry.row.pref, entry.row.default), immediate)
	elseif entry.row.kind == "keybind" then
		paintKeybind(entry.frame, entry.row)
	elseif entry.row.kind == "dropdown" then
		local box = entry.frame:FindFirstChild("DropdownBox")
		if box and box:IsA("TextButton") then
			box.Text = dropdownLabel(entry.row) .. "  ▾"
		end
	end
end

-- ── widget wiring ─────────────────────────────────────────────────────────
local function wireToggle(frame: Instance, row: any)
	local function flip()
		local nv = not getBool(row.pref, row.default)
		player:SetAttribute(attrKey(row.pref), nv)
		paintToggle(frame, nv)
		for _, e in liveRows do -- Mute All flips the effective state of the other audio rows
			repaintRow(e)
		end
		applyAll()
	end
	-- Hit targets: one over the whole row, plus one inside the switch — the authored Toggle has its
	-- own Active element that otherwise eats clicks over the switch itself.
	-- `animate` scales the host on hover, since the hit itself is transparent and scaling it shows
	-- nothing. The row-wide hit deliberately opts OUT: it overlaps the switch's own hit, so both
	-- would fire on the same hover and compound into a double-scale on the switch.
	-- `lift` keeps these two from tying: the row hit and the switch hit are both +20 over parents that
	-- are BOTH ZIndex 1, so which one takes a click over the switch was down to creation order.
	local function addHit(parent: GuiObject, lift: number, animate: boolean?)
		local hit = Instance.new("TextButton")
		hit.Name = "Hit"
		hit.Size = UDim2.fromScale(1, 1)
		hit.BackgroundTransparency = 1
		hit.Text = ""
		hit.ZIndex = parent.ZIndex + lift
		hit.Parent = parent
		UIAnim.bindButton(hit, if animate then { target = parent } else nil)
		hit.Activated:Connect(flip)
	end
	if frame:IsA("GuiObject") then
		addHit(frame, 20)
	end
	local switch = frame:FindFirstChild("Toggle")
	if switch and switch:IsA("GuiObject") then
		addHit(switch, 40, true) -- the switch is the thing you're pointing at, so it's the thing that reacts
	end
end

-- Only one cell can be listening at a time; clicking another (or closing the panel) cancels it.
local cancelCapture: (() -> ())? = nil
local function stopCapture()
	if cancelCapture then
		local fn = cancelCapture
		cancelCapture = nil
		fn()
	end
end

local function wireKeybind(frame: Instance, row: any)
	local cfg = frame:FindFirstChild("Configure")
	if not cfg then
		return
	end
	for i, device in KeybindConfig.Devices do
		if KeybindConfig.FixedDevices[device.id] then
			continue
		end
		local cell = cfg:FindFirstChild("Key" .. i)
		if not (cell and cell:IsA("GuiObject")) then
			continue
		end
		local box = cell:FindFirstChild("KeyHolder") :: TextBox?
		-- The authored cell is a Frame around a non-editable TextBox, so it needs a real hit target.
		local hit = Instance.new("TextButton")
		hit.Name = "Hit"
		hit.Size = UDim2.fromScale(1, 1)
		hit.BackgroundTransparency = 1
		hit.Text = ""
		hit.ZIndex = cell.ZIndex + 20
		hit.Parent = cell
		UIAnim.bindButton(hit, { target = cell }) -- the hit is transparent; scaling it shows nothing
		hit.Activated:Connect(function()
			stopCapture()
			if box then
				box.Text = "…"
			end
			cancelCapture = Keybinds.capture(device.id, function(item)
				cancelCapture = nil
				if item then
					Keybinds.set(row.action, device.id, { item })
				end
				paintKeybind(frame, row) -- also restores the label when Escape cancels
				if item then
					UIAnim.flash(cell) -- the label just swaps text; flash so the rebind reads as landed
				end
			end)
		end)
	end
end

local function wireSlider(frame: Instance, row: any)
	local _, track = sliderParts(frame)
	if not track then
		return
	end
	-- Overlay a real button on the track: a plain Frame's InputBegan is easy to miss over
	-- the dragger child, so a full-track TextButton captures the press reliably.
	local hit = Instance.new("TextButton")
	hit.Name = "Hit"
	hit.Size = UDim2.fromScale(1, 1)
	hit.BackgroundTransparency = 1
	hit.Text = ""
	hit.ZIndex = track.ZIndex + 10
	hit.Parent = track
	local dragging = false
	local function setFromX(x: number)
		local w = track.AbsoluteSize.X
		if w <= 0 then
			return
		end
		local frac = math.clamp((x - track.AbsolutePosition.X) / w, 0, 1)
		player:SetAttribute(attrKey(row.pref), frac)
		paintSlider(frame, frac, true)
		applyAll()
	end
	local conns: { RBXScriptConnection } = {}
	table.insert(conns, hit.InputBegan:Connect(function(io)
		if io.UserInputType == Enum.UserInputType.MouseButton1 or io.UserInputType == Enum.UserInputType.Touch then
			dragging = true
			setFromX(io.Position.X)
		end
	end))
	table.insert(conns, UserInputService.InputChanged:Connect(function(io)
		if dragging and (io.UserInputType == Enum.UserInputType.MouseMovement or io.UserInputType == Enum.UserInputType.Touch) then
			setFromX(io.Position.X)
		end
	end))
	table.insert(conns, UserInputService.InputEnded:Connect(function(io)
		if io.UserInputType == Enum.UserInputType.MouseButton1 or io.UserInputType == Enum.UserInputType.Touch then
			dragging = false
		end
	end))
	-- Rows are destroyed and rebuilt on every tab switch; drop the global input listeners with them.
	frame.Destroying:Connect(function()
		for _, c in conns do
			c:Disconnect()
		end
	end)
end

-- Dropdown = the toggle template with its switch replaced by a value box that opens an options list.
-- The list UI is code-built and provisional (a designer can restyle DropdownBox / the list later).
local activePopup: Frame? = nil
local function closePopup()
	if activePopup then
		activePopup:Destroy()
		activePopup = nil
	end
end

local function openList(row: any, box: TextButton)
	closePopup()
	if not root then
		return
	end
	local layer = Instance.new("Frame") -- full-panel catcher: a click anywhere closes the list
	layer.Name = "DropdownLayer"
	layer.BackgroundTransparency = 1
	layer.Size = UDim2.fromScale(1, 1)
	layer.ZIndex = 60
	local catcher = Instance.new("TextButton")
	catcher.Size = UDim2.fromScale(1, 1)
	catcher.BackgroundTransparency = 1
	catcher.Text = ""
	catcher.ZIndex = 60
	catcher.Parent = layer
	catcher.Activated:Connect(closePopup)

	local popup = Instance.new("Frame")
	popup.Name = "List"
	popup.BackgroundColor3 = Color3.fromRGB(28, 32, 44)
	popup.BorderSizePixel = 0
	popup.AutomaticSize = Enum.AutomaticSize.Y
	popup.ZIndex = 61
	local rp = root.AbsolutePosition
	local bp, bs = box.AbsolutePosition, box.AbsoluteSize
	popup.Position = UDim2.fromOffset(bp.X - rp.X, bp.Y - rp.Y + bs.Y + 4)
	popup.Size = UDim2.fromOffset(bs.X, 0)
	Instance.new("UICorner").Parent = popup
	Instance.new("UIListLayout").Parent = popup
	for _, o in row.options do
		local opt = Instance.new("TextButton")
		opt.Size = UDim2.new(1, 0, 0, math.max(30, bs.Y))
		opt.BackgroundColor3 = Color3.fromRGB(44, 50, 68)
		opt.TextColor3 = Color3.fromRGB(235, 238, 245)
		opt.Font = Enum.Font.GothamMedium
		opt.TextScaled = true
		opt.Text = o.label
		opt.ZIndex = 62
		Instance.new("UICorner").Parent = opt
		opt.Parent = popup
		UIAnim.bindButton(opt)
		opt.Activated:Connect(function()
			player:SetAttribute(attrKey(row.pref), o.value)
			box.Text = o.label .. "  ▾"
			applyAll()
			closePopup()
		end)
	end
	popup.Parent = layer
	layer.Parent = root
	activePopup = layer
end

local function wireDropdown(frame: Instance, row: any)
	local switch = frame:FindFirstChild("Toggle") -- the row template is the toggle's; drop its switch
	if switch then
		switch:Destroy()
	end
	local box = Instance.new("TextButton")
	box.Name = "DropdownBox"
	box.AnchorPoint = Vector2.new(1, 0.5)
	box.Position = UDim2.new(1, -14, 0.5, 0)
	box.Size = UDim2.new(0.34, 0, 0.55, 0)
	box.BackgroundColor3 = Color3.fromRGB(40, 46, 62)
	box.TextColor3 = Color3.fromRGB(235, 238, 245)
	box.Font = Enum.Font.GothamMedium
	box.TextScaled = true
	box.Text = dropdownLabel(row) .. "  ▾"
	box.ZIndex = 10
	Instance.new("UICorner").Parent = box
	box.Parent = frame
	UIAnim.bindButton(box)
	box.Activated:Connect(function()
		if activePopup then
			closePopup()
		else
			openList(row, box)
		end
	end)
end

-- ── rendering ─────────────────────────────────────────────────────────────
local function renderTab(index: number)
	if not content then
		return
	end
	activeTab = index
	closePopup()
	stopCapture()
	-- The underline fades rather than blinking on/off, so it stays put and dissolves between tabs.
	-- Driving transparency (not Visible) keeps it a single springable number. Every layer under Line
	-- fades, not just Main: the authored tab also carries a Blur glow, which the old Visible toggle
	-- left switched on permanently.
	local first = #tabButtons > 0 and not tabPainted
	for i, btn in tabButtons do
		local on = i == index
		local line = btn:FindFirstChild("Line")
		for _, layer in (if line then line:GetChildren() else {}) do
			if not layer:IsA("GuiObject") then
				continue
			end
			layer.Visible = true
			local prop = if layer:IsA("ImageLabel") then "ImageTransparency" else "BackgroundTransparency"
			-- Matches how the strip is authored: the line dims to 0.5 rather than vanishing (the old
			-- Visible toggle hid it outright), and the glow belongs to the active tab alone.
			local off = if layer.Name == "Blur" then 1 else 0.5
			local want = if on then 0 else off
			if first then
				(layer :: any)[prop] = want
			else
				UIAnim.springTo(layer, { [prop] = want })
			end
		end
		local title = btn:FindFirstChild("Title")
		if title and title:IsA("TextLabel") then
			if first then
				title.TextTransparency = if on then 0 else 0.45
			else
				UIAnim.springTo(title, { TextTransparency = if on then 0 else 0.45 })
			end
		end
	end
	tabPainted = true

	for _, e in liveRows do
		e.frame:Destroy()
	end
	table.clear(liveRows)

	local tab = TABS[index]
	for order, row in (if tab.rowsFn then tab.rowsFn() else tab.rows) do
		local tmpl = templates[row.kind]
		if not tmpl then
			continue
		end
		local frame = tmpl:Clone()
		frame.Name = "Row" .. order
		frame.LayoutOrder = order
		frame.Visible = true
		setGroup(frame, "Title", row.title or "")
		if row.desc then
			setGroup(frame, "Desc", row.desc)
		end
		if row.kind == "header" then
			paintHeaderDevices(frame, row.devices == true, row.title or "")
		elseif row.kind == "toggle" then
			wireToggle(frame, row)
		elseif row.kind == "slider" then
			wireSlider(frame, row)
		elseif row.kind == "keybind" then
			wireKeybind(frame, row)
		elseif row.kind == "dropdown" then
			wireDropdown(frame, row)
		end
		frame.Parent = content
		-- Captured from the template before pinRowMetrics converts it to an offset, so a viewport
		-- resize can recompute the height instead of compounding off the already-pinned value.
		local entry = { row = row, frame = frame, hScale = frame.Size.Y.Scale }
		table.insert(liveRows, entry)
		repaintRow(entry, true)
	end
	pinRowMetrics()
	content.CanvasPosition = Vector2.zero -- a tab switch should start at the top, not mid-scroll
end

local function buildTabs()
	if not tabStrip then
		return
	end
	for i, tab in TABS do
		local btn = tabStrip:FindFirstChild("Settings" .. i)
		if not (btn and btn:IsA("Frame")) then
			continue
		end
		local title = btn:FindFirstChild("Title")
		if title and title:IsA("TextLabel") then
			title.Text = tab.name
		end
		local hit = Instance.new("TextButton")
		hit.Name = "Hit"
		hit.Size = UDim2.fromScale(1, 1)
		hit.BackgroundTransparency = 1
		hit.Text = ""
		hit.ZIndex = 30
		hit.Parent = btn
		UIAnim.bindButton(hit, { target = btn }) -- the hit is transparent; the tab is what should react
		local idx = i
		hit.Activated:Connect(function()
			renderTab(idx)
		end)
		table.insert(tabButtons, btn)
	end
	-- Hide authored tab slots we have no category for.
	for i = #TABS + 1, 6 do
		local extra = tabStrip:FindFirstChild("Settings" .. i)
		if extra and extra:IsA("GuiObject") then
			extra.Visible = false
		end
	end
end

-- Settings is a TopbarPlus icon in the real Roblox topbar (was a lone hand-placed gear ScreenGui).
-- oneClick = a momentary button (auto-deselects), so each press just toggles the panel.
local function registerGearButton()
	local icon = Icon.new()
	icon:setImage(GEAR_ICON)
	icon:setCaption("Settings")
	icon:align("Right")
	icon:oneClick(true)
	icon.selected:Connect(SettingsController.Toggle)
end

-- ── open / close ──────────────────────────────────────────────────────────
-- Driven through MenuManager ("Settings" in the "panel" group); riseIn/sinkOut own root.Visible, so
-- sharing the SharedUI ScreenGui leaves nothing else to toggle.
function SettingsController.Open()
	if not root then
		return
	end
	for _, e in liveRows do
		repaintRow(e)
	end
	UIAnim.riseIn(root)
end

function SettingsController.Close()
	if not root then
		return
	end
	closePopup()
	stopCapture() -- a cell left listening would eat the player's next keypress in the lobby
	UIAnim.sinkOut(root)
end

function SettingsController.Toggle()
	MenuManager.toggle("Settings")
end

local function ensureGroup(name: string): SoundGroup
	local g = SoundService:FindFirstChild(name)
	if g and g:IsA("SoundGroup") then
		return g
	end
	local ng = Instance.new("SoundGroup")
	ng.Name = name
	ng.Parent = SoundService
	return ng
end

function SettingsController:Init()
	sfxGroup = ensureGroup("SFX") -- SoundKit routes library SFX here
	SlotState.start() -- idempotent; the Controls tab needs the live slot count in the lobby too

	local found = UI.wait("SettingsPanel", 10) :: Frame?
	if not (found and found:IsA("Frame")) then
		warn("[Settings] SharedUI.SettingsPanel missing; settings menu disabled")
		applyAll() -- still apply persisted prefs (audio/video/interface) on join
		return
	end
	root = found
	root.Visible = false

	content = pathTo(root, "Content") :: ScrollingFrame?
	tabStrip = pathTo(root, "SelectionTab", "Main", "Content")
	if not content then
		warn("[Settings] Content missing; settings menu disabled")
		root = nil
		return
	end
	-- Row heights are derived from the viewport, so a resize (or a phone rotating) has to redo them.
	content:GetPropertyChangedSignal("AbsoluteSize"):Connect(pinRowMetrics)

	-- "panel" group: it's a lobby panel like the rest, so opening any other closes it (it used to sit
	-- at DisplayOrder 80 and overlap them).
	MenuManager.register("Settings", {
		group = "panel",
		modal = true,
		setOpen = function(on)
			if on then
				SettingsController.Open()
			else
				SettingsController.Close()
			end
		end,
	})
	HudScale.attach(root)

	-- Capture the authored row templates, then clear the placeholder rows.
	local map = { header = "SettingName", toggle = "Setting2", slider = "Setting4", keybind = "SettingKeybind" }
	for kind, srcName in map do
		local src = content:FindFirstChild(srcName)
		if src and src:IsA("Frame") then
			templates[kind] = src:Clone()
		end
	end
	-- The on ("Toggle") and off ("DisabledToggle") states are authored as separate frames, usually on
	-- different example rows. Read both endpoints, then keep ONE live switch per row to travel between.
	if templates.toggle then
		local offSwitch
		for _, c in content:GetChildren() do
			local w = c:FindFirstChild("DisabledToggle")
			if w and w:IsA("GuiObject") then
				offSwitch = w
				break
			end
		end
		switchStates = UIAnim.switchStates(templates.toggle:FindFirstChild("Toggle"), offSwitch)
		local stray = templates.toggle:FindFirstChild("DisabledToggle")
		if stray then
			stray:Destroy()
		end
	end
	templates.dropdown = templates.toggle -- dropdown reuses the toggle row chrome
	for _, c in content:GetChildren() do
		if c:IsA("GuiObject") then
			c:Destroy()
		end
	end

	-- A bottom gutter so the last row on a long tab (Controls) clears the panel edge. This has to be
	-- UIPadding in OFFSET, never a computed CanvasSize: a ScrollingFrame's Scale-sized children
	-- resolve against the CANVAS, so writing CanvasSize from the content size feeds back and the rows
	-- grow without bound. AutomaticCanvasSize already accounts for padding.
	if not content:FindFirstChildOfClass("UIPadding") then
		local pad = Instance.new("UIPadding")
		pad.PaddingBottom = UDim.new(0, 28)
		pad.Parent = content
	end

	buildTabs()
	registerGearButton()
end

function SettingsController:Start()
	if not root then
		return
	end
	local exit = pathTo(root, "Header", "ExitButton", "Main") :: GuiButton?
	if exit then
		UIAnim.bindButton(exit)
		-- via MenuManager, so its open-state bookkeeping stays in sync
		exit.Activated:Connect(function()
			MenuManager.close("Settings")
		end)
	end
	-- A rebind from any cell repaints the rest, so a key stolen from another action updates there too.
	Keybinds.onChanged(function()
		for _, e in liveRows do
			if e.row.kind == "keybind" then
				repaintRow(e)
			end
		end
	end)

	renderTab(1)
	applyAll() -- reflect persisted prefs before the panel is opened
end

return SettingsController
