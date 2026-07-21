--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: WinnerShowcaseController
--[[@description:
	Victory cinematic at the start of PostRace, before the scoreboard card. Driven by the
	server's WinnerShowcase remote (payload: hero-line anchor CFrame, winner rows, team info).
	On the event: freezes local kart views (KartController.freezeAll) so the server's anchored
	poses show; takes the camera Scriptable and HOLDS it on the map's fixed Camera marker; slides in a
	"{TEAM} TEAM WINS" / "{NAME} WINS" banner. After payload.duration restores camera/banner and
	unfreezes. Self-contained GUI; a missing payload is ignored.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Network = require(Shared:WaitForChild("Network"))
local Enums = require(Shared:WaitForChild("Enums"))
local MatchScene = require(Shared:WaitForChild("MatchScene"))
local KartController = require(script.Parent.Parent:WaitForChild("KartController"))
local SharedControllers = script.Parent.Parent:WaitForChild("Shared")
local CameraKit = require(SharedControllers:WaitForChild("CameraKit"))
local Transitions = require(SharedControllers:WaitForChild("Transitions"))

local CAMERA_BIND = "WinnerShowcaseCam"
local CAM_OWNER = "WinnerShowcase"
local FOV = 50 -- default lens when the Camera marker carries no FOV attribute
local LOOK_HEIGHT = 4.5 -- fallback aim height above the ground (driver/kart height)
local FALLBACK_DIST = 28 -- fallback shot: studs in front of the anchor when there's no Camera marker
local FALLBACK_HEIGHT = 12 -- fallback shot: camera height above the anchor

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
local showing = false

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

-- Static shot: sit the camera on the authored Camera marker (payload.cameraCFrame) and HOLD it there
-- every frame so nothing steals it. No orbit, no drift — one fixed angle the map author framed. If a
-- map has no Camera marker, fall back to a fixed shot derived from the anchor.
local function startShot(payload: any)
	local cam = workspace.CurrentCamera
	if not cam then return end
	CameraKit.claim(CAM_OWNER, CameraKit.Scope.Match)
	cam.CameraType = Enum.CameraType.Scriptable
	cam.FieldOfView = if type(payload.cameraFOV) == "number" then payload.cameraFOV else FOV

	local focus = if typeof(payload.focusPosition) == "Vector3" then payload.focusPosition else nil
	local shot: CFrame
	if typeof(payload.cameraCFrame) == "CFrame" then
		-- Sit AT the marker's position and LOOK AT the karts (focus centroid) — matches the Studio
		-- preview plugin. The marker's rotation is irrelevant, so the shot always frames the karts and
		-- stays upright. Falls back to the marker's own facing if there's no focus.
		local c: CFrame = payload.cameraCFrame
		shot = if focus then CFrame.lookAt(c.Position, focus) else CFrame.lookAt(c.Position, c.Position + c.LookVector)
	else
		local anchor: CFrame = payload.anchorCFrame
		local aim = focus or anchor.Position
		local camPos = anchor.Position + anchor.LookVector * FALLBACK_DIST + Vector3.new(0, FALLBACK_HEIGHT, 0)
		shot = CFrame.lookAt(camPos, aim + Vector3.new(0, LOOK_HEIGHT, 0))
	end

	cameraBound = true
	RunService:BindToRenderStep(CAMERA_BIND, Enum.RenderPriority.Camera.Value + 1, function()
		-- Park if our claim was retired out from under us (the return to the lobby can land before this
		-- sequence's own teardown timer), or we'd fight the default camera until teardown.
		if not CameraKit.isTop(CAM_OWNER) then
			return
		end
		local cam2 = workspace.CurrentCamera
		if cam2 then
			cam2.CFrame = shot
		end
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
		cam.FieldOfView = 70
	end
	CameraKit.unclaim(CAM_OWNER)
	-- Hand the camera back to OUR character explicitly. Without this it stays on whatever subject the
	-- race left (the kart Body), which despawns on match-end -> camera stranded off the player.
	if not CameraKit.isOwned() then
		CameraKit.release()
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
	showing = false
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

	showing = true
	KartController.freezeAll()

	-- Clear lingering world ability VFX + dropped props from the viewer's scene so the victory shot is
	-- clean. Celebration bursts attach to the winner karts (VictoryVfx), not these folders, so they're
	-- untouched; kart-attached ability effects are already wiped server-side (ShowcasePrep.resetAllKarts).
	for _, folder in { MatchScene.localVfxParent(), MatchScene.localPropsParent() } do
		for _, child in folder:GetChildren() do
			child:Destroy()
		end
	end

	local duration = if type(payload.duration) == "number" then payload.duration else 6
	local titleText, subText, color = bannerText(payload)

	local screen, title, subtitle = buildGui()
	gui = screen
	title.Text = titleText
	title.TextColor3 = color
	subtitle.Text = subText

	startShot(payload)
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
	-- Release on the actual match-end, not just our own `duration` timer: once the match leaves PostRace
	-- (-> Intermission/lobby) the camera bind + freeze must drop or the view stays stranded on the podium.
	Network.OnClientEvent("RoundPhase"):Connect(function(payload)
		if type(payload) == "table" and payload.phase ~= Enums.Phase.PostRace then
			teardown()
		end
	end)

	-- Backstop for the two remotes above: if the phase packet never lands, the render-step bind and
	-- frozen kart views would outlive the match -- MatchCameraScope only retires the camera claim.
	Transitions.register("WinnerShowcase", {
		zones = { Transitions.Zone.Match, Transitions.Zone.Spectate },
		exit = function()
			if showing then
				teardown()
			end
		end,
		audit = function()
			if showing or cameraBound or gui then
				return "victory cinematic still running (camera bind / frozen karts / banner)"
			end
			return nil
		end,
	})
end

return WinnerShowcaseController
