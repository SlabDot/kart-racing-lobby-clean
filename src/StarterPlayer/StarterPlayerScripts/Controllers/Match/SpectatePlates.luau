--!strict
--@title: SpectatePlates
--[[@description:
	ADMIN. While you are spectating, every kart in the match you are watching wears a plate: who is
	driving it (and whether that is a bot), where they are in the race, what their ability bar is
	holding, and — for a first-timer — which lesson the coach has them on. Plus a corner readout
	naming the match, its mode, its phase and your spectate filter.

	The lobby half of this already exists (Controllers/Tutorial/OnboardingDebug, over players standing
	in the lobby); this is the same idea over people who are RACING, which is where the interesting
	half of onboarding happens now that a first race runs in this server. Both share the one switch:
	Settings > Karts > Onboarding Plates, which these default to ON for — you are spectating, so the
	data is the reason you are here — and only an explicit OFF takes them down.

	The live half rides replicated kart attributes and no remotes at all (see docs/spectator-data-channel
	terms: a spectator receives no match remotes). The onboarding half comes from LobbyGuideService's
	roster remote, which re-checks admin server-side; the IsAdmin read here only stops a non-admin
	bothering to ask.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local MatchLayer = Import("Scripts/MatchLayer")
local MatchScene = Import("Scripts/MatchScene")
local DisplayName = Import("Scripts/DisplayName")
local Network = Import("Scripts/Network")
local Transitions = Import("Transitions")

local SpectatePlates = {}

local player = Players.LocalPlayer
local SETTING = "Setting_OnboardingPlates"
local ROSTER_REMOTE = "OnboardingRoster"
local LIVE_INTERVAL = 0.2
local ROSTER_INTERVAL = 2

local WHITE = Color3.fromRGB(255, 255, 255)
local DIM = Color3.fromRGB(190, 195, 205)
local READY = Color3.fromRGB(120, 235, 130)
local COOLING = Color3.fromRGB(255, 196, 64)
local COACH = Color3.fromRGB(120, 200, 255)

local active = false
local liveConn: RBXScriptConnection? = nil
local watching = false -- the Spectate zone is current; the switches below can flip while it is not
local plates: { [number]: BillboardGui } = {}
local roster: { [string]: any } = {}
local readout: TextLabel? = nil

local function clearPlates()
	for id, plate in plates do
		plate:Destroy()
		plates[id] = nil
	end
end

local function line(parent: Instance, order: number, height: number): TextLabel
	local label = Instance.new("TextLabel")
	label.BackgroundTransparency = 1
	label.Size = UDim2.fromScale(1, height)
	label.LayoutOrder = order
	label.Font = Enum.Font.GothamBold
	label.TextScaled = true
	label.TextStrokeTransparency = 0.4
	label.TextColor3 = WHITE
	label.Name = "L" .. order
	label.Parent = parent
	return label
end

-- One plate per racer, rebuilt only when the part it hangs off changes: a mid-race respawn builds a
-- whole new kart Model, so the adornee is the identity here, not the owner id.
local function plateFor(ownerId: number, body: BasePart): BillboardGui
	local existing = plates[ownerId]
	if existing then
		if existing.Adornee == body then
			return existing
		end
		existing:Destroy()
	end
	local plate = Instance.new("BillboardGui")
	plate.Name = "SpectatePlate"
	plate.Adornee = body
	plate.Size = UDim2.fromScale(11, 4)
	plate.StudsOffsetWorldSpace = Vector3.new(0, 6, 0)
	plate.AlwaysOnTop = true
	plate.MaxDistance = 600
	plate.ResetOnSpawn = false
	plate.Parent = player:WaitForChild("PlayerGui")
	local list = Instance.new("UIListLayout")
	list.SortOrder = Enum.SortOrder.LayoutOrder
	list.Parent = plate
	for i = 1, 4 do
		line(plate, i, if i == 1 then 0.3 else 0.23)
	end
	plates[ownerId] = plate
	return plate
end

local function labelAt(plate: BillboardGui, order: number): TextLabel
	return plate:FindFirstChild("L" .. order) :: TextLabel
end

local function num(kart: Instance, name: string): number?
	return tonumber(kart:GetAttribute(name))
end

-- "Q Nitro 4.2s" per slot. Cd*Until is a SERVER time, which is the only clock both machines agree on.
local SLOT_KEYS = { "Q", "E", "F" }
local function abilityText(kart: Instance): (string, Color3)
	local now = workspace:GetServerTimeNow()
	local parts: { string } = {}
	local cooling = false
	for i = 1, 3 do
		local id = kart:GetAttribute("Ability" .. i)
		if typeof(id) ~= "string" or id == "" then
			continue
		end
		local until_ = num(kart, "Cd" .. i .. "Until") or 0
		local left = until_ - now
		if left > 0 then
			cooling = true
			table.insert(parts, string.format("%s %s %.0fs", SLOT_KEYS[i], id, left))
		else
			table.insert(parts, string.format("%s %s", SLOT_KEYS[i], id))
		end
	end
	if #parts == 0 then
		return "no abilities", DIM
	end
	return table.concat(parts, "  "), if cooling then COOLING else READY
end

local function raceText(kart: Instance): string
	local place = num(kart, "Place")
	local lap = num(kart, "Lap")
	local speed = num(kart, "Speed")
	local ping = num(kart, "Ping")
	local bits = {
		if place then string.format("P%d", place) else "P-",
		string.format("lap %d", lap or 0),
		string.format("%d sp", math.round(speed or 0)),
	}
	if ping then
		table.insert(bits, string.format("%dms", math.round(ping)))
	end
	if kart:GetAttribute("ShieldActive") == true then
		table.insert(bits, "SHIELD")
	end
	if kart:GetAttribute("BoostActive") == true then
		table.insert(bits, "BOOST")
	end
	return table.concat(bits, "  ")
end

-- The onboarding line: the coach's own lesson while they are being taught, the roster's stage once
-- they are not. A bot has no row and gets the kart id instead, which is the only thing about it worth
-- reading at a glance.
local function coachText(ownerId: number, kart: Instance): (string, Color3)
	if ownerId < 0 then
		local kartId = kart:GetAttribute("KartId")
		return string.format("BOT  ·  %s", if typeof(kartId) == "string" then kartId else "?"), DIM
	end
	local row = roster[tostring(ownerId)]
	if typeof(row) ~= "table" then
		return "", DIM
	end
	if typeof(row.lesson) == "string" then
		return row.lesson, COACH
	end
	return string.format("%s  ·  %d Volts", tostring(row.stage), tonumber(row.volts) or 0), DIM
end

local function drawReadout(layer: string)
	local label = readout
	if not label then
		return
	end
	local root = workspace:FindFirstChild(MatchScene.MATCHES_ROOT)
	local scene = root and root:FindFirstChild(layer)
	local mode = scene and scene:GetAttribute("Mode")
	local phase = scene and scene:GetAttribute("Phase")
	local filter = player:GetAttribute("SpectateFilter")
	label.Text = string.format("WATCHING %s  ·  %s  ·  %s  ·  filter: %s", layer,
		if typeof(mode) == "string" then mode else "?",
		if typeof(phase) == "string" then phase else "?",
		if typeof(filter) == "string" then filter else "every match")
end

local function draw()
	local layer = player:GetAttribute(MatchLayer.VIEW_ATTR)
	layer = if typeof(layer) == "string" then layer else ""
	if not MatchLayer.isMatch(layer) then
		clearPlates()
		return
	end
	drawReadout(layer)

	local karts = MatchScene.kartsFolder(layer)
	if not karts then
		return -- the match is pinned but its karts have not streamed in yet
	end
	local seen: { [number]: boolean } = {}
	for _, kart in karts:GetChildren() do
		local ownerId = kart:GetAttribute("OwnerUserId")
		local body = kart:FindFirstChild("Body")
		if typeof(ownerId) ~= "number" or not (body and body:IsA("BasePart")) then
			continue
		end
		seen[ownerId] = true
		local plate = plateFor(ownerId, body :: BasePart)
		local display, handle = DisplayName.forKart(kart)
		labelAt(plate, 1).Text = string.format("%s %s", display or "Racer", if handle then DisplayName.user(handle) else "")
		labelAt(plate, 2).Text = raceText(kart)
		local abilities, abilityColour = abilityText(kart)
		local third = labelAt(plate, 3)
		third.Text = abilities
		third.TextColor3 = abilityColour
		local coach, coachColour = coachText(ownerId, kart)
		local fourth = labelAt(plate, 4)
		fourth.Text = coach
		fourth.TextColor3 = coachColour
	end
	for id, plate in plates do
		if not seen[id] then
			plate:Destroy()
			plates[id] = nil
		end
	end
end

-- Two clocks, because the two halves cost very different amounts: the kart attributes are already on
-- this machine, the roster is a round trip to the server.
local function run()
	local liveAcc, rosterAcc = 0, ROSTER_INTERVAL
	liveConn = RunService.Heartbeat:Connect(function(dt)
		rosterAcc += dt
		if rosterAcc >= ROSTER_INTERVAL then
			rosterAcc = 0
			task.spawn(function()
				local ok, rows = Network.invoke(ROSTER_REMOTE)
				if ok and typeof(rows) == "table" then
					roster = rows
				end
			end)
		end
		liveAcc += dt
		if liveAcc >= LIVE_INTERVAL then
			liveAcc = 0
			draw()
		end
	end)
end

-- Default ON: you are spectating, so the numbers are what you came for. Only an explicit OFF on the
-- settings row (the same one the lobby plates read) takes them down.
local function wanted(): boolean
	return player:GetAttribute("IsAdmin") == true and player:GetAttribute(SETTING) ~= false
end

local function stop()
	active = false
	if liveConn then
		liveConn:Disconnect()
		liveConn = nil
	end
	clearPlates()
	if readout then
		readout.Visible = false
	end
end

local function start()
	if active or not watching or not wanted() then
		return
	end
	active = true
	if readout then
		readout.Visible = true
	end
	run()
end

local function buildReadout()
	local screen = Instance.new("ScreenGui")
	screen.Name = "SpectatePlatesReadout"
	screen.ResetOnSpawn = false
	screen.IgnoreGuiInset = true
	screen.DisplayOrder = 20
	screen.Enabled = true
	screen.Parent = player:WaitForChild("PlayerGui")
	local label = Instance.new("TextLabel")
	label.BackgroundTransparency = 0.45
	label.BackgroundColor3 = Color3.fromRGB(0, 0, 0)
	label.Size = UDim2.new(0, 520, 0, 26)
	label.Position = UDim2.new(0.5, -260, 0, 6)
	label.Font = Enum.Font.GothamBold
	label.TextSize = 15
	label.TextColor3 = WHITE
	label.Text = ""
	label.Visible = false
	label.Parent = screen
	readout = label
end

function SpectatePlates:Init() end

function SpectatePlates:Start()
	buildReadout()

	Transitions.register("SpectatePlates", {
		zones = { Transitions.Zone.Spectate },
		enter = function()
			watching = true
			start()
		end,
		exit = function()
			watching = false
			stop()
		end,
		audit = function()
			return if next(plates) then "plates left over a match nobody is watching" else nil
		end,
	})

	-- Both switches can land after the zone did: IsAdmin is stamped on join, and the settings row
	-- hydrates with the profile.
	player:GetAttributeChangedSignal("IsAdmin"):Connect(function()
		if wanted() then
			start()
		else
			stop()
		end
	end)
	player:GetAttributeChangedSignal(SETTING):Connect(function()
		if wanted() then
			start()
		else
			stop()
		end
	end)
end

return SpectatePlates
