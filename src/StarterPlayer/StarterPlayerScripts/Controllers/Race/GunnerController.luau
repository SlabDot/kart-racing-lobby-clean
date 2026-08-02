--!strict
--@title: GunnerController
--[[@description:
	The back-seat RPG rider's half (server: GunnerService): the fire button, the gunner pose, and the
	camera. Every client also renders the rocket off GunnerShot through RocketLauncher.fireGunnerShot,
	the same path the Rocket ability's multicast takes, which keeps the blast victim-authoritative.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage.Scripts
local Network = require(Shared.Network)
local Karts = require(Shared.Abilities.Util.Karts)
local RocketLauncher = require(Shared.Abilities.Util.RocketLauncher)
local AbilityConfigs = require(Shared.Abilities)
local GunnerConfig = require(ReplicatedStorage.Config.GunnerConfig)

local Controllers = script:FindFirstAncestor("Controllers")
local SharedUI = Controllers:WaitForChild("Shared")
local UI = require(SharedUI:WaitForChild("UI"))
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local UiSound = require(SharedUI:WaitForChild("UiSound"))
local Notice = require(SharedUI:WaitForChild("Notice"))
local CameraKit = require(SharedUI:WaitForChild("CameraKit"))

local GunnerController = {}

local player = Players.LocalPlayer
local FIRE_KEY = Enum.KeyCode.F
local CAM_OWNER = "GunnerRide"

local ROCKET_ICON = (AbilityConfigs.get("Rocket") or {}).Image
local READY_TINT = Color3.fromRGB(255, 138, 46)
local COOL_TINT = Color3.fromRGB(88, 96, 118)
local BASE_TOP = Color3.fromRGB(46, 52, 74)
local BASE_BOTTOM = Color3.fromRGB(22, 25, 38)

local screen: ScreenGui? = nil
local button: ImageButton? = nil
local ring: UIStroke? = nil
local fill: Frame? = nil
local count: TextLabel? = nil

local mounted = false
local driverId: number? = nil
local readyAt = 0
local wasReady = true
local tracks: { idle: AnimationTrack?, shoot: AnimationTrack? } = {}

local function buildUI()
	local gui = Instance.new("ScreenGui")
	gui.Name = "GunnerFire"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.DisplayOrder = 32
	gui.Enabled = false
	gui.Parent = player:WaitForChild("PlayerGui")

	-- Bottom right, clear of the ability bar. AnchorPoint is the corner it hugs, which is also the
	-- pivot HudScale grows it from -- see docs/responsive-ui.md.
	local btn = Instance.new("ImageButton")
	btn.Name = "Fire"
	btn.AnchorPoint = Vector2.new(1, 1)
	btn.Position = UDim2.fromScale(0.97, 0.82)
	btn.Size = UDim2.fromScale(0.115, 0.115)
	btn.BackgroundColor3 = BASE_BOTTOM
	btn.AutoButtonColor = false
	btn.Image = ""
	btn.Parent = gui

	local ratio = Instance.new("UIAspectRatioConstraint")
	ratio.AspectRatio = 1
	ratio.DominantAxis = Enum.DominantAxis.Width
	ratio.Parent = btn

	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(1, 0)
	corner.Parent = btn

	local grad = Instance.new("UIGradient")
	grad.Color = ColorSequence.new(BASE_TOP, BASE_BOTTOM)
	grad.Rotation = 90
	grad.Parent = btn

	local stroke = Instance.new("UIStroke")
	stroke.Thickness = 4
	stroke.Color = READY_TINT
	stroke.Parent = btn

	-- Roblox has no radial fill; a bottom-up wipe clipped to the circle reads more honestly than a
	-- fake one.
	local clip = Instance.new("Frame")
	clip.Name = "Clip"
	clip.Size = UDim2.fromScale(1, 1)
	clip.BackgroundTransparency = 1
	clip.ClipsDescendants = true
	clip.ZIndex = 2
	clip.Parent = btn

	local clipCorner = Instance.new("UICorner")
	clipCorner.CornerRadius = UDim.new(1, 0)
	clipCorner.Parent = clip

	local cd = Instance.new("Frame")
	cd.Name = "Fill"
	cd.AnchorPoint = Vector2.new(0.5, 1)
	cd.Position = UDim2.fromScale(0.5, 1)
	cd.Size = UDim2.fromScale(1, 0)
	cd.BackgroundColor3 = Color3.fromRGB(8, 9, 14)
	cd.BackgroundTransparency = 0.32
	cd.BorderSizePixel = 0
	cd.Parent = clip

	local img = Instance.new("ImageLabel")
	img.Name = "Icon"
	img.AnchorPoint = Vector2.new(0.5, 0.5)
	img.Position = UDim2.fromScale(0.5, 0.5)
	img.Size = UDim2.fromScale(0.62, 0.62)
	img.BackgroundTransparency = 1
	img.Image = if typeof(ROCKET_ICON) == "string" then ROCKET_ICON else ""
	img.ScaleType = Enum.ScaleType.Fit
	img.ZIndex = 3
	img.Parent = btn

	if img.Image == "" then
		local fallback = Instance.new("TextLabel")
		fallback.Size = UDim2.fromScale(1, 1)
		fallback.BackgroundTransparency = 1
		fallback.Text = "🚀"
		fallback.TextScaled = true
		fallback.ZIndex = 3
		fallback.Parent = img
	end

	local num = Instance.new("TextLabel")
	num.Name = "Count"
	num.AnchorPoint = Vector2.new(0.5, 0.5)
	num.Position = UDim2.fromScale(0.5, 0.5)
	num.Size = UDim2.fromScale(0.8, 0.5)
	num.BackgroundTransparency = 1
	num.Font = Enum.Font.GothamBlack
	num.Text = ""
	num.TextColor3 = Color3.fromRGB(255, 255, 255)
	num.TextScaled = true
	num.ZIndex = 4
	num.Parent = btn

	local numStroke = Instance.new("UIStroke")
	numStroke.Thickness = 2
	numStroke.Color = Color3.fromRGB(0, 0, 0)
	numStroke.Parent = num

	local key = Instance.new("TextLabel")
	key.Name = "Key"
	key.AnchorPoint = Vector2.new(0.5, 0)
	key.Position = UDim2.fromScale(0.5, 1.04)
	key.Size = UDim2.fromScale(0.66, 0.24)
	key.BackgroundColor3 = BASE_BOTTOM
	key.BackgroundTransparency = 0.25
	key.Font = Enum.Font.GothamBold
	key.Text = "F"
	key.TextColor3 = Color3.fromRGB(226, 232, 248)
	key.TextScaled = true
	key.ZIndex = 3
	key.Visible = not UserInputService.TouchEnabled
	key.Parent = btn

	local keyCorner = Instance.new("UICorner")
	keyCorner.CornerRadius = UDim.new(0.35, 0)
	keyCorner.Parent = key

	screen, button, ring, fill, count = gui, btn, stroke, cd, num
end

local function fire()
	if not mounted or os.clock() < readyAt then
		return
	end
	-- Optimistic so the press answers on its own frame; the server decides if a rocket really leaves.
	readyAt = os.clock() + GunnerConfig.Cooldown
	wasReady = false
	Network:FireServer(GunnerConfig.FireRemote)
	if button then
		UIAnim.punch(button, 0.88)
	end
	UiSound.play(UiSound.TICK, 0.5, 0.8)
end

-- CameraSubject rather than a scripted pose, as MatchSpectateController does: it keeps orbit and
-- zoom, which is the point for a rider whose gun points backwards.
local function takeCamera()
	local id = driverId
	if not id then
		return
	end
	CameraKit.claim(CAM_OWNER, CameraKit.Scope.Match)
	task.spawn(function()
		for _ = 1, 60 do
			if not mounted or driverId ~= id or not CameraKit.isTop(CAM_OWNER) then
				return
			end
			local kart = Karts.findByOwner(id)
			local body = kart and Karts.getBody(kart)
			local cam = Workspace.CurrentCamera
			if body and cam then
				cam.CameraType = Enum.CameraType.Custom
				cam.CameraSubject = body
				return
			end
			task.wait(0.1)
		end
	end)
end

local function dropCamera()
	CameraKit.unclaim(CAM_OWNER)
	local cam = Workspace.CurrentCamera
	local hum = player.Character and player.Character:FindFirstChildOfClass("Humanoid")
	if cam and hum then
		cam.CameraSubject = hum
	end
	if not CameraKit.isOwned() then
		CameraKit.release()
	end
end

local function animator(): Animator?
	local char = player.Character
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	if not hum then
		return nil
	end
	return hum:FindFirstChildOfClass("Animator")
end

local function clip(name: string): Animation?
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local rigs = assets and assets:FindFirstChild("Rigs")
	local gunners = rigs and rigs:FindFirstChild("RocketGunners")
	local rig = gunners and gunners:FindFirstChild(GunnerConfig.AnimSourceRig)
	local anims = rig and rig:FindFirstChild("Animations")
	local anim = anims and anims:FindFirstChild(name)
	if anim and anim:IsA("Animation") and (anim :: Animation).AnimationId ~= "" then
		return anim :: Animation
	end
	return nil -- unpublished clip: the ride still works, the rider just doesn't pose
end

-- Play the mount-up once, then loop only its tail: the idle is baked into the end of Spawn.
local function playIdle(track: AnimationTrack)
	track.Priority = Enum.AnimationPriority.Action
	track.Looped = false
	track:Play(0.15)
	task.spawn(function()
		while track.IsPlaying and track.Length <= 0 do
			task.wait()
		end
		local len = track.Length
		if len <= 0 then
			return
		end
		local loopStart = math.max(0, len - GunnerConfig.IdleTailSec)
		while track.IsPlaying do
			if track.TimePosition >= len - 0.08 then
				track.TimePosition = loopStart
			end
			task.wait()
		end
	end)
end

local function startAnims()
	local a = animator()
	if not a then
		return
	end
	-- The server disabled Animate, but whatever it was already looping keeps going, and only this
	-- client owns those tracks.
	for _, t in a:GetPlayingAnimationTracks() do
		t:Stop(0)
	end

	local idleAnim, shootAnim = clip(GunnerConfig.AnimIdle), clip(GunnerConfig.AnimShoot)
	if idleAnim then
		local ok, t = pcall(function()
			return a:LoadAnimation(idleAnim)
		end)
		if ok and t then
			tracks.idle = t
			playIdle(t)
		end
	end
	if shootAnim then
		local ok, t = pcall(function()
			return a:LoadAnimation(shootAnim)
		end)
		if ok and t then
			t.Priority = Enum.AnimationPriority.Action4
			t.Looped = false
			tracks.shoot = t
		end
	end
end

local function stopAnims()
	for _, t in tracks do
		if t then
			t:Stop(0.15)
		end
	end
	tracks = {}
end

local function setMounted(on: boolean, fromDriverId: number?)
	if mounted == on then
		return
	end
	mounted = on
	readyAt = 0
	wasReady = true
	if screen then
		screen.Enabled = on
	end
	if on then
		driverId = fromDriverId
		startAnims()
		takeCamera()
	else
		stopAnims()
		dropCamera()
		driverId = nil
	end
end

local function onState(payload: any)
	if type(payload) ~= "table" then
		return
	end
	if type(payload.notice) == "string" and payload.notice ~= "" then
		Notice.flash(payload.notice)
	end
	-- PRESENCE, not truthiness: the same remote carries notice-only packets to whoever ran /gunner,
	-- and reading those as "not mounted" would tear the rider's own button down.
	if payload.mounted ~= nil then
		setMounted(payload.mounted == true, tonumber(payload.driverId))
	end
end

local function onShot(payload: any)
	if type(payload) ~= "table" then
		return
	end
	local shooterId = tonumber(payload.driverId)
	local riderId = tonumber(payload.riderId)
	if not shooterId then
		return
	end
	local riderChar = if riderId then Karts.getRiderCharacter(riderId) else nil
	RocketLauncher.fireGunnerShot(shooterId, Karts.findByOwner(shooterId), riderChar)

	if riderId == player.UserId and tracks.shoot then
		local t = tracks.shoot :: AnimationTrack
		if t.IsPlaying then
			t:Stop(0)
		end
		t:Play(0.05)
	end
end

function GunnerController:Init()
	buildUI()
	-- "manual": any context forces it off, and only our own mount state turns it back on.
	UI.register("GunnerFire", "manual")
end

function GunnerController:Start()
	if button then
		UIAnim.bindButton(button)
		;(button :: ImageButton).Activated:Connect(fire)
	end

	UserInputService.InputBegan:Connect(function(input, processed)
		if not processed and input.KeyCode == FIRE_KEY then
			fire()
		end
	end)

	task.spawn(function()
		Network.OnClientEvent(GunnerConfig.StateRemote):Connect(onState)
	end)
	task.spawn(function()
		Network.OnClientEvent(GunnerConfig.ShotRemote):Connect(onShot)
	end)

	RunService.RenderStepped:Connect(function()
		if not (mounted and fill and count and ring) then
			return
		end
		local left = readyAt - os.clock()
		if left <= 0 then
			(fill :: Frame).Size = UDim2.fromScale(1, 0)
			;(count :: TextLabel).Text = ""
			;(ring :: UIStroke).Color = READY_TINT
			if not wasReady then
				wasReady = true
				-- Not UIAnim.flash: it parents a UIStroke of its own, and only one takes effect --
				-- it would fight the ring.
				if button then
					UIAnim.punch(button, 1.12)
				end
			end
		else
			local frac = math.clamp(left / GunnerConfig.Cooldown, 0, 1)
			;(fill :: Frame).Size = UDim2.fromScale(1, frac)
			;(count :: TextLabel).Text = string.format("%.1f", left)
			;(ring :: UIStroke).Color = COOL_TINT
		end
	end)
end

return GunnerController
