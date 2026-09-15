--@title: LightingController
--[[@description:
	Swaps the local Lighting between captured presets in ReplicatedStorage.Assets.Lightning:
	"OnKart" (training or an instanced match) vs "Lobby" (everything else), keyed off
	the local player's zone (Scripts/PlayerState) — the same source UIController drives the chrome from.
	Lighting is changed client-side so each player sees their own preset in a shared lobby.

	A preset folder holds a Settings ModuleScript ({ Captured, Scalars, Effects }) and, optionally,
	the real effect instances (Sky/Atmosphere/Clouds/post-process) you tune in Studio. The controller
	clones those instances if present, else builds them from Settings.Effects — so live-instance
	editing drives it, but it still works after the one-way src->place sync strips the instances.
	Scalars are the Lighting service's own props. No Captured preset = boot-time Lighting (a no-op).
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Lighting = game:GetService("Lighting")
local Players = game:GetService("Players")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Network = require(Shared:WaitForChild("Network"))
local Enums = require(Shared:WaitForChild("Enums"))
local MapConfig = require(ReplicatedStorage:WaitForChild("Config"):WaitForChild("MapConfig"))
local Zones = require(Shared:WaitForChild("Zones"))
local MatchLayer = require(Shared:WaitForChild("MatchLayer"))
local MatchScene = require(Shared:WaitForChild("MatchScene"))
local PlayerState = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("PlayerState"))
local PerfMode = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("PerfMode"))
local InputMode = require(script.Parent.Parent:WaitForChild("Shared"):WaitForChild("InputMode"))

local TRANSITION_TIME = 0.6

-- Disabled wholesale in perf mode. ColorCorrection is NOT here: it costs nearly nothing and it carries
-- the art direction (every preset leans on its saturation/contrast), so cutting it makes the game look
-- broken rather than cheap. Bloom isn't either, for the same reason -- killing every bloom in Lighting
-- flattens the highlights and the scene reads washed out; the phones that actually need the fill rate
-- already sit at zero intensity via bloomTarget. BlurEffect: the menus own that one.
local PERF_HEAVY_FX = {
	SunRaysEffect = true,
	DepthOfFieldEffect = true,
}

-- The showroom's own look, used from whichever door the player came through -- the lobby, training, or
-- a shop card deep-linking into it. Presets are DATA: capture one into Assets.Lightning as "Garage"
-- and the room lights itself with it. There is none in the place today, which is why the garage has
-- only ever been the lobby at night with the bloom pulled down.
local GARAGE_PRESET = "Garage"

-- The fallback, for as long as no Garage preset exists. The garage is a lit room full of glossy
-- bodywork and the lobby's bloom blows the highlights out on it, so the lobby preset is reused with
-- this one value overridden -- applied separately, because applyPreset no-ops on an unchanged name.
-- A real preset carries its own bloom and this stands down.
local GARAGE_BLOOM = 0.1

-- Bloom is per-pixel fill rate, which is exactly what a phone has none of, and the map presets' 1.0
-- washes the screen out at phone resolution anyway. Held at zero on touch for every preset, whatever
-- the perf-mode toggle says -- perf mode is the player's choice, this is the device's.
local function bloomTarget(preset: number?): number?
	if InputMode.isTouchDevice() then
		return 0
	end
	return preset
end

-- Atmosphere is a full-frame per-pixel pass and Haze is the half of it that reads as a soft wash
-- rather than as depth. The lobby presets ship Haze ~2 / Glare ~5, tuned at desktop resolution; a
-- phone renders the 3D buffer below native and upscales, so that wash lands on top of an already
-- soft image and the whole game reads as out of focus. Clamped -- never raised -- so a preset that
-- already sits under these keeps its own look. Device rule, like bloomTarget: this is what the
-- hardware needs, not what the perf-mode toggle asked for.
local TOUCH_ATMOSPHERE = { Density = 0.1, Haze = 0, Glare = 0 }
local NO_ATMOSPHERE = { Density = 0, Haze = 0, Glare = 0 }

-- Staff override of the clamp, from Settings > Karts (see KartTuning.ROWS). "preset" is the whole
-- point of the row: the clamp only ever fires on a phone, so judging it means seeing both looks on
-- the phone. Absent = auto = the device rule.
local ATMOSPHERE_PREF = "Setting_Atmosphere"

-- What the ACTIVE preset asked for, captured before the clamp writes over it, so switching the row
-- back to "preset" restores the authored numbers instead of whatever the clamp left behind. Cleared
-- on every preset swap: applyPreset rebuilds the Atmosphere instance from scratch.
local presetAtmos: { [string]: number }? = nil

local function atmosphereCeilings(): { [string]: number }?
	local mode = Players.LocalPlayer:GetAttribute(ATMOSPHERE_PREF)
	if mode == "preset" then
		return nil
	elseif mode == "off" then
		return NO_ATMOSPHERE
	end
	return if InputMode.isTouchDevice() then TOUCH_ATMOSPHERE else nil
end

local function applyAtmosphere()
	local atmos = Lighting:FindFirstChildOfClass("Atmosphere")
	if not atmos then
		presetAtmos = nil
		return
	end
	local authored = presetAtmos
	if not authored then
		authored = { Density = atmos.Density, Haze = atmos.Haze, Glare = atmos.Glare }
		presetAtmos = authored
	end
	local ceilings = atmosphereCeilings()
	for prop, value in authored do
		local ceiling = ceilings and ceilings[prop]
		;(atmos :: any)[prop] = if ceiling and value > ceiling then ceiling else value
	end
end

-- Lobby only: alternate the night ("Lobby") and day ("LobbyDay") presets on this period. Phased off
-- server time so everyone in a server sees the same half of the cycle.
local LOBBY_PHASE_SECONDS = 8 * 60
local LOBBY_DAY_PRESET = "LobbyDay"

-- Admin override of the lobby cycle ("day" / "night"; absent = follow the clock). Written by
-- AdminActions.setLobbyLighting as a ReplicatedStorage attribute, so a mid-override join still sees it.
local LOBBY_LIGHTING_ATTR = "LobbyLighting"

-- Per-player choice from the settings panel's Video tab ("auto" = follow the clock, "day", "night").
-- The whole swap is already client-side, so this is just one more voice picking the local preset.
local LOBBY_TIME_PREF = "Setting_LobbyTime"

-- Settings > Video quality dropdown ("low" / "medium" / "high"). Only "low" gives up shadows.
local QUALITY_PREF = "Setting_Quality"

local SCALAR_KEYS = {
	"Ambient", "OutdoorAmbient", "Brightness", "ColorShift_Bottom", "ColorShift_Top",
	"EnvironmentDiffuseScale", "EnvironmentSpecularScale", "ExposureCompensation",
	"ShadowSoftness", "ClockTime", "GeographicLatitude", "FogColor", "FogStart", "FogEnd",
}
local SHADOW_KEY = "GlobalShadows" -- can't be tweened, and has a second voice; see applyShadows

local LightingController = {}

local presets: Instance? = nil
local parked: Folder = nil
local baselineScalars: { [string]: any } = {}
local baselineEffects: { Instance } = {}
local applied: { Instance } = {}
local current: string? = nil
local scalarTween: Tween? = nil
-- The bloom the ACTIVE preset asked for, so leaving the garage restores the right number whether the
-- lobby is on its day or night look.
local presetBloom: number? = nil
local bloomTween: Tween? = nil
-- True while a match is running (map vote onward); flips the whole flow to the OnKart look even
-- though the player is still standing in the lobby without a MatchId yet.
local matchActive = false
-- True while spectating a match from the lobby: the camera is on the arena, so it wants the OnKart
-- look too even though the local player has no match of their own. Driven by MatchSpectateController.
local spectateActive = false
-- The active match map (from RoundPhase payloads, Selection onward); lets a map opt into its own
-- captured Lighting via MapConfig.LightingPreset. nil = no specific map -> the generic OnKart look.
local currentMapName: string? = nil

local function isEffect(inst: Instance): boolean
	return inst:IsA("Sky") or inst:IsA("Atmosphere") or inst:IsA("Clouds") or inst:IsA("PostEffect")
end

local function effectChildren(folder: Instance): { Instance }
	local out = {}
	for _, child in folder:GetChildren() do
		if isEffect(child) then
			table.insert(out, child)
		end
	end
	return out
end

local function settingsOf(folder: Instance): { [string]: any }?
	local module = folder:FindFirstChild("Settings")
	if module and module:IsA("ModuleScript") then
		local ok, result = pcall(require, module)
		if ok and type(result) == "table" and result.Captured == true then
			return result
		end
	end
	return nil
end

-- Shadows have two voices -- the preset (art) and the Quality row -- and applyScalars rewrites the
-- property on every preset swap, so resolving them anywhere else lasts until the next zone change.
-- Perf mode is deliberately NOT a voice: with no shadows every surface takes the full sun, so the
-- screen reads blown out rather than cheap, and shadow maps are not what a phone is short of.
local presetShadows = true

local function applyShadows()
	Lighting.GlobalShadows = presetShadows and Players.LocalPlayer:GetAttribute(QUALITY_PREF) ~= "low"
end

local function applyScalars(source: { [string]: any })
	local goal = {}
	for _, key in SCALAR_KEYS do
		if source[key] ~= nil then
			goal[key] = source[key]
		end
	end
	if source[SHADOW_KEY] ~= nil then
		presetShadows = source[SHADOW_KEY] == true
	end
	applyShadows()
	if next(goal) then
		-- Cancel the in-flight tween first. Two transitions inside TRANSITION_TIME (lobby -> garage ->
		-- lobby is easily that fast) otherwise leave two tweens writing the same properties, which
		-- reads as a flicker and can settle on the older target.
		if scalarTween then
			scalarTween:Cancel()
		end
		scalarTween = TweenService:Create(Lighting, TweenInfo.new(TRANSITION_TIME), goal)
		scalarTween:Play()
	end
end

local function parkBaseline()
	for _, inst in baselineEffects do
		if inst.Parent == Lighting then
			inst.Parent = parked
		end
	end
end

local function restoreBaseline()
	for _, inst in baselineEffects do
		if inst.Parent ~= Lighting then
			inst.Parent = Lighting
		end
	end
end

local function applyPreset(name: string)
	if current == name or not presets then
		return
	end

	current = name

	-- A missing preset is expected (not every zone's look has been captured yet) and falls through to
	-- restoreBaseline below, which is the right result: the neutral lobby look, not the last zone's.
	local folder = presets:FindFirstChild(name)
	local settings = folder and settingsOf(folder)
	local instances = if folder then effectChildren(folder) else {}
	local data = settings and settings.Effects or {}

	for _, inst in applied do
		inst:Destroy()
	end
	table.clear(applied)

	if #instances > 0 then
		parkBaseline()
		for _, source in instances do
			local clone = source:Clone()
			clone.Parent = Lighting
			table.insert(applied, clone)
		end
	elseif #data > 0 then
		parkBaseline()
		for _, def in data do
			local inst = Instance.new(def.ClassName)
			for prop, value in def.Props or {} do
				(inst :: any)[prop] = value
			end
			inst.Parent = Lighting
			table.insert(applied, inst)
		end
	else
		restoreBaseline()
	end

	applyScalars(settings and settings.Scalars or baselineScalars)

	local bloom = Lighting:FindFirstChildOfClass("BloomEffect")
	presetBloom = bloom and bloom.Intensity or nil
	if bloom then
		bloom.Intensity = bloomTarget(bloom.Intensity) or bloom.Intensity
	end
	presetAtmos = nil
	applyAtmosphere()
end

-- The FLAG, not the zone: the garage is reachable from training too, and there Training outranks
-- Garage in ZoneService's recompute (see Zones.allowsGarage) -- so the zone stays Training with only
-- InGarage set, and a zone test would dim the lobby route and miss the training one.
local function garageOpen(): boolean
	return Players.LocalPlayer:GetAttribute(Zones.GARAGE_ATTR) == true
end

-- nil when the place ships no Garage preset, which is what puts the room back on the lobby's.
local function garagePreset(): string?
	return if presets and presets:FindFirstChild(GARAGE_PRESET) then GARAGE_PRESET else nil
end

local function applyGarageBloom()
	local bloom = Lighting:FindFirstChildOfClass("BloomEffect")
	if not bloom then
		return
	end
	-- Only while the garage is borrowing the lobby's preset. A Garage preset was captured with the
	-- bloom its author wanted, and overriding that would be this file arguing with the art.
	local override = garageOpen() and not garagePreset()
	local target = bloomTarget(if override then GARAGE_BLOOM else presetBloom)
	if not target or math.abs(bloom.Intensity - target) < 0.001 then
		return
	end
	if bloomTween then
		bloomTween:Cancel()
	end
	bloomTween = TweenService:Create(bloom, TweenInfo.new(TRANSITION_TIME), { Intensity = target })
	bloomTween:Play()
end

local function lobbyPreset(): string
	-- The garage is lit for the night look it was built against, so it sits out the cycle. The FLAG
	-- again, not isGarage(): the training route never leaves the Training zone.
	if garageOpen() or not presets or not presets:FindFirstChild(LOBBY_DAY_PRESET) then
		return "Lobby"
	end
	-- Device rule, like bloomTarget: the night preset reads as mud at phone resolution, so a phone
	-- never runs the cycle, the admin override, or the player's own row.
	if InputMode.isTouchDevice() then
		return LOBBY_DAY_PRESET
	end
	-- An admin override outranks the player's setting: it is deliberate, temporary and server-wide,
	-- so an event look isn't invisible to whoever pinned their lobby to day.
	local forced = ReplicatedStorage:GetAttribute(LOBBY_LIGHTING_ATTR)
	if forced ~= "day" and forced ~= "night" then
		forced = Players.LocalPlayer:GetAttribute(LOBBY_TIME_PREF)
	end
	if forced == "day" then
		return LOBBY_DAY_PRESET
	elseif forced == "night" then
		return "Lobby"
	end
	local isDay = math.floor(workspace:GetServerTimeNow() / LOBBY_PHASE_SECONDS) % 2 == 1
	return if isDay then LOBBY_DAY_PRESET else "Lobby"
end

-- Free roam (/cruise) is the training STATE, but the player is standing in the lobby: swapping to the
-- arena look would relight the lobby around them.
local function isCruising(): boolean
	return Players.LocalPlayer:GetAttribute(Zones.CRUISE_ATTR) == true
end

-- The scene's Map attribute is replicated state, so a missed or cleared phase packet cannot lose the map.
local function activeMapName(): string?
	local layer = MatchLayer.perceivedLayer(Players.LocalPlayer)
	local scene = if MatchLayer.isMatch(layer) then MatchScene.scene(layer) else nil
	local map = scene and scene:GetAttribute("Map")
	return if typeof(map) == "string" and map ~= "" then map else currentMapName
end

local function resolve(): string
	-- The showroom is the same room whichever door you came through, so it gets the same light. Opened
	-- from training this used to fall through to OnKart: the arena look on the podium, and the garage's
	-- bloom override applied on top of a preset it was never measured against.
	if garageOpen() then
		return garagePreset() or lobbyPreset()
	end
	if (PlayerState.isLobby() or isCruising()) and not matchActive and not spectateActive then
		return lobbyPreset()
	end
	local mapName = activeMapName()
	if mapName and presets then
		local cfg = MapConfig.Get(mapName)
		local preset = cfg and cfg.LightingPreset
		if preset and presets:FindFirstChild(preset) then
			return preset
		end
	end
	return "OnKart"
end

-- Exactly what we switched off, so turning perf mode back on restores the preset's own answer rather
-- than lighting up an effect the designer shipped disabled (several presets ship DoF off).
local perfDisabled: { Instance } = {}

local function applyPerfPostFx()
	for _, inst in perfDisabled do
		if inst.Parent then
			(inst :: any).Enabled = true
		end
	end
	table.clear(perfDisabled)
	if not PerfMode.on() then
		return
	end
	for _, inst in Lighting:GetChildren() do
		if PERF_HEAVY_FX[inst.ClassName] and (inst :: any).Enabled then
			(inst :: any).Enabled = false
			table.insert(perfDisabled, inst)
		end
	end
end

local function sync()
	applyPreset(resolve())
	applyGarageBloom()
	-- After the preset, always: applyPreset rebuilds these instances from scratch on every zone
	-- change, so a strip done once at boot lasts until the first swap.
	applyPerfPostFx()
end

local lastZone: string? = nil

-- An in-lobby match ends by clearing MatchId, and the closing Intermission can miss you entirely (leave
-- the win screen and you're off the match roster before it is sent) -- so arena -> lobby is itself the
-- end of the match. Zone-gated, not attribute-gated: in the dedicated match place nobody carries a
-- MatchId, the zone never reaches Match, and the phase flag stays the only authority there.
local function onZoneChanged()
	local zone = PlayerState.get()
	local left = lastZone == Zones.Zone.Match or lastZone == Zones.Zone.Spectate
	lastZone = zone
	if left and Zones.isLobbySide(zone) then
		matchActive = false
		currentMapName = nil
	end
	sync()
end

-- Spectating a match from the lobby wants the OnKart (arena) look even though the local player has no
-- MatchId. MatchSpectateController toggles this on begin/stop.
--- Is a preset blend still in flight? The transition cover asks before it wipes: the blend only starts
--- when the zone changes, so a cover that lifts on "the kart is placed" alone shows the player the OLD
--- lighting and lets them watch it change. A clock cannot answer this -- the blend starts at whatever
--- moment the zone write lands, not when the arrival did.
function LightingController.isSettling(): boolean
	-- NOT JUST THE TWEEN. The swap only STARTS when the zone write lands, which can be after the move
	-- the cover is hiding -- so asking "is a tween playing" answered false right up until the blend
	-- began, and the player watched the lighting change after the screen had already wiped.
	-- `current ~= resolve()` is "the preset for where I am NOW has not even been applied yet", which is
	-- the half that was missing.
	if current ~= resolve() then
		return true
	end
	local scalar = scalarTween
	local bloomT = bloomTween
	return (scalar ~= nil and scalar.PlaybackState == Enum.PlaybackState.Playing)
		or (bloomT ~= nil and bloomT.PlaybackState == Enum.PlaybackState.Playing)
end

function LightingController.setSpectating(active: boolean)
	if spectateActive == active then
		return
	end
	spectateActive = active
	sync()
end

-- The match flow (Voting → … → PostRace) uses the OnKart look; Intermission drops back to the
-- lobby look. RoundPhase already reaches this client via the other controllers' sync requests, so
-- we just piggyback on it — no request of our own (which would pull the lobby server's Intermission).
local function onRoundPhase(payload: any)
	if type(payload) ~= "table" then
		return
	end
	matchActive = payload.phase ~= nil and payload.phase ~= Enums.Phase.Intermission
	local mapName = if type(payload.data) == "table" then payload.data.mapName else nil
	if not matchActive then
		currentMapName = nil
	elseif type(mapName) == "string" and mapName ~= "" then
		currentMapName = mapName
	end
	sync()
end

function LightingController:Init()
	local assets = ReplicatedStorage:WaitForChild("Assets", 10)
	presets = assets and assets:WaitForChild("Lightning", 10)

	parked = Instance.new("Folder")
	parked.Name = "LightingParked"
	parked.Parent = ReplicatedStorage

	for _, key in SCALAR_KEYS do
		baselineScalars[key] = (Lighting :: any)[key]
	end
	baselineScalars[SHADOW_KEY] = Lighting.GlobalShadows
	for _, child in Lighting:GetChildren() do
		if isEffect(child) then
			table.insert(baselineEffects, child)
		end
	end
end

function LightingController:Start()
	if not presets then
		warn("[LightingController] Assets.Lightning missing; lighting swap disabled")
		return
	end
	lastZone = PlayerState.get()
	PlayerState.Changed:Connect(onZoneChanged)
	ReplicatedStorage:GetAttributeChangedSignal(LOBBY_LIGHTING_ATTR):Connect(sync)
	-- Fires both when the player picks an option and when the saved profile hydrates on join.
	Players.LocalPlayer:GetAttributeChangedSignal(LOBBY_TIME_PREF):Connect(sync)
	Players.LocalPlayer:GetAttributeChangedSignal(QUALITY_PREF):Connect(applyShadows)
	-- Not sync() either: the preset is unchanged, this only re-decides the clamp over it.
	Players.LocalPlayer:GetAttributeChangedSignal(ATMOSPHERE_PREF):Connect(applyAtmosphere)
	Players.LocalPlayer:GetAttributeChangedSignal(Zones.CRUISE_ATTR):Connect(sync)
	-- Opening the garage from training never changes the zone, so PlayerState.Changed alone would
	-- never fire for that route.
	Players.LocalPlayer:GetAttributeChangedSignal(Zones.GARAGE_ATTR):Connect(sync)
	-- Not sync(): the preset hasn't changed, only whether we're allowed to run its expensive half.
	PerfMode.onChanged(applyPerfPostFx)
	Network.onClient("RoundPhase", onRoundPhase)
	task.spawn(function()
		while true do
			local elapsed = workspace:GetServerTimeNow() % LOBBY_PHASE_SECONDS
			-- Overshoot the boundary; waking a hair early would resolve the same half and then idle
			-- through the whole next period.
			task.wait(LOBBY_PHASE_SECONDS - elapsed + 0.1)
			sync()
		end
	end)
	sync()
end

return LightingController
