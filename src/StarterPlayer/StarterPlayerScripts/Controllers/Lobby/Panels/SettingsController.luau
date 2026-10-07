--!nonstrict
--@title: SettingsController
--[[@description:
	Tabbed settings modal on StarterGui.SharedUI.Settings. Content ships EMPTY: SettingsLayout builds
	one group per tab at boot by cloning Settings.Templates, and TABS below is the source of truth for
	which rows exist, in what order, with what copy. This controller binds behaviour to what it built.
	A tab switch only flips group visibility -- nothing is rebuilt.
	Prefs persist as LocalPlayer attributes (Setting_*, no server API) and drive
	real effects: audio (MusicController + SFX/Music SoundGroups), video (FPS readout on the left of
	the topbar; the lighting rows are LightingController's), camera (CameraFov / CameraShake / KartCamera read their own
	attributes), interface (control hints, stock notifications). Opened by a
	gear icon on the Roblox topbar (TopbarPlus); closed by Header.Close.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")
local RunService = game:GetService("RunService")

local Network = require(ReplicatedStorage.Scripts.Network)
local Config = ReplicatedStorage.Config
local MusicConfig = require(Config.MusicConfig)
local KeybindConfig = require(Config.KeybindConfig)

local Controllers = script:FindFirstAncestor("Controllers")
local SharedUI = Controllers:WaitForChild("Shared")
local UI = require(SharedUI:WaitForChild("UI"))
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local MenuManager = require(SharedUI:WaitForChild("MenuManager"))
local Icon = require(ReplicatedStorage.Scripts.Utilities.ClientModuleUtils._Icon) -- TopbarPlus v3
local Keybinds = require(SharedUI:WaitForChild("Keybinds"))
local UiSound = require(SharedUI:WaitForChild("UiSound"))
local DataController = require(Controllers.DataController)
local Import = require(SharedUI:WaitForChild("Import"))
local SlotState = Import("AbilitySlotState")
local PlayerState = Import("PlayerState")
local CameraFov = Import("CameraFov")
local InputMode = Import("InputMode")
local KartTuning = Import("KartTuning")
local DriftTuning = Import("DriftTuning")
local MotionTuning = Import("MotionTuning")
local FpsCap = Import("FpsCap")
local TouchControls = Import("TouchControls")
local TopbarText = Import("TopbarText")
local SettingsLayout = require(script.Parent:WaitForChild("SettingsLayout"))
local MusicController = require(Controllers:WaitForChild("Audio"):WaitForChild("MusicController"))
local SfxBus = require(Controllers:WaitForChild("Audio"):WaitForChild("SfxBus"))

local SettingsController = {}

local player = Players.LocalPlayer

local ATTR_PREFIX = "Setting_"
local GEAR_ICON = "rbxassetid://123740137636907"
-- IconImageScale is size WITHIN the widget and the widget clips, so past 1 it crops the gear, not grows it.
local GEAR_ICON_SCALE = 0.7
local GEAR_ICON_SIZE = 44 -- stock widget size; larger overlapped neighbouring topbar icons
local GEAR_ORDER = 2 -- keeps the screen corner; NetInfoController's readout takes 1, to its left
local GEAR_LEFT_ORDER = 2 -- in-match side; AdminPanel's icon takes 1, to its left
-- Left-aligned icons order left to right, so a high order parks the readout past Roblox's own chat /
-- player-list buttons instead of fighting them for the corner.
local FPS_ORDER = 100
-- The topbar is a fixed pixel strip, so 14px text that reads as chrome on desktop dominates a phone's
-- shorter viewport; hardware check (isTouchDevice), because the readout must not resize on a keypress.
local FPS_TEXT_SIZE = if InputMode.isTouchDevice() then 11 else 14
local FPS_COLOR = Color3.new(1, 1, 1)
-- Half, so the slider has room to go UP as well as down. Read in TWO places (the row below and
-- applyAll's fallback); a mismatch shows up as the panel disagreeing with what you hear.
local SFX_DEFAULT = 0.5

-- Derived from KeybindConfig, so a new action adds a row (and a new device a column) with no change here.
-- The ability block is emitted in full; renderTab hides the slots past the LIVE count.
local function controlRows(): { any }
	local rows: { any } = {}
	local function group(headerInst: string, title: string, want: string)
		-- `devices` picks the header's other authored look: the title beside the device icons that head
		-- the key columns, rather than a plain section title.
		table.insert(rows, { kind = "header", inst = headerInst, title = title, devices = true })
		for _, action in KeybindConfig.Actions do
			if action.group == want then
				table.insert(rows, {
					kind = "keybind",
					inst = action.id, -- Content.Controls.<action.id>
					action = action.id,
					title = action.title,
					slot = action.slot,
				})
			end
		end
	end
	group("HeaderMovement", "Movement", "movement")
	group("HeaderAbilities", "Abilities", "ability")
	-- On this tab because it is about the DEVICE in your hands. Opt-out: Haptics reads an absent value as on.
	table.insert(rows, { kind = "toggle", inst = "Vibration", pref = "Vibration", default = true,
		title = "Controller Vibration", desc = "Rumble on impacts and race start" })
	-- The default stays TouchControls' and this row only paints it. Shown on desktop, where a mouse drag tests it.
	table.insert(rows, { kind = "dropdown", inst = "SteerMode", pref = "SteerMode", default = TouchControls.defaultMode(),
		title = "Touch Controls", desc = "How the kart is driven on a phone",
		options = {
			{ label = "Stick + Pedals", value = "joystick" },
			{ label = "Stick Only", value = "stick" },
			{ label = "Arrows + Pedals", value = "arrows" },
		} })
	-- The pref IS the bias, so the slider's native 0..1 needs no mapping: 0 follows the nose, 1 the slide line.
	-- Worded without "velocity": players read the nose as "where I am going", and the far end got reported as a bug.
	table.insert(rows, { kind = "slider", inst = "DriftExit", pref = "DriftExit", default = 0,
		title = "Drift Exit", desc = "Nose  <->  Slide line" })
	-- Light only fills the lock the player left unused; Strong and Full keep authority, which is what holds a
	-- phone on the road. Keeps its old "MobileAssist" pref name so nobody's saved level resets.
	table.insert(rows, { kind = "dropdown", inst = "SteerAssist", pref = "MobileAssist",
		default = KartTuning.MobileDefaults.assist,
		title = "Drive assist", desc = "Steers toward the road line, and only into the lock you left unused",
		options = {
			{ label = "Off", value = "off" },
			{ label = "Light", value = "light" },
			{ label = "Strong", value = "strong" },
			{ label = "Full", value = "full" },
		} })
	return rows
end

-- kind: "header" | "toggle" | "slider" (0..1) | "keybind" | "dropdown". Effects live in applyAll().
-- SettingsLayout builds a group Frame per tab and a row per entry, cloned from the Templates prototype.
local TABS = {
	{ name = "Audio", rows = {
		{ kind = "header", inst = "Header", title = "Audio" },
		{ kind = "toggle", inst = "SFXEnabled", pref = "SFXEnabled", default = true,
			title = "Sound Effects", desc = "In-game sound effects" },
		{ kind = "slider", inst = "SFXVolume", pref = "SFXVolume", default = SFX_DEFAULT,
			title = "SFX Volume", desc = "How loud effects are" },
		{ kind = "toggle", inst = "MusicEnabled", pref = "MusicEnabled", default = true,
			title = "Music", desc = "Background music" },
		{ kind = "slider", inst = "LobbyMusicVolume", pref = "LobbyMusicVolume", default = MusicConfig.Volume,
			max = MusicConfig.MaxVolume, title = "Lobby Music", desc = "How loud music is in the lobby" },
		{ kind = "slider", inst = "RaceMusicVolume", pref = "RaceMusicVolume", default = MusicConfig.Volume,
			max = MusicConfig.MaxVolume, title = "Race Music", desc = "How loud music is during a race" },
		{ kind = "toggle", inst = "MuteAll", pref = "MuteAll", default = false,
			title = "Mute All", desc = "Silence everything" },
	} },
	{ name = "Video", rows = {
		{ kind = "header", inst = "Header", title = "Video" },
		{ kind = "dropdown", inst = "Quality", pref = "Quality", default = "high",
			title = "Graphics Quality", desc = "Shadows & post-processing",
			options = { { label = "Low", value = "low" }, { label = "Medium", value = "medium" }, { label = "High", value = "high" } } },
		{ kind = "toggle", inst = "FpsCounter", pref = "FpsCounter", default = false,
			title = "FPS Counter", desc = "Show frames per second" },
		-- Opt-IN, and read by Effects/SpeedBlur off the attribute itself, so there is nothing to apply here.
		{ kind = "toggle", inst = "SpeedBlur", pref = "SpeedBlur", default = false,
			title = "Speed Blur", desc = "Blur the world at high speed" },
		-- `default` only paints an UNSTAMPED attribute: PerfMode stamps the real per-device answer before this opens.
		{ kind = "toggle", inst = "PerfMode", pref = "PerfMode", default = false,
			title = "Performance Mode", desc = "Fewer effects for a smoother framerate" },
		{ kind = "dropdown", inst = "RivalFx", pref = "RivalFx", default = "all",
			title = "Rival Kart Effects", desc = "Smoke, trails and flames on other karts",
			options = { { label = "All Karts", value = "all" }, { label = "Nearby Only", value = "near" }, { label = "Own Kart Only", value = "off" } } },
		{ kind = "dropdown", inst = "LobbyTime", pref = "LobbyTime", default = "auto",
			title = "Lobby Time of Day", desc = "Day / night cycle in the lobby",
			options = { { label = "Day / Night Cycle", value = "auto" }, { label = "Always Day", value = "day" }, { label = "Always Night", value = "night" } } },
	} },
	-- Each row is owned by the module that reads its attribute (CameraFov, CameraShake, KartCamera), not applyAll.
	{ name = "Camera", rows = {
		{ kind = "header", inst = "Header", title = "Camera" },
		-- Where the lens sits. First person is a cockpit view over the nose; KartCamera reads the
		-- attribute and swaps rigs, so the rows under it (height especially) only bite in third.
		{ kind = "dropdown", inst = "CameraView", pref = "CameraView", default = "third",
			title = "Camera View", desc = "Chase camera or a view from the kart itself",
			options = { { label = "Third Person", value = "third" }, { label = "First Person", value = "first" } } },
		{ kind = "dropdown", inst = "Fov", pref = "Fov", default = 0,
			title = "Camera FOV", desc = "Field of view while driving",
			options = { { label = "Narrow", value = -10 }, { label = "Normal", value = 0 }, { label = "Wide", value = 10 }, { label = "Extra Wide", value = 20 } } },
		-- One multiplier over every camera swing KartCamera makes -- the chase settling behind you, the
		-- look-behind flip, the free-look recentre. Higher = faster.
		{ kind = "dropdown", inst = "CameraSpeed", pref = "CameraSpeed", default = 1,
			title = "Camera Speed", desc = "How fast the camera swings back behind your kart",
			options = { { label = "Slow", value = 0.6 }, { label = "Normal", value = 1 }, { label = "Fast", value = 1.8 }, { label = "Instant", value = 2.8 } } },
		-- Studs above the tuned height, trailing back with the lift. Lower sells ground rush, higher shows more road.
		{ kind = "dropdown", inst = "CameraHeight", pref = "CameraHeight", default = 2.5,
			title = "Camera Height", desc = "How high and far back the camera sits behind your kart",
			options = { { label = "Low", value = 0 }, { label = "Normal", value = 2.5 }, { label = "High", value = 5 }, { label = "Highest", value = 9 } } },
		-- Hidden on phones: shake is off there for good (see CameraShake), so the row would be a dial
		-- wired to nothing.
		{ kind = "dropdown", inst = "CameraShake", pref = "CameraShake", default = 1,
			disabled = InputMode.isTouchDevice(),
			title = "Camera Shake", desc = "How much the camera shakes on impacts",
			options ={ { label = "Off", value = 0 }, { label = "Subtle", value = 0.5 }, { label = "Normal", value = 1 }, { label = "Intense", value = 1.5 } } },
	} },
	{ name = "Interface", rows = {
		{ kind = "header", inst = "Header", title = "Interface" },
		-- Actively HIDDEN rather than dropped, which is what tells the next reader the pref is dead. Delete together.
		{ kind = "slider", inst = "HudScaleHud", pref = "HudScaleHud", default = 0.5, disabled = true,
			title = "HUD Scale", desc = "Abilities, speed & standings" },
		{ kind = "slider", inst = "HudScaleMenu", pref = "HudScaleMenu", default = 0.5, disabled = true,
			title = "Menu Scale", desc = "Menus & panels" },
		{ kind = "toggle", inst = "ControlHints", pref = "ControlHints", default = true,
			title = "Control Hints", desc = "Show the key legend while driving" },
		-- OFF: hidden here AND pinned in applyAll, so a value saved before it was switched off is inert.
		{ kind = "toggle", inst = "ReducedMotion", pref = "ReducedMotion", default = false, disabled = true,
			title = "Reduced Motion", desc = "Turn off UI animations" },
		{ kind = "toggle", inst = "StockNotifications", pref = "StockNotifications", default = true,
			title = "Stock Alerts", desc = "Popup when the shop or garage restocks" },
		-- Off = 1v1 challenges are refused before the popup is ever built. Nothing local reads it:
		-- SettingsService mirrors the saved value onto a server attribute that DuelService enforces.
		{ kind = "toggle", inst = "DuelInvites", pref = "DuelInvites", default = true,
			title = "1v1 Requests", desc = "Let other players challenge you to a 1v1 race" },
		-- Names over other karts. Read by KartController/UI/TeammateMarker off the attribute, so there is
		-- nothing to apply here; the local player's own kart never wore a plate either way.
		{ kind = "toggle", inst = "HideNames", pref = "HideNames", default = false,
			title = "Hide Racer Names", desc = "Hide names and tags above other karts" },
		-- Read by RaceBannerController off the attribute; nothing to apply here.
		{ kind = "toggle", inst = "BigBanners", pref = "BigBanners", default = false,
			title = "Big Race Banners", desc = "Play OVERTIME and +1 LAP full size over the screen" },
	} },
	{ name = "Controls", rowsFn = controlRows },
	-- `gate` hides the tab BUTTON only: binding is not idempotent (each wire adds its own Hit) and the Role
	-- attribute lands after Init, so a gate that decided whether to BIND would have to re-bind.
	{ name = "Karts", rows = KartTuning.ROWS, gate = KartTuning.visible },
	-- The drift bench. Studio-only (DriftTuning.visible), and its rows AND tab button are cloned off
	-- the Karts tab in materialize -- there is no authored art for it.
	{ name = "Drift", rows = DriftTuning.ROWS, gate = DriftTuning.visible },
}

local root: Frame? -- SharedUI.Settings (context-agnostic: the topbar gear works in every zone)
local content: ScrollingFrame?
local tabStrip: Instance?
-- The designer's authored pill art; nil if the example is absent, and openList falls back to a plain build.
local ddList: Frame? -- the container, emptied of its example items
local ddItem: Frame? -- one option pill (Outer + Main + gradient + dual label)
-- Keyed by TABS index, NOT appended: an appended list renumbered every tab after a gated or absent one.
local tabButtons: { [number]: Frame } = {}
local tabPainted = false -- the first paint snaps; only real tab switches animate
-- One entry per AUTHORED row, built once in bindRows. `tab` is which tab shows it.
local liveRows: { { row: any, frame: Frame, tab: number, hScale: number } } = {}
local tabGroups: { [number]: Frame } = {} -- Content.<tab.name>, shown one at a time
local activeTab = 1

-- Through Shared/UiSound, which owns the throttle that keeps a dragged slider from stacking into a buzz.
local fpsReadout: any -- Import() erases the module's exported Readout type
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

-- Tint the fill, do NOT scale: a dropdown is a list of targets, and rows growing as the cursor passes squirm.
-- Neutral lift, no hue: the labels are white with a black stroke, so they stay readable across the range.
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

-- The fill is a WHITE frame under a near-black gradient, so tinting BackgroundColor3 changes nothing visible.
-- Drive the GRADIENT and the rim stroke instead: those are the channels with somewhere to travel.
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

-- An authored Item draws its text twice (Shadow behind SettingName), so write every TextLabel under it.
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

-- Attributes are the live values, the profile is only where they sleep. Written whole: a partial write can
-- leave the panel disagreeing with the profile.
local SAVE_DEBOUNCE = 1.5
local saveQueued = false

local function isPrefAttr(name: string): boolean
	return string.sub(name, 1, #ATTR_PREFIX) == ATTR_PREFIX
		or string.sub(name, 1, #Keybinds.ATTR_PREFIX) == Keybinds.ATTR_PREFIX
end

-- The saved map, flat as attributeName -> value. Two prefixes, so one watcher covers the settings
-- rows AND the keybind cells — a row added to TABS later persists with no extra code.
local function snapshotPrefs(): { [string]: any }
	local out: { [string]: any } = {}
	for name, value in player:GetAttributes() do
		if isPrefAttr(name) then
			out[name] = value
		end
	end
	return out
end

local function queueSave()
	if saveQueued then
		return
	end
	saveQueued = true
	-- Debounced: dragging a volume slider writes an attribute per frame, and each one would otherwise
	-- be a remote call the server then rate-limits away — the LAST value is the one that matters.
	task.delay(SAVE_DEBOUNCE, function()
		saveQueued = false
		Network:FireServer("SettingsSave", snapshotPrefs())
	end)
end

-- Copy the saved map onto the attributes, then re-apply. Runs off DataController:OnReady because the
-- profile replica lands after boot — reading it during Start would just see an empty table.
local function hydrateFromProfile()
	local saved = DataController:Get("Settings")
	if type(saved) ~= "table" then
		return
	end
	for name, value in saved do
		if type(name) == "string" and isPrefAttr(name) and player:GetAttribute(name) == nil then
			-- Only fill BLANKS: anything the player already touched this session is newer than the
			-- profile, and a late replica must not undo a setting they just moved.
			player:SetAttribute(name, value)
		end
	end
	-- The one music slider became two (lobby / race). A profile saved before that split carries the old
	-- key, and reading nothing there would hand the player back the default volume they had turned down.
	local legacy = tonumber(saved[attrKey("MusicVolume")])
	if legacy then
		for _, pref in { "LobbyMusicVolume", "RaceMusicVolume" } do
			if player:GetAttribute(attrKey(pref)) == nil then
				player:SetAttribute(attrKey(pref), legacy)
			end
		end
		player:SetAttribute(attrKey("MusicVolume"), nil) -- migrated; don't keep re-saving a dead key
	end
end

-- ── effects ───────────────────────────────────────────────────────────────
local function setFpsVisible(on: boolean)
	if on and not fpsReadout then
		local readout = TopbarText.new({
			name = "FpsCounter",
			align = "Left",
			order = FPS_ORDER,
			textSize = FPS_TEXT_SIZE,
			color = FPS_COLOR,
		})
		readout.setText("-- FPS")
		fpsReadout = readout
	end
	if fpsReadout then
		fpsReadout.setVisible(on)
	end
	if on and not fpsConn then
		local ema = 60
		local acc = 0
		local shown = ""
		fpsConn = RunService.RenderStepped:Connect(function(dt)
			ema = ema + ((1 / math.max(dt, 1e-4)) - ema) * 0.1
			acc += dt
			if acc >= 0.25 and fpsReadout then
				acc = 0
				local text = math.floor(ema + 0.5) .. " FPS"
				if text ~= shown then
					shown = text
					fpsReadout.setText(text)
				end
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
	MusicController:SetVolume("lobby", getNumber("LobbyMusicVolume", MusicConfig.Volume))
	MusicController:SetVolume("game", getNumber("RaceMusicVolume", MusicConfig.Volume))
	MusicController:SetMuted(not musicOn)
	SfxBus.apply(sfxOn, getNumber("SFXVolume", SFX_DEFAULT))

	-- Lighting is LightingController's: it rebuilds on every preset swap, so a write here lasts one zone change.
	setFpsVisible(getBool("FpsCounter", false))

	-- Fov, LobbyTime and CameraShake are owned by the modules that watch their own attribute.
	-- Reduced Motion is CLEARED as well as pinned: four modules read the attribute straight off the player.
	UIAnim.setReduced(false)
	player:SetAttribute(attrKey("ReducedMotion"), nil)
	-- ...and then the staff UI Motion ladder gets the last word, because it drives the same switch
	-- (Settings > Karts). Pushed here rather than watched from UIAnim so the rung lands on a join too.
	MotionTuning.apply()
	-- Unset leaves the knob alone (the stat default stands), matching KartTuning: these attributes are
	-- also reachable from the console, and stamping a default here would undo a knob set anywhere else.
	local driftExit = tonumber(player:GetAttribute(attrKey("DriftExit")))
	if driftExit ~= nil then
		workspace:SetAttribute("Kart_DriftExitBias", math.clamp(driftExit, 0, 1))
	end
	KartTuning.apply()
	DriftTuning.apply()
	FpsCap.apply()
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

-- A slider's pref is the raw value it controls, not a 0..1 position, so a row that tops out below 1
-- (the music groups, whose pref IS the SoundGroup level) names its ceiling here.
local function sliderMax(row: any): number
	return row.max or 1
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

-- Headers carry no behaviour: each is authored with the title it needs, which is why bindRows skips them.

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
			-- The PRIMARY bind only: two keys in a cell you rebind with one press read as a chord. The extra still works.
			box.Text = Keybinds.keyLabel(row.action, device.id)
			box.TextTransparency = if KeybindConfig.FixedDevices[device.id] then 0.55 else 0
		end
	end
end

-- Content is AutomaticCanvasSize.Y but the rows are pure Scale, which it mis-measures: 12 Controls rows
-- measured 1288px into a 1200px canvas, so the last one was unreachable. HScale carries the authored fraction.
local function pinRowMetrics()
	local c = content
	if not c then
		return
	end
	local h = c.AbsoluteSize.Y
	if h <= 0 then
		return
	end
	-- Deliberately not GetDescendants: a row's own layouts are relative to the ROW and would blow apart.
	for _, group in tabGroups do
		local lay = group:FindFirstChildOfClass("UIListLayout")
		if lay then
			local ps = lay:GetAttribute("PadScale")
			if ps == nil and lay.Padding.Scale > 0 then
				ps = lay.Padding.Scale
				lay:SetAttribute("PadScale", ps)
			end
			if typeof(ps) == "number" and ps > 0 then
				lay.Padding = UDim.new(0, math.round(ps * h))
			end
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
		paintSlider(entry.frame, getNumber(entry.row.pref, entry.row.default) / sliderMax(entry.row), immediate)
	elseif entry.row.kind == "keybind" then
		paintKeybind(entry.frame, entry.row)
	elseif entry.row.kind == "dropdown" then
		-- Authored pill or plain fallback: setItemLabel covers the former, .Text the latter.
		local box = entry.frame:FindFirstChild("DropdownBox")
		if box then
			if box:IsA("TextButton") then
				box.Text = dropdownLabel(entry.row)
			else
				setItemLabel(box, dropdownLabel(entry.row))
			end
		end
	end
end

-- Above every layer the designer authored in the row, so the hit can never end up under one of them.
local function topZIndex(frame: GuiObject): number
	local z = frame.ZIndex
	for _, d in frame:GetDescendants() do
		if d:IsA("GuiObject") and d.ZIndex > z then
			z = d.ZIndex
		end
	end
	return z
end

local function wireToggle(frame: Instance, row: any)
	local function flip()
		local nv = not getBool(row.pref, row.default)
		player:SetAttribute(attrKey(row.pref), nv)
		-- Pitch carries the direction: up for on, down for off, so the switch is audible without looking.
		UiSound.play(UiSound.TICK, 0.3, if nv then 1.5 else 1.1)
		paintToggle(frame, nv)
		for _, e in liveRows do -- Mute All flips the effective state of the other audio rows
			repaintRow(e)
		end
		applyAll()
	end
	-- ONE hit over the whole row: the row IS the button. A second hit inside the switch overlapped it and
	-- render order decided which took the click. `target` keeps the reaction on the switch; the hit is invisible.
	if not frame:IsA("GuiObject") then
		return
	end
	local switch = frame:FindFirstChild("Toggle")
	local hit = Instance.new("TextButton")
	hit.Name = "Hit"
	hit.Size = UDim2.fromScale(1, 1)
	hit.BackgroundTransparency = 1
	hit.Text = ""
	hit.ZIndex = topZIndex(frame) + 1
	hit.Parent = frame
	UIAnim.bindButton(hit, if switch and switch:IsA("GuiObject") then { target = switch } else nil)
	hit.Activated:Connect(flip)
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
			cancelCapture = Keybinds.capture(device.id, function(item, cleared)
				cancelCapture = nil
				if item then
					Keybinds.set(row.action, device.id, { item })
				elseif cleared then
					Keybinds.set(row.action, device.id, {}) -- Backspace/Delete: leave the action unbound
				end
				paintKeybind(frame, row) -- also restores the label when Escape cancels
				if item or cleared then
					UiSound.play(UiSound.TICK, 0.35, 1.3)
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
		player:SetAttribute(attrKey(row.pref), frac * sliderMax(row))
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

-- Dropdown list geometry. LIST_EDGE is how close to the panel edge the list may reach before it is
-- clamped and scrolled instead.
local LIST_GAP = 4
local LIST_EDGE = 8
local LIST_SCROLLBAR = 4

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

	-- Falls back to a plain frame if the authored example was never made: a missing template must not cost the control.
	local popup = if ddList then ddList:Clone() else Instance.new("Frame")
	popup.Name = "List"
	-- Measured, not AutomaticSize: the list must be clamped to the panel before a frame has drawn.
	popup.AutomaticSize = Enum.AutomaticSize.None
	popup.ZIndex = 61
	-- The prototype is parented under a rendering Frame and so ships hidden; the clone inherits that.
	popup.Visible = true
	if not ddList then
		popup.BackgroundColor3 = Color3.fromRGB(28, 32, 44)
		popup.BorderSizePixel = 0
		Instance.new("UICorner").Parent = popup
		Instance.new("UIListLayout").Parent = popup
	end
	local rp = root.AbsolutePosition
	local bp, bs = box.AbsolutePosition, box.AbsoluteSize
	-- The authored gap is Scale and would resolve against the height derived from it, so pin it to the content.
	local pillH = math.max(30, bs.Y)
	local popupLay = popup:FindFirstChildOfClass("UIListLayout")
	if popupLay and popupLay.Padding.Scale > 0 then
		popupLay.Padding = UDim.new(0, math.round(popupLay.Padding.Scale * pillH * #row.options))
	end
	local popupPad = popup:FindFirstChildOfClass("UIPadding")
	local gap = if popupLay then popupLay.Padding.Offset else 0
	local chrome = if popupPad then popupPad.PaddingTop.Offset + popupPad.PaddingBottom.Offset else 0
	local contentH = #row.options * pillH + math.max(#row.options - 1, 0) * gap + chrome

	-- The list is a Frame, not scrollable by itself, so a long one on a low row hung off the screen. Drop upward
	-- where the room is, clamp to it, and scroll whatever is left over.
	local topInRoot = bp.Y - rp.Y
	local below = root.AbsoluteSize.Y - (topInRoot + bs.Y + LIST_GAP) - LIST_EDGE
	local above = topInRoot - LIST_GAP - LIST_EDGE
	local dropDown = contentH <= below or below >= above
	local listH = math.max(math.min(contentH, if dropDown then below else above), pillH)
	-- The authored example is centre-anchored, so a clone put the list's MIDDLE under the box. Anchor to the edge.
	popup.AnchorPoint = Vector2.new(0, if dropDown then 0 else 1)
	popup.Position = UDim2.fromOffset(
		bp.X - rp.X,
		if dropDown then topInRoot + bs.Y + LIST_GAP else topInRoot - LIST_GAP)
	popup.Size = UDim2.fromOffset(bs.X, listH)

	-- Only when it overflows. The layout and padding MOVE into the scroller, or it lays the scroller out as an item.
	local itemParent: Instance = popup
	local scroll: ScrollingFrame? = nil
	if listH < contentH then
		local sf = Instance.new("ScrollingFrame")
		sf.Name = "Scroll"
		sf.BackgroundTransparency = 1
		sf.BorderSizePixel = 0
		sf.Size = UDim2.fromScale(1, 1)
		sf.ZIndex = 62
		sf.ClipsDescendants = true
		sf.ScrollingDirection = Enum.ScrollingDirection.Y
		sf.ScrollBarThickness = LIST_SCROLLBAR
		sf.ScrollBarImageTransparency = 0.4
		sf.CanvasSize = UDim2.fromOffset(0, contentH)
		sf.Parent = popup
		if popupLay then popupLay.Parent = sf end
		if popupPad then popupPad.Parent = sf end
		itemParent, scroll = sf, sf
	end

	local current = player:GetAttribute(attrKey(row.pref))
	if current == nil then
		current = row.default
	end
	local selected = 0
	for i, o in row.options do
		if o.value == current then
			selected = i
		end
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
			pill.Size = UDim2.new(1, 0, 0, pillH)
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
			plain.Size = UDim2.new(1, 0, 0, pillH)
			plain.BackgroundColor3 = Color3.fromRGB(44, 50, 68)
			plain.TextColor3 = Color3.fromRGB(235, 238, 245)
			plain.Font = Enum.Font.GothamMedium
			plain.TextScaled = true
			plain.Text = o.label
			Instance.new("UICorner").Parent = plain
			opt, hit = plain, plain
		end
		opt.ZIndex = 62
		opt.Parent = itemParent
		if ddItem then
			bindPillHover(opt, hit) -- colour, not scale
		else
			UIAnim.bindButton(hit)
		end
		hit.Activated:Connect(function()
			player:SetAttribute(attrKey(row.pref), o.value)
			setBoxLabel(o.label)
			applyAll()
			UiSound.play(UiSound.TICK, 0.3, 1.4)
			closePopup()
		end)
	end
	-- Open ON the current value rather than at the top: the option you are looking at is the one you
	-- are most likely changing, and a clamped list can otherwise open with it off-screen.
	if scroll and selected > 0 then
		local at = (selected - 1) * (pillH + gap)
		local sf = scroll :: ScrollingFrame
		sf.CanvasPosition = Vector2.new(0, math.clamp(at - (listH - pillH) / 2, 0, math.max(contentH - listH, 0)))
	end

	popup.Parent = layer
	layer.Parent = root
	activePopup = layer
	-- Unfolds FROM the box: with the top-left anchor set above, scaling up from 0.9 grows the list down
	-- and right out of the box's own corner, instead of sliding in as a finished block from nowhere.
	UIAnim.fadeTree(popup, 1, 0)
	UIAnim.punch(popup, 0.9)
	UIAnim.fadeTree(popup, 0, 0.12)
	UiSound.play(UiSound.TICK, 0.22, 1.25)
end

local function wireDropdown(frame: Instance, row: any)
	local switch = frame:FindFirstChild("Toggle") -- a dropdown row authored off the toggle art
	if switch and switch:IsA("GuiObject") then
		switch.Visible = false -- hidden, not destroyed: this is the designer's instance now
	end
	-- `box` stays what everything downstream measures against; setBoxLabel hides authored from fallback.
	local box: GuiObject
	local boxHit: GuiButton
	local setBoxLabel: (string) -> ()
	local authored = frame:FindFirstChild("DropdownBox")
	if authored and authored:IsA("GuiObject") then
		-- The authored pill ships its own TextButton: leaving it unbound is what made a click land on nothing.
		local pill = authored
		pill.Visible = true
		local hit = pill:FindFirstChild("Hit") or pill:FindFirstChildWhichIsA("TextButton")
		if not (hit and hit:IsA("GuiButton")) then
			local overlay = Instance.new("TextButton")
			overlay.Name = "Hit"
			overlay.Size = UDim2.fromScale(1, 1)
			overlay.BackgroundTransparency = 1
			overlay.Text = ""
			overlay.ZIndex = 20
			overlay.Parent = pill
			hit = overlay
		end
		box, boxHit = pill, hit :: GuiButton
		setBoxLabel = function(text: string)
			setItemLabel(pill, text)
		end
	elseif ddItem then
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
		pill.AnchorPoint = Vector2.new(1, 0.5)
		pill.Position = UDim2.new(1, -14, 0.5, 0)
		pill.Size = UDim2.new(0.34, 0, 0.55, 0)
		pill.ZIndex = 10
		pill.Parent = frame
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
		plain.AnchorPoint = Vector2.new(1, 0.5)
		plain.Position = UDim2.new(1, -14, 0.5, 0)
		plain.Size = UDim2.new(0.34, 0, 0.55, 0)
		plain.ZIndex = 10
		plain.Parent = frame
		box, boxHit = plain, plain
		setBoxLabel = function(text: string)
			plain.Text = text
		end
	end
	setBoxLabel(dropdownLabel(row))
	-- Pill art gets the tint-on-hover the list uses; the plain fallback is a real button, so it gets
	-- the standard press. Keyed off what `box` actually IS, not off whether a template happened to load.
	if box:IsA("GuiButton") then
		UIAnim.bindButton(boxHit)
	else
		bindPillHover(box, boxHit) -- matches the list it opens: tint, no scale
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
-- Attach behaviour to the rows SettingsLayout just built, once.
local function bindRows()
	local c = content
	if not c then
		return
	end
	table.clear(liveRows)
	table.clear(tabGroups)
	for tabIndex, tab in TABS do
		local group = c:FindFirstChild(tab.name)
		if not (group and group:IsA("Frame")) then
			warn(string.format("[Settings] tab group %q missing from Content", tab.name))
			continue
		end
		tabGroups[tabIndex] = group
		for _, row in (if tab.rowsFn then tab.rowsFn() else tab.rows) do
			local frame = group:FindFirstChild(row.inst)
			if not (frame and frame:IsA("Frame")) then
				warn(string.format("[Settings] row %q missing from Content.%s", tostring(row.inst), tab.name))
				continue
			end
			if row.disabled then
				-- Hidden AND unwired: nothing reads its pref, so a stale saved value cannot act. The
				-- list layout skips invisible children, so the tab closes up with no gap.
				frame.Visible = false
				continue
			end
			frame.Visible = true -- rows stay on inside their group; the GROUP is what a tab toggles
			if row.kind == "toggle" then
				wireToggle(frame, row)
			elseif row.kind == "slider" then
				wireSlider(frame, row)
			elseif row.kind == "keybind" then
				wireKeybind(frame, row)
			elseif row.kind == "dropdown" then
				wireDropdown(frame, row)
			end
			-- HScale is the authored height as a fraction of Content, an attribute because the Size itself is offset.
			local hs = frame:GetAttribute("HScale")
			table.insert(liveRows, {
				row = row,
				frame = frame,
				tab = tabIndex,
				hScale = if typeof(hs) == "number" then hs else frame.Size.Y.Scale,
			})
		end
	end
end

local function renderTab(index: number)
	if not content then
		return
	end
	activeTab = index
	closePopup(true) -- discarding with the tab, not dismissing
	stopCapture()
	if tabPainted then
		UiSound.play(UiSound.TICK, 0.3, 1.15) -- first paint rides Open()'s cue instead of doubling up
	end
	-- The underline fades rather than blinking, so it stays put and dissolves between tabs. Every layer under
	-- Line fades, not just Main: the tab also carries a Blur glow the old Visible toggle left switched on.
	local first = next(tabButtons) ~= nil and not tabPainted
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

	-- Rows are bound once; a tab switch only decides which are shown, and UIListLayout skips hidden children.
	-- The ability slot count is read HERE: the admin ">3 abilities" command widens it mid-session.
	local slots = SlotState.get()
	local shown: { any } = {}
	for i, g in tabGroups do
		g.Visible = i == index
	end
	for _, e in liveRows do
		local on = e.tab == index and (e.row.slot == nil or e.row.slot <= slots)
		-- Only slot-gated rows are touched individually; everything else rides its group's Visible,
		-- so a tab switch is four property writes rather than thirty-five.
		if e.row.slot ~= nil then
			e.frame.Visible = e.row.slot <= slots
		end
		if on then
			repaintRow(e, true)
			-- Hidden before it can draw: showing at full opacity for a frame before the fade takes
			-- hold is what made a tab switch read as a bad refresh.
			if not first then
				UIAnim.fadeTree(e.frame, 1, 0)
			end
			table.insert(shown, e)
		end
	end
	pinRowMetrics()
	content.CanvasPosition = Vector2.zero -- a tab switch should start at the top, not mid-scroll

	-- ONE fade, not a cascade: a stagger makes you wait to read a page you came here to change something on.
	-- FADE only, never scale or position -- these are UIListLayout children, so moving one reflows the rest.
	if not first then
		for _, e in shown do
			UIAnim.fadeTree(e.frame, 0, 0.13)
		end
	end
end

-- Hidden rather than skipped at build time: Role lands from the server after Init, so a gate flips live.
local function syncTabGates()
	local hidActive = false
	for i, tab in TABS do
		local btn = tabButtons[i]
		if not btn then
			continue
		end
		local on = tab.gate == nil or tab.gate()
		btn.Visible = on
		hidActive = hidActive or (not on and activeTab == i)
	end
	if hidActive then
		renderTab(1)
	end
end

local function buildTabs()
	if not tabStrip then
		return
	end
	for i, tab in TABS do
		-- Named for its category (Tab_Audio), not its slot, so reordering the strip in Studio can't
		-- silently repoint a tab. Its label is authored too -- nothing is written here.
		local btn = tabStrip:FindFirstChild("Tab_" .. tab.name)
		if not (btn and btn:IsA("Frame")) then
			-- A gated-off tab has no button by design (Drift exists only in Studio); the warning fired once per client.
			if tab.gate and not tab.gate() then
				continue
			end
			warn(string.format("[Settings] tab button %q missing from SelectionTab", "Tab_" .. tab.name))
			continue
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
		tabButtons[i] = btn
	end
	syncTabGates()
	-- Spare authored tab slots (Spare5/Spare6) are already hidden in Studio; belt-and-braces in case
	-- one gets switched back on while its category doesn't exist.
	for _, extra in tabStrip:GetChildren() do
		if extra:IsA("GuiObject") and extra.Name:match("^Spare%d+$") then
			extra.Visible = false
		end
	end
end

-- The garage owns the whole screen (its `showcase` context blanks every other HUD), and the gear lives
-- in the real topbar, which UI's exclusive pass can't reach — so it has to stand down itself.
local HIDE_GEAR_CONTEXTS = { "showcase" }
local gearIcon: any = nil
local gearSide = "Right"

local function syncGear()
	if not gearIcon then
		return
	end
	local hide = false
	for _, ctx in HIDE_GEAR_CONTEXTS do
		hide = hide or UI.contextActive(ctx)
	end
	gearIcon:setEnabled(not hide)
	if hide then
		MenuManager.close("Settings")
	end
	-- The match owns the top-right corner (the standings board starts at the top of the screen there),
	-- so the gear moves to the free left side rather than standing down.
	local side = if PlayerState.isMatch() then "Left" else "Right"
	if side ~= gearSide then
		gearSide = side
		gearIcon:align(side)
		gearIcon:setOrder(if side == "Left" then GEAR_LEFT_ORDER else GEAR_ORDER)
	end
end

-- Forced by TopbarPlus: IconImage already owns a UIScale the theme rewrites on every hover, so it takes the
-- ROTATION and the press-scale goes on IconSpot. Rotation is safe despite clipping -- 0.7 fits its diagonal.
local function bindGearMotion(icon: any)
	local click = icon:getInstance("ClickRegion") :: GuiButton?
	local spot = icon:getInstance("IconSpot") :: GuiObject?
	local image = icon:getInstance("IconImage") :: GuiObject?
	if not (click and spot and image) then
		return
	end
	UIAnim.bindButton(click, { hover = 1, press = 0.9, target = spot, spin = image })
end

-- Settings is a TopbarPlus icon in the real Roblox topbar (was a lone hand-placed gear ScreenGui).
-- oneClick = a momentary button (auto-deselects), so each press just toggles the panel.
local function registerGearButton()
	local icon = Icon.new()
	icon:setImage(GEAR_ICON)
	icon:setImageScale(GEAR_ICON_SCALE)
	-- No iconState -> applies to every state, so it can't shrink back on hover/select.
	icon:modifyTheme({
		{ "Widget", "MinimumWidth", GEAR_ICON_SIZE },
		{ "Widget", "MinimumHeight", GEAR_ICON_SIZE },
		{ "Widget", "DesiredWidth", GEAR_ICON_SIZE },
	})
	icon:setCaption("Settings")
	icon:align("Right")
	-- Explicit, because the gear now shares the right side with NetInfoController's ping readout and
	-- right-aligned icons order left to right — the higher order keeps the screen corner.
	icon:setOrder(GEAR_ORDER)
	icon:oneClick(true)
	icon.selected:Connect(SettingsController.Toggle)
	bindGearMotion(icon)
	gearIcon = icon
	UI.onChanged(syncGear)
	PlayerState.observe(syncGear) -- entering/leaving a match moves no context, only the zone
	syncGear()
end

-- Through MenuManager ("Settings" in the "panel" group); riseIn/sinkOut own root.Visible.
-- SharedUI sits at DisplayOrder 35, under the modal screens, so the gear opened this BEHIND the queue
-- picker and the end-of-race screen. Lift the container while open, hand the authored order back on close.
local SETTINGS_ORDER = 90
local container: ScreenGui? = nil
local baseOrder = 0

local function setRaised(on: boolean)
	if container then
		container.DisplayOrder = if on then SETTINGS_ORDER else baseOrder
	end
end

function SettingsController.Open()
	if not root then
		return
	end
	-- Only the tab you land on: renderTab repaints a group as it shows it, so repainting all seven here
	-- was ~70 rows of springs feeding art nobody can see.
	for _, e in liveRows do
		if e.tab == activeTab then
			repaintRow(e, true)
		end
	end
	setRaised(true)
	UIAnim.riseIn(root)
end

function SettingsController.Close()
	if not root then
		return
	end
	closePopup(true) -- the whole panel is leaving; no point animating a list inside it
	stopCapture() -- a cell left listening would eat the player's next keypress in the lobby
	UIAnim.sinkOut(root)
	task.delay(UIAnim.EXIT_TIME, function()
		if not MenuManager.isOpen("Settings") then
			setRaised(false)
		end
	end)
end

function SettingsController.Toggle()
	MenuManager.toggle("Settings")
end

function SettingsController:Init()
	SlotState.start() -- idempotent; the Controls tab needs the live slot count in the lobby too
	CameraFov.start() -- before the panel lookup: the FOV pref must hold even if the panel is missing

	local found = UI.wait("Settings", 10) :: Frame?
	if not (found and found:IsA("Frame")) then
		warn("[Settings] SharedUI.Settings missing; settings menu disabled")
		applyAll() -- still apply persisted prefs (audio/video/interface) on join
		return
	end
	root = found
	root.Visible = false
	container = root:FindFirstAncestorOfClass("ScreenGui")
	baseOrder = if container then container.DisplayOrder else 0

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
		roots = { root :: Instance },
		modal = true,
		-- Reachable from the topbar in every zone and it's an overlay, not somewhere you go — so you
		-- keep walking while it's open instead of being pinned in place to change the volume.
		freeze = false,
		setOpen = function(on)
			if on then
				SettingsController.Open()
			else
				SettingsController.Close()
			end
		end,
	})
	-- No HudScale: the panel sizes itself off its authored constraints, and a UIScale on top of that
	-- double-scales it (see docs/responsive-ui.md).

	-- Templates is the whole vocabulary: a prototype per row kind, plus the switch's endpoints and the popup.
	local tpl = root:FindFirstChild("Templates")
	if tpl then
		local onRow = tpl:FindFirstChild("ToggleOn")
		local offRow = tpl:FindFirstChild("ToggleOff")
		switchStates = UIAnim.switchStates(
			onRow and onRow:FindFirstChild("Toggle"),
			offRow and offRow:FindFirstChild("DisabledToggle")
		)
		local list = tpl:FindFirstChild("DropdownList")
		if list and list:IsA("Frame") then
			ddList = list:Clone()
			local proto = ddList:FindFirstChild("Item2") or ddList:FindFirstChild("Item1")
			ddItem = if proto and proto:IsA("Frame") then proto:Clone() else nil
			for _, c in ddList:GetChildren() do
				if c:IsA("GuiObject") then
					c:Destroy() -- keep the layout, drop the placeholder items
				end
			end
		end
	else
		warn("[Settings] Settings.Templates missing; switch + dropdown art unavailable")
	end
	SettingsLayout.build(content, tpl, TABS)
	DriftTuning.materialize(content, tabStrip) -- clones the Karts group, so it runs after the build
	bindRows()

	-- A UIPadding in OFFSET, never a computed CanvasSize: a ScrollingFrame's Scale children resolve against the
	-- CANVAS, so writing CanvasSize from the content size feeds back and the rows grow without bound.
	local pad = content:FindFirstChildOfClass("UIPadding") or Instance.new("UIPadding")
	pad.PaddingBottom = UDim.new(0, 28)
	pad.Parent = content

	buildTabs()
	registerGearButton()
end

-- The odds are the whole point of the joke; do not lower them to "test it".
local SURPRISE_ODDS = 10000
local SURPRISE_TIME = 0.9

local function playSurprise(icon: GuiObject?, home: number?, glow: ImageLabel?, lit: number?)
	if icon and home then
		UIAnim.tween(icon, TweenInfo.new(SURPRISE_TIME, Enum.EasingStyle.Quad, Enum.EasingDirection.InOut), {
			Rotation = home + 360,
		}, function()
			icon.Rotation = home -- back to the authored angle, so a second win starts from the same place
		end)
	end
	if glow and lit then
		glow.ImageTransparency = 1
		glow.Visible = true
		UIAnim.tween(
			glow,
			TweenInfo.new(SURPRISE_TIME / 2, Enum.EasingStyle.Quad, Enum.EasingDirection.Out, 0, true),
			{ ImageTransparency = lit },
			function()
				glow.Visible = false
				glow.ImageTransparency = lit
			end
		)
	end
end

-- The label carries the UIScale, so the press goes there, not on the invisible hit. Warns if renamed.
local function headerButton(name: string, opts: { surprise: boolean?, wobble: number? }?): GuiButton?
	local pill = pathTo(root, "Header", name) :: GuiObject?
	local hit = pill and pill:FindFirstChildWhichIsA("GuiButton")
	if not (pill and hit) then
		warn(string.format("[Settings] Header.%s missing its authored button", name))
		return nil
	end
	local glow = pill:FindFirstChild("Surprise")
	local lit = nil
	if glow and glow:IsA("ImageLabel") then
		lit = glow.ImageTransparency -- authored transparency IS the peak; it sits hidden until it wins
		glow.Visible = false
	else
		glow = nil
	end
	UIAnim.bindButton(hit, {
		target = pill,
		wobble = (opts or {}).wobble,
	})
	if (opts or {}).surprise then
		local icon = pill:FindFirstChild("Icon")
		icon = if icon and icon:IsA("GuiObject") then icon else nil
		local home = icon and icon.Rotation
		local busy = false
		hit.MouseEnter:Connect(function()
			if busy or UIAnim.isReduced() or math.random(SURPRISE_ODDS) ~= 1 then
				return
			end
			busy = true
			playSurprise(icon, home, glow, lit)
			task.delay(SURPRISE_TIME, function()
				busy = false
			end)
		end)
	end
	return hit
end

function SettingsController:Start()
	if not root then
		return
	end
	-- The X gets a poke-tilt on press; spinning a cross just reads as a stuck animation -- except on the
	-- rare surprise hover, where that is the joke.
	local exit = headerButton("Close", { wobble = 10, surprise = true })
	if exit then
		-- via MenuManager, so its open-state bookkeeping stays in sync
		exit.Activated:Connect(function()
			MenuManager.close("Settings")
		end)
	end

	-- RESET clears every stored pref and bind: the way out of a bind you cannot undo from the cell itself.
	local reset = headerButton("ResetAll")
	if reset then
		reset.Activated:Connect(function()
			stopCapture() -- a cell mid-capture would write its bind back on top of the reset
			for name in player:GetAttributes() do
				if isPrefAttr(name) then
					player:SetAttribute(name, nil)
				end
			end
			Keybinds.resetAll() -- clears its cache as well as the attributes
			applyAll()
			for _, e in liveRows do
				repaintRow(e, true)
			end
			UiSound.play(UiSound.TICK, 0.4, 1.1)
			-- Re-fade the visible tab so a reset lands as one sweep, and flash the button so a no-op press is acknowledged.
			-- Flash, not punch: the pill's UIScale belongs to bindButton, whose release would spring back over a pop.
			local pill = reset.Parent
			if pill and pill:IsA("GuiObject") then
				UIAnim.flash(pill)
			end
			for _, e in liveRows do
				if e.tab == activeTab and e.frame.Visible then
					UIAnim.fadeTree(e.frame, 1, 0)
					UIAnim.fadeTree(e.frame, 0, 0.18)
				end
			end
		end)
	end
	-- Both arrive from the server well after Init, and together they gate the Karts tab (a staff member
	-- with their tag hidden has Role cleared but RoleHidden set — see KartTuning.visible).
	player:GetAttributeChangedSignal("Role"):Connect(syncTabGates)
	player:GetAttributeChangedSignal("RoleHidden"):Connect(syncTabGates)
	syncTabGates()

	-- A rebind from any cell repaints the rest, so a key stolen from another action updates there too.
	Keybinds.onChanged(function()
		for _, e in liveRows do
			if e.row.kind == "keybind" then
				repaintRow(e)
			end
		end
	end)

	renderTab(1)
	applyAll() -- defaults immediately, so audio is never left at full while the profile is in flight

	-- OnReady rather than a wait, so the loader is never blocked on the network.
	DataController:OnReady(function()
		hydrateFromProfile()
		applyAll()
		for _, e in liveRows do
			repaintRow(e, true) -- the rows were built from defaults; show what was actually restored
		end
		-- Only start watching AFTER hydrating, or the hydrate's own SetAttribute calls would queue a
		-- save that writes the profile straight back over itself.
		player.AttributeChanged:Connect(function(name: string)
			if isPrefAttr(name) then
				queueSave()
			end
		end)
	end)
end

return SettingsController
