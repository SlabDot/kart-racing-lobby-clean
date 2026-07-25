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
local Debris = game:GetService("Debris")

local SoundKit = require(ReplicatedStorage.Scripts.SoundKit)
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
-- Authored dropdown art (Content.SettingDropdownExample): a UIListLayout container plus styled Item
-- pills. Captured so the popup is the designer's art instead of the flat code-drawn boxes it used to
-- build from hardcoded RGB. Nil if the example is absent -- openList falls back to the plain build.
local ddList: Frame? -- the container, emptied of its example items
local ddItem: Frame? -- one option pill (Outer + Main + gradient + dual label)
local tabButtons: { Frame } = {}
local tabPainted = false -- the first paint snaps; only real tab switches animate
local liveRows: { { row: any, frame: Frame } } = {}
local activeTab = 1

local sfxGroup: SoundGroup?

-- UI cues. Kept local rather than shared: this panel already OWNS the SFX SoundGroup these route
-- through, and it is six lines. Volumes sit low on purpose -- settings is a place you sit and read.
-- A missing library entry is skipped, never an error (SoundKit.get returns nil).
local CUE_OPEN, CUE_CLOSE = "Open UI", "Close Ui"
local CUE_TICK = "Lap" -- 0.44s, the shortest thing in the library; pitched up it reads as a UI blip
local CUE_GAP = 0.05
local lastCueAt = 0
local function cue(name: string, volume: number, speed: number?)
	local now = os.clock()
	if now - lastCueAt < CUE_GAP then
		return -- dragging a slider or spamming a toggle must not stack into a buzz
	end
	lastCueAt = now
	local sound = SoundKit.get(name)
	if not sound then
		return
	end
	sound.Volume = volume
	if speed then
		sound.PlaybackSpeed = speed
	end
	sound.Parent = SoundService
	sound:Play()
	Debris:AddItem(sound, math.max(sound.TimeLength / (speed or 1) + 0.25, 3))
end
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

-- Hover/press on an authored pill: tint its fill, do NOT scale it. A dropdown is a list of targets
-- you are running a pointer down -- rows growing and shrinking as the cursor passes makes the list
-- squirm, where a colour change just says "this one". The authored fill colour is captured as the
-- resting value, so this works whatever the design ships.
-- Neutral lift: the pill goes from near-black to light, no hue added. The option labels are white
-- text with a black UIStroke, so they stay readable all the way to the top of this range.
local PILL_LIFT_TINT = Color3.new(1, 1, 1)
local PILL_HOVER_LIFT = 0.75 -- (13,15,26) -> ~(194,195,198)
local PILL_PRESS_LIFT = 0.92 -- ~(231,231,232)
-- The rim is white at rest, which would vanish against a lightened pill -- so it goes dark on hover
-- and the pill keeps a defined edge at both ends of the range.
local PILL_HOVER_STROKE = Color3.fromRGB(25, 27, 36)

local function liftSequence(seq: ColorSequence, toward: Color3, alpha: number): ColorSequence
	local keys = {}
	for _, kp in seq.Keypoints do
		table.insert(keys, ColorSequenceKeypoint.new(kp.Time, kp.Value:Lerp(toward, alpha)))
	end
	return ColorSequence.new(keys)
end

-- The pill's fill is a WHITE frame under a near-black UIGradient (13,15,26), so what you actually see
-- is the gradient. Tinting BackgroundColor3 multiplies into that near-black and changes nothing
-- visible -- which is why the first attempt at this was invisible. Drive the GRADIENT (and the rim
-- stroke) instead: those are the channels with somewhere to travel.
local function bindPillHover(pill: GuiObject, hit: GuiButton)
	local fill = pill:FindFirstChild("Main")
	if not (fill and fill:IsA("GuiObject")) then
		return
	end
	local gradient = fill:FindFirstChildOfClass("UIGradient")
	local stroke = fill:FindFirstChildOfClass("UIStroke")
	local restSeq = if gradient then gradient.Color else nil
	local hoverSeq = if restSeq then liftSequence(restSeq, PILL_LIFT_TINT, PILL_HOVER_LIFT) else nil
	local pressSeq = if restSeq then liftSequence(restSeq, PILL_LIFT_TINT, PILL_PRESS_LIFT) else nil
	local restStroke = if stroke then stroke.Color else nil
	-- No gradient (a plainer design): fall back to tinting the fill itself.
	local restFill = fill.BackgroundColor3
	local hoverFill = restFill:Lerp(PILL_LIFT_TINT, 0.45)

	local hovered = false
	local function paint(state: string)
		if gradient and restSeq then
			gradient.Color = if state == "press" then pressSeq elseif state == "hover" then hoverSeq else restSeq
		else
			UIAnim.springTo(fill, { BackgroundColor3 = if state == "rest" then restFill else hoverFill }, { 1, 12 })
		end
		if stroke and restStroke then
			UIAnim.springTo(stroke, { Color = if state == "rest" then restStroke else PILL_HOVER_STROKE }, { 1, 14 })
		end
	end
	hit.MouseEnter:Connect(function()
		hovered = true
		paint("hover")
	end)
	hit.MouseLeave:Connect(function()
		hovered = false
		paint("rest")
	end)
	-- InputBegan/Ended rather than MouseButton1Down/Up: touch fires neither of those, and a tap would
	-- otherwise give no feedback at all on mobile (where there is no hover to fall back on either).
	hit.InputBegan:Connect(function(io)
		if io.UserInputType == Enum.UserInputType.MouseButton1 or io.UserInputType == Enum.UserInputType.Touch then
			paint("press")
		end
	end)
	hit.InputEnded:Connect(function(io)
		if io.UserInputType == Enum.UserInputType.MouseButton1 or io.UserInputType == Enum.UserInputType.Touch then
			paint(if hovered then "hover" else "rest")
		end
	end)
end

-- An authored Item draws its text twice (Shadow behind SettingName), and neither is named "Title",
-- so setPair does not reach them. Write every TextLabel under the label frame instead.
local function setItemLabel(item: Instance, text: string)
	local holder = item:FindFirstChild("SettingName")
	if not holder then
		return
	end
	for _, d in holder:GetDescendants() do
		if d:IsA("TextLabel") then
			d.Text = text
		end
	end
	if holder:IsA("TextLabel") then
		holder.Text = text
	end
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
		-- Authored pill or plain fallback: setItemLabel covers the former, .Text the latter.
		local box = entry.frame:FindFirstChild("DropdownBox")
		if box then
			if box:IsA("TextButton") then
				box.Text = dropdownLabel(entry.row) .. "  ▾"
			else
				setItemLabel(box, dropdownLabel(entry.row) .. "  ▾")
			end
		end
	end
end

-- ── widget wiring ─────────────────────────────────────────────────────────
local function wireToggle(frame: Instance, row: any)
	local function flip()
		local nv = not getBool(row.pref, row.default)
		player:SetAttribute(attrKey(row.pref), nv)
		-- Pitch carries the direction: up for on, down for off, so the switch is audible without looking.
		cue(CUE_TICK, 0.3, if nv then 1.5 else 1.1)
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
					cue(CUE_TICK, 0.35, 1.3)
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
-- `instant` tears it down with no motion -- for a tab switch or a panel close, where the list is being
-- discarded rather than dismissed and animating it would play under a panel that is already leaving.
local function closePopup(instant: boolean?)
	local layer = activePopup
	if not layer then
		return
	end
	activePopup = nil -- released FIRST, so a re-open during the fade builds a fresh layer and the
	-- delayed destroy below only ever claims this one
	if instant then
		layer:Destroy()
		return
	end
	local catcher = layer:FindFirstChildWhichIsA("TextButton")
	if catcher then
		catcher.Active = false -- it is on its way out; stop it eating the click that follows
	end
	local popup = layer:FindFirstChild("List")
	if popup and popup:IsA("GuiObject") then
		UIAnim.springTo(popup, { Position = popup.Position - UDim2.fromOffset(0, 8) }, { 0.9, 9 })
		UIAnim.fadeTree(popup, 1, 0.12)
	end
	task.delay(0.15, function()
		layer:Destroy()
	end)
end

local function openList(row: any, box: GuiObject, setBoxLabel: (string) -> ())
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

	-- Built from the authored art when it exists (Content.SettingDropdownExample), so the list matches
	-- the panel instead of the flat hardcoded boxes this used to draw. Falls back to a plain frame if
	-- the example was never authored -- a missing template must not cost the player the control.
	local popup = if ddList then ddList:Clone() else Instance.new("Frame")
	popup.Name = "List"
	popup.AutomaticSize = Enum.AutomaticSize.Y
	popup.ZIndex = 61
	if not ddList then
		popup.BackgroundColor3 = Color3.fromRGB(28, 32, 44)
		popup.BorderSizePixel = 0
		Instance.new("UICorner").Parent = popup
		Instance.new("UIListLayout").Parent = popup
	end
	local rp = root.AbsolutePosition
	local bp, bs = box.AbsolutePosition, box.AbsoluteSize
	-- The authored example is centre-anchored (0.5, 0.5) where it sits in the settings list. Cloning it
	-- inherits that, so the computed position placed the list's MIDDLE under the box and it read as
	-- floating in the centre of the panel. Top-left anchor: the list hangs off the box's left edge.
	popup.AnchorPoint = Vector2.new(0, 0)
	popup.Position = UDim2.fromOffset(bp.X - rp.X, bp.Y - rp.Y + bs.Y + 4)
	popup.Size = UDim2.fromOffset(bs.X, 0)
	for _, o in row.options do
		-- The authored Item is a Frame, so it needs a transparent hit button over it -- the same pattern
		-- every other authored control in this panel uses.
		local opt: GuiObject
		local hit: GuiButton
		if ddItem then
			local pill = ddItem:Clone()
			-- Same inherited-anchor trap as the container: a UIListLayout positions from the top-left,
			-- so a centre-anchored child sits half its own size up and to the left of its slot.
			pill.AnchorPoint = Vector2.new(0, 0)
			pill.Position = UDim2.fromScale(0, 0)
			pill.Size = UDim2.new(1, 0, 0, math.max(30, bs.Y))
			pill.Visible = true
			setItemLabel(pill, o.label)
			local overlay = Instance.new("TextButton")
			overlay.Name = "Hit"
			overlay.Size = UDim2.fromScale(1, 1)
			overlay.BackgroundTransparency = 1
			overlay.Text = ""
			overlay.ZIndex = 70
			overlay.Parent = pill
			opt, hit = pill, overlay
		else
			local plain = Instance.new("TextButton")
			plain.Size = UDim2.new(1, 0, 0, math.max(30, bs.Y))
			plain.BackgroundColor3 = Color3.fromRGB(44, 50, 68)
			plain.TextColor3 = Color3.fromRGB(235, 238, 245)
			plain.Font = Enum.Font.GothamMedium
			plain.TextScaled = true
			plain.Text = o.label
			Instance.new("UICorner").Parent = plain
			opt, hit = plain, plain
		end
		opt.ZIndex = 62
		opt.Parent = popup
		if ddItem then
			bindPillHover(opt, hit) -- colour, not scale
		else
			UIAnim.bindButton(hit)
		end
		hit.Activated:Connect(function()
			player:SetAttribute(attrKey(row.pref), o.value)
			setBoxLabel(o.label .. "  ▾")
			applyAll()
			cue(CUE_TICK, 0.3, 1.4)
			closePopup()
		end)
	end
	popup.Parent = layer
	layer.Parent = root
	activePopup = layer
	-- Unfolds FROM the box: with the top-left anchor set above, scaling up from 0.9 grows the list down
	-- and right out of the box's own corner, instead of sliding in as a finished block from nowhere.
	UIAnim.fadeTree(popup, 1, 0)
	UIAnim.punch(popup, 0.9)
	UIAnim.fadeTree(popup, 0, 0.12)
	cue(CUE_TICK, 0.22, 1.25)
end

local function wireDropdown(frame: Instance, row: any)
	local switch = frame:FindFirstChild("Toggle") -- the row template is the toggle's; drop its switch
	if switch then
		switch:Destroy()
	end
	-- The closed control, in the same authored pill the list is made of. `box` stays the node everything
	-- downstream measures and positions against (openList reads its AbsolutePosition/AbsoluteSize), and
	-- `setBoxLabel` hides whether that node is an authored Frame or the plain-TextButton fallback.
	local box: GuiObject
	local boxHit: GuiButton
	local setBoxLabel: (string) -> ()
	if ddItem then
		local pill = ddItem:Clone()
		pill.Name = "DropdownBox"
		pill.Visible = true
		local overlay = Instance.new("TextButton")
		overlay.Name = "Hit"
		overlay.Size = UDim2.fromScale(1, 1)
		overlay.BackgroundTransparency = 1
		overlay.Text = ""
		overlay.ZIndex = 20
		overlay.Parent = pill
		box, boxHit = pill, overlay
		setBoxLabel = function(text: string)
			setItemLabel(pill, text)
		end
	else
		local plain = Instance.new("TextButton")
		plain.Name = "DropdownBox"
		plain.BackgroundColor3 = Color3.fromRGB(40, 46, 62)
		plain.TextColor3 = Color3.fromRGB(235, 238, 245)
		plain.Font = Enum.Font.GothamMedium
		plain.TextScaled = true
		box, boxHit = plain, plain
		setBoxLabel = function(text: string)
			plain.Text = text
		end
	end
	box.AnchorPoint = Vector2.new(1, 0.5)
	box.Position = UDim2.new(1, -14, 0.5, 0)
	box.Size = UDim2.new(0.34, 0, 0.55, 0)
	box.ZIndex = 10
	setBoxLabel(dropdownLabel(row) .. "  ▾")
	box.Parent = frame
	if ddItem then
		bindPillHover(box, boxHit) -- matches the list it opens: tint, no scale
	else
		UIAnim.bindButton(boxHit)
	end
	boxHit.Activated:Connect(function()
		if activePopup then
			closePopup()
		else
			openList(row, box, setBoxLabel)
		end
	end)
end

-- ── rendering ─────────────────────────────────────────────────────────────
local function renderTab(index: number)
	if not content then
		return
	end
	activeTab = index
	closePopup(true) -- discarding with the tab, not dismissing
	stopCapture()
	if tabPainted then
		cue(CUE_TICK, 0.3, 1.15) -- first paint rides Open()'s cue instead of doubling up
	end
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
		-- Captured from the template before pinRowMetrics converts it to an offset, so a viewport
		-- resize can recompute the height instead of compounding off the already-pinned value.
		local entry = { row = row, frame = frame, hScale = frame.Size.Y.Scale }
		table.insert(liveRows, entry)
		repaintRow(entry, true)
		-- Hidden BEFORE parenting, and only once repaintRow has written the row's final look: parent
		-- first and it renders at full opacity for a frame before any fade can hide it, which is the
		-- flash that made a tab switch read as a bad refresh. Fading after the repaint also means the
		-- captured "authored" transparency is the painted one, so the fade lands on the right value.
		if not first then
			UIAnim.fadeTree(frame, 1, 0)
		end
		frame.Parent = content
	end
	pinRowMetrics()
	content.CanvasPosition = Vector2.zero -- a tab switch should start at the top, not mid-scroll

	-- Bring the new tab up as ONE fade, not a cascade. A stagger draws the eye down the list and makes
	-- you wait to read it -- fine for a rail of kart cards you are browsing, wrong for a settings page
	-- you came here to change something on. FADE only, never scale or position: these are UIListLayout
	-- children, so moving one reflows every row under it. Skipped on the first paint, where Open()'s
	-- riseIn already fades the whole panel.
	if not first then
		for _, e in liveRows do
			UIAnim.fadeTree(e.frame, 0, 0.13)
		end
	end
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
	cue(CUE_OPEN, 0.45)
	UIAnim.riseIn(root)
end

function SettingsController.Close()
	if not root then
		return
	end
	closePopup(true) -- the whole panel is leaving; no point animating a list inside it
	stopCapture() -- a cell left listening would eat the player's next keypress in the lobby
	cue(CUE_CLOSE, 0.45)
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
	templates.dropdown = templates.toggle -- the dropdown ROW reuses the toggle row chrome
	-- ...but the LIST it opens has its own authored art. Grab the container (for its UIListLayout +
	-- padding) and one Item as the option pill, then strip the example items out of the container.
	local dropdownEx = content:FindFirstChild("SettingDropdownExample")
	if dropdownEx and dropdownEx:IsA("Frame") then
		ddList = dropdownEx:Clone()
		local proto = ddList:FindFirstChild("Item2") or ddList:FindFirstChild("Item1")
		ddItem = if proto and proto:IsA("Frame") then proto:Clone() else nil
		for _, c in ddList:GetChildren() do
			if c:IsA("GuiObject") then
				c:Destroy() -- keep the layout, drop the four placeholder rows
			end
		end
	end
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
