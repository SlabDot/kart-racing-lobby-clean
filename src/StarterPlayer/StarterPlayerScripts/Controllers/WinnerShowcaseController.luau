--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE. Contact: github.com/SlabDot
--@title: WinnerShowcaseController
--[[@description:
	CS:GO / AAA-style victory cinematic, played at the start of PostRace before the
	scoreboard card (RaceResultsController). Driven by the server's WinnerShowcase
	remote, whose payload carries the hero-line anchor CFrame, the winner rows, and
	the team info.

	On the event it:
	  * freezes every local kart view (KartController.freezeAll) so the server's
	    authoritative anchored Body poses — the winning karts arranged into a line
	    facing the camera — are what we see, with no local sim fighting them;
	  * takes the camera Scriptable and slowly orbits the front of that line so the
	    seated drivers face the lens;
	  * slides + scales in a big "{TEAM} TEAM WINS" / "{NAME} WINS" banner.

	After `payload.duration` it restores the camera, hides the banner, and unfreezes
	views so the next round's karts bind normally. Self-contained GUI (no authored
	StarterGui dependency); a missing payload is ignored gracefully.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Network = require(Shared:WaitForChild("Network"))
local KartController = require(script.Parent:WaitForChild("KartController"))

local CAMERA_BIND = "WinnerShowcaseCam"
local ORBIT_DIST = 24 -- studs in front of the hero line / podium
local ORBIT_HEIGHT = 11 -- camera height above the line (raised to frame the podium tiers)
local LOOK_HEIGHT = 4 -- aim a little above the ground (driver/kart height)
local ORBIT_ARC = math.rad(42) -- half-arc of the slow side-to-side sweep
local ORBIT_SPEED = 0.45 -- radians/sec of the sweep oscillation
local FOV = 55

local GOLD = Color3.fromRGB(34, 200, 255) -- cyan accent for the solo-win banner
local WHITE = Color3.fromRGB(240, 240, 248)

-- Team id (number) -> { name, color } for the banner. Unknown teams fall back to
-- a generic "TEAM n" in neutral gold.
local TEAM_PALETTE: { [number]: { name: string, color: Color3 } } = {
	[1] = { name = "RED", color = Color3.fromRGB(235, 70, 70) },
	[2] = { name = "BLUE", color = Color3.fromRGB(80, 150, 240) },
	[3] = { name = "GREEN", color = Color3.fromRGB(90, 210, 120) },
	[4] = { name = "GOLD", color = Color3.fromRGB(240, 200, 70) },
}

local WinnerShowcaseController = {}

local player = Players.LocalPlayer

-- One cinematic at a time; a new event supersedes the old.
local generation = 0
local cameraBound = false
local gui: ScreenGui? = nil

local function buildGui(): (ScreenGui, TextLabel, TextLabel)
	local screen = Instance.new("ScreenGui")
	screen.Name = "WinnerShowcase"
	screen.ResetOnSpawn = false
	screen.IgnoreGuiInset = true
	screen.DisplayOrder = 50
	screen.ZIndexBehavior = Enum.ZIndexBehavior.Sibling

	-- Title slab: large, centred, slides up + scales in.
	local title = Instance.new("TextLabel")
	title.Name = "Title"
	title.AnchorPoint = Vector2.new(0.5, 0.5)
	title.Position = UDim2.fromScale(0.5, 0.34)
	title.Size = UDim2.fromScale(0.9, 0.16)
	title.BackgroundTransparency = 1
	title.Font = Enum.Font.GothamBlack
	title.TextScaled = true
	title.TextColor3 = WHITE
	title.TextStrokeTransparency = 0.4
	title.TextTransparency = 1
	title.Text = ""
	title.Parent = screen
	local titleConstraint = Instance.new("UITextSizeConstraint")
	titleConstraint.MaxTextSize = 96
	titleConstraint.Parent = title

	-- Subtitle: winner names (team) or "VICTORY" (solo).
	local subtitle = Instance.new("TextLabel")
	subtitle.Name = "Subtitle"
	subtitle.AnchorPoint = Vector2.new(0.5, 0.5)
	subtitle.Position = UDim2.fromScale(0.5, 0.46)
	subtitle.Size = UDim2.fromScale(0.8, 0.06)
	subtitle.BackgroundTransparency = 1
	subtitle.Font = Enum.Font.GothamBold
	subtitle.TextScaled = true
	subtitle.TextColor3 = WHITE
	subtitle.TextStrokeTransparency = 0.5
	subtitle.TextTransparency = 1
	subtitle.Text = ""
	subtitle.Parent = screen
	local subConstraint = Instance.new("UITextSizeConstraint")
	subConstraint.MaxTextSize = 34
	subConstraint.Parent = subtitle

	screen.Parent = player:WaitForChild("PlayerGui")
	return screen, title, subtitle
end

-- Slide + fade the banner in, hold, then fade out within `duration`.
local function animateBanner(title: TextLabel, subtitle: TextLabel, duration: number)
	local restPos = title.Position
	title.Position = restPos + UDim2.fromScale(0, 0.06)
	local tweenIn = TweenInfo.new(0.5, Enum.EasingStyle.Back, Enum.EasingDirection.Out)
	TweenService:Create(title, tweenIn, { TextTransparency = 0, Position = restPos }):Play()
	TweenService:Create(subtitle, TweenInfo.new(0.6, Enum.EasingStyle.Quad), { TextTransparency = 0 }):Play()

	task.delay(math.max(0, duration - 0.6), function()
		local out = TweenInfo.new(0.5, Enum.EasingStyle.Quad)
		TweenService:Create(title, out, { TextTransparency = 1 }):Play()
		TweenService:Create(subtitle, out, { TextTransparency = 1 }):Play()
	end)
end

-- focus: the rank-1 (champion) slot position from the payload, so the orbit frames the
-- raised winner. Falls back to the anchor when absent (legacy spawn-grid hero line).
local function startOrbit(anchor: CFrame, focus: Vector3?)
	local cam = workspace.CurrentCamera
	if not cam then return end
	cam.CameraType = Enum.CameraType.Scriptable
	cam.FieldOfView = FOV

	local center = anchor.Position + Vector3.new(0, LOOK_HEIGHT, 0)
	local forward = anchor.LookVector -- karts face this way; orbit their front
	local lookAt = if focus then focus else anchor.Position + Vector3.new(0, LOOK_HEIGHT * 0.6, 0)
	local startClock = os.clock()

	cameraBound = true
	RunService:BindToRenderStep(CAMERA_BIND, Enum.RenderPriority.Camera.Value + 1, function()
		local cam2 = workspace.CurrentCamera
		if not cam2 then return end
		local t = os.clock() - startClock
		local sweep = math.sin(t * ORBIT_SPEED) * ORBIT_ARC
		local dir = (CFrame.fromAxisAngle(Vector3.yAxis, sweep) * forward)
		local camPos = center + dir * ORBIT_DIST + Vector3.new(0, ORBIT_HEIGHT, 0)
		cam2.CFrame = CFrame.lookAt(camPos, lookAt)
	end)
end

local function stopOrbit()
	if cameraBound then
		cameraBound = false
		pcall(function()
			RunService:UnbindFromRenderStep(CAMERA_BIND)
		end)
	end
	local cam = workspace.CurrentCamera
	if cam then
		cam.CameraType = Enum.CameraType.Custom
		cam.FieldOfView = 70
	end
end

-- Title text + color from the payload.
local function bannerText(payload: any): (string, string, Color3)
	local winners = payload.winners or {}
	if payload.isTeam then
		local pal = TEAM_PALETTE[payload.teamId]
		local teamName = if pal then pal.name else `TEAM {tostring(payload.teamId or "?")}`
		local color = if pal then pal.color else GOLD
		local names = {}
		for _, w in winners do
			table.insert(names, tostring(w.name))
		end
		return `{teamName} TEAM WINS`, table.concat(names, "   ·   "), color
	end
	local name = if winners[1] then tostring(winners[1].name) else "WINNER"
	return `{name} WINS`, "VICTORY", GOLD
end

local function teardown()
	stopOrbit()
	KartController.unfreeze()
	if gui then
		gui:Destroy()
		gui = nil
	end
end

local function onWinnerShowcase(payload: any)
	if type(payload) ~= "table" or typeof(payload.anchorCFrame) ~= "CFrame" then
		return
	end
	-- Supersede any cinematic still running.
	generation += 1
	local myGen = generation
	teardown()

	KartController.freezeAll()

	local duration = if type(payload.duration) == "number" then payload.duration else 6
	local titleText, subText, color = bannerText(payload)

	local screen, title, subtitle = buildGui()
	gui = screen
	title.Text = titleText
	title.TextColor3 = color
	subtitle.Text = subText

	local focus = if typeof(payload.focusPosition) == "Vector3" then payload.focusPosition else nil
	startOrbit(payload.anchorCFrame, focus)
	animateBanner(title, subtitle, duration)

	task.delay(duration, function()
		if myGen == generation then
			teardown()
		end
	end)
end

function WinnerShowcaseController:Init() end

function WinnerShowcaseController:Start()
	Network.OnClientEvent("WinnerShowcase"):Connect(onWinnerShowcase)
end

return WinnerShowcaseController
