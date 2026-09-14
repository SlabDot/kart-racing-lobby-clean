--!strict
--@title: ContactDebug
--[[@description:
	Toggled by workspace.Kart_ContactDebug (Settings > Karts). Fades every kart and draws each hitbox three
	ways: where the kart is drawn, where our resolver collides with it, and (admins) where the server judges hits.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Controllers = script:FindFirstAncestor("Controllers")
local Import = require(Controllers.Shared.Import)
local RemoteContactProvider = Import("RemoteContactProvider")
local BotRiderController = Import("BotRiderController")
local Network = require(ReplicatedStorage.Scripts.Network)
local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)
local MathUtil = require(ReplicatedStorage.Scripts.Kart.Util.MathUtil)

local ContactDebug = {}

local ATTR = "Kart_ContactDebug"
local REMOTE = "KartContactDebug"
local KART_LTM = 0.6
local FADE_EVERY = 1
local READOUT_EVERY = 0.25
local SERVER_STALE = 0.5

local COLOR_DRAWN = Color3.fromRGB(90, 230, 120)
local COLOR_CONTACT = Color3.fromRGB(255, 210, 60)
local COLOR_GHOST = Color3.fromRGB(150, 150, 150)
local COLOR_SERVER = Color3.fromRGB(255, 70, 70)
local COLOR_OWN = Color3.fromRGB(80, 160, 255)
local COLOR_REWIND = Color3.fromRGB(200, 90, 255)

local gui: ScreenGui? = nil
local readout: TextLabel? = nil
local folder: Folder? = nil
local render: RBXScriptConnection? = nil

local pools: { [string]: { [Model]: BoxHandleAdornment } } = {}
local seen: { [BoxHandleAdornment]: boolean } = {}
local faded: { [BasePart]: true } = {}
local fadeAt = 0
local readoutAt = 0
local remoteFound = true

local serverRows: { any } = {}
local serverByModel: { [Model]: Vector3 } = {}
local serverPoseAge: { [Model]: number } = {}
local serverRewound: { any } = {}
local rewoundByModel: { [Model]: Vector3 } = {}
local serverDelay = 0
local serverAt = -math.huge
local serverStamp = 0
local serverRunning = false
local serverSlop = 0

local function build()
	if gui then return end
	local pg = Players.LocalPlayer:FindFirstChild("PlayerGui")
	if not pg then return end

	local g = Instance.new("ScreenGui")
	g.Name = "KartContactDebug"
	g.ResetOnSpawn = false
	g.IgnoreGuiInset = true
	g.DisplayOrder = 500
	g.Enabled = false

	-- Top centre: StreamDebug owns the left edge and ClockDebug the right.
	local label = Instance.new("TextLabel")
	label.AnchorPoint = Vector2.new(0.5, 0)
	label.Position = UDim2.new(0.5, 0, 0, 12)
	label.Size = UDim2.fromOffset(480, 124)
	label.BackgroundColor3 = Color3.fromRGB(10, 10, 14)
	label.BackgroundTransparency = 0.25
	label.BorderSizePixel = 0
	label.Font = Enum.Font.Code
	label.TextSize = 12
	label.TextXAlignment = Enum.TextXAlignment.Left
	label.TextYAlignment = Enum.TextYAlignment.Top
	label.TextColor3 = Color3.fromRGB(225, 235, 245)
	label.Parent = g
	local pad = Instance.new("UIPadding")
	pad.PaddingTop = UDim.new(0, 6)
	pad.PaddingLeft = UDim.new(0, 8)
	pad.Parent = label

	local f = Instance.new("Folder")
	f.Name = "Boxes"
	f.Parent = g

	g.Parent = pg
	gui, readout, folder = g, label, f
end

local function box(kind: string, key: Model, cf: CFrame, size: Vector3, color: Color3)
	local pool = pools[kind]
	if not pool then
		pool = {}
		pools[kind] = pool
	end
	local b = pool[key]
	if not b then
		local made = Instance.new("BoxHandleAdornment")
		made.Adornee = workspace.Terrain
		made.AlwaysOnTop = true
		made.ZIndex = 5
		made.Transparency = 0.6
		made.Parent = folder
		pool[key] = made
		b = made
	end
	local adorn = b :: BoxHandleAdornment
	adorn.CFrame = cf
	adorn.Size = size
	adorn.Color3 = color
	adorn.Visible = true
	seen[adorn] = true
end

local function sweep()
	for _, pool in pools do
		for model, b in pool do
			if not seen[b] then
				b.Visible = false
				if not model.Parent then
					b:Destroy()
					pool[model] = nil
				end
			end
		end
	end
	table.clear(seen)
end

local function yawBox(pos: Vector3, centerLocal: Vector3, yaw: number): CFrame
	return CFrame.new(pos + MathUtil.yawRotate(centerLocal, yaw)) * CFrame.Angles(0, yaw, 0)
end

local function flatDistance(a: Vector3, b: Vector3): number
	return Vector3.new(a.X - b.X, 0, a.Z - b.Z).Magnitude
end

local function fadeInto(root: Instance)
	for _, d in root:GetDescendants() do
		if d:IsA("BasePart") and d.Transparency < 1 and d.LocalTransparencyModifier < KART_LTM then
			d.LocalTransparencyModifier = KART_LTM
			faded[d] = true
		end
	end
end

local function fadeAll()
	for _, kart in MatchScene.eachKart() do
		fadeInto(kart)
		local rig = BotRiderController.rigFor(kart)
		if rig then
			fadeInto(rig)
		end
	end
end

-- Only parts still at our value: a roll/wreck hide (1) or a ghost fade set since then is theirs.
local function restoreAll()
	for part in faded do
		if part.Parent and math.abs(part.LocalTransparencyModifier - KART_LTM) < 1e-3 then
			part.LocalTransparencyModifier = 0
		end
	end
	table.clear(faded)
end

local function serverLine(fresh: boolean): string
	if not remoteFound then
		return "server boxes: no server service in this place"
	elseif serverAt == -math.huge then
		return "server boxes: waiting (admins only)"
	elseif not fresh then
		return "server boxes: stale"
	elseif not serverRunning then
		return "server boxes: kart health off, the server judges no hits"
	end
	return string.format("server boxes: %d karts, sent %d ms ago (+%.2f reach slop)",
		#serverRows, (workspace:GetServerTimeNow() - serverStamp) * 1000, serverSlop)
end

local function frame()
	local clock = os.clock()
	if clock - fadeAt >= FADE_EVERY then
		fadeAt = clock
		fadeAll()
	end

	local nearest: Model? = nil
	local nearestDist = math.huge
	local nearestDrawn = Vector3.zero
	local nearestContact = Vector3.zero
	local ownPos: Vector3? = nil
	local ownModel: Model? = nil

	local view = RemoteContactProvider.debugView()
	if view then
		local stats = view.stats
		local hbs = stats.KartHitboxScale or 1
		local own = view.ownState()
		if own then
			ownPos, ownModel = own.position, view.kartModel
			local s = (if typeof(own.hitboxScale) == "number" then own.hitboxScale else 1) * hbs
			box("own", view.kartModel, yawBox(own.position, stats.KartCenter, own.yaw),
				Vector3.new(stats.KartHalfLength * 2 * s, stats.KartHalfHeight * 2 * s, stats.KartHalfWidth * 2 * s), COLOR_OWN)
		end
		local height = stats.KartHalfHeight * 2 * hbs
		for _, info in view.nearby do
			local probe = info.source
			local parent = if typeof(probe) == "Instance" then probe.Parent else nil
			if not (parent and parent:IsA("Model")) then
				continue
			end
			local model = parent :: Model
			local size = Vector3.new(info.halfLength * 2 * hbs, height, info.halfWidth * 2 * hbs)
			local drawn = info.drawnPosition or info.position
			box("drawn", model, yawBox(drawn, info.centerLocal, info.yaw), size, COLOR_DRAWN)
			box("contact", model, yawBox(info.position, info.centerLocal, info.yaw), size,
				if model:GetAttribute("Ghosted") == true then COLOR_GHOST else COLOR_CONTACT)
			if own then
				local d = flatDistance(drawn, own.position)
				if d < nearestDist then
					nearest, nearestDist, nearestDrawn, nearestContact = model, d, drawn, info.position
				end
			end
		end
	end

	local fresh = clock - serverAt < SERVER_STALE
	table.clear(serverByModel)
	table.clear(serverPoseAge)
	table.clear(rewoundByModel)
	if fresh then
		-- Carried forward by the packet's age, or the box shows the overlay's own download lag.
		local age = math.clamp(workspace:GetServerTimeNow() - serverStamp, 0, SERVER_STALE)
		for i, row in serverRows do
			local model = row[1]
			if typeof(model) ~= "Instance" or not model.Parent then
				continue
			end
			local pos = row[2] + Vector3.new(row[7] * age, 0, row[8] * age)
			serverByModel[model :: Model] = pos
			serverPoseAge[model :: Model] = row[9]
			box("server", model :: Model, CFrame.new(pos) * CFrame.Angles(0, row[3], 0),
				Vector3.new(row[4] * 2 + serverSlop, row[6] * 2, row[5] * 2 + serverSlop), COLOR_SERVER)
			local back = serverRewound[i]
			if back then
				local bp = back[1] + Vector3.new(row[7] * age, 0, row[8] * age)
				rewoundByModel[model :: Model] = bp
				box("rewind", model :: Model, CFrame.new(bp) * CFrame.Angles(0, back[2], 0),
					Vector3.new(row[4] * 2 + serverSlop, row[6] * 2, row[5] * 2 + serverSlop), COLOR_REWIND)
			end
		end
	end
	sweep()

	local label = readout
	if not label or clock - readoutAt < READOUT_EVERY then
		return
	end
	readoutAt = clock
	local lines = { "green drawn  yellow we collide  red server  purple server at your view  blue you" }
	if nearest then
		table.insert(lines, string.format("nearest %s, %.0f studs", nearest.Name, nearestDist))
		table.insert(lines, string.format("  we collide %.1f studs off its body", flatDistance(nearestContact, nearestDrawn)))
		local sp = serverByModel[nearest]
		table.insert(lines, if sp
			then string.format("  server collides %.1f studs off its body (pose %d ms old)",
				flatDistance(sp, nearestDrawn), (serverPoseAge[nearest] or 0) * 1000)
			else "  server: not judging this kart")
		local rp = rewoundByModel[nearest]
		if rp then
			table.insert(lines, string.format("  server at your view (-%d ms) %.1f studs off its body",
				serverDelay * 1000, flatDistance(rp, nearestDrawn)))
		end
	else
		table.insert(lines, "no kart in contact range")
	end
	local mineOnServer = if ownModel then serverByModel[ownModel] else nil
	if ownPos and mineOnServer then
		table.insert(lines, string.format("you: server box %.1f studs off your kart (pose %d ms old)",
			flatDistance(mineOnServer, ownPos), (serverPoseAge[ownModel :: Model] or 0) * 1000))
	end
	table.insert(lines, serverLine(fresh))
	label.Text = table.concat(lines, "\n")
end

local function sync()
	local on = workspace:GetAttribute(ATTR) == true
	if on == (render ~= nil) then
		return
	end
	local remote = Network.findEvent(REMOTE)
	remoteFound = remote ~= nil
	if remote then
		remote:FireServer(on)
	end
	if on then
		build()
		fadeAt, readoutAt = 0, 0
		render = RunService.RenderStepped:Connect(frame)
	else
		(render :: RBXScriptConnection):Disconnect()
		render = nil
		for _, pool in pools do
			for _, b in pool do
				b:Destroy()
			end
		end
		table.clear(pools)
		restoreAll()
		serverAt = -math.huge
		table.clear(serverRows)
		table.clear(serverByModel)
	end
	if gui then
		gui.Enabled = on
	end
end

function ContactDebug.start()
	Network.onClient(REMOTE, function(stamp: number, running: boolean, slop: number, rows: { any }, rewound: { any }, delay: number)
		if not render then
			return
		end
		serverStamp, serverRunning, serverSlop, serverRows = stamp, running, slop, rows
		serverRewound, serverDelay = rewound, delay
		serverAt = os.clock()
	end)
	sync()
	workspace:GetAttributeChangedSignal(ATTR):Connect(sync)
end

return ContactDebug
