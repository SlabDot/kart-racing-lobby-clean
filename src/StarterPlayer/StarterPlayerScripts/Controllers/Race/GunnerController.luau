--!strict
--@title: GunnerController
--[[@description:
	The back-seat RPG rider's half (server: GunnerService): the fire button, the crosshair and the
	gunner's animation. Aiming and the over-the-shoulder camera live in GunnerAim. Every client also
	renders the rocket off GunnerShot through RocketLauncher.fireGunnerShot, the same path the Rocket
	ability's multicast takes, which keeps the blast victim-authoritative -- and it flies down the aim
	the shot was fired on, so every screen sees the same rocket go the same way.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage.Scripts
local Network = require(Shared.Network)
local AnimKit = require(Shared.AnimKit)
local Karts = require(Shared.Abilities.Util.Karts)
local RocketLauncher = require(Shared.Abilities.Util.RocketLauncher)
local AbilityConfigs = require(Shared.Abilities)
local GunnerConfig = require(ReplicatedStorage.Config.GunnerConfig)
local IconConfig = require(ReplicatedStorage.Config.IconConfig)

local Controllers = script:FindFirstAncestor("Controllers")
local SharedUI = Controllers:WaitForChild("Shared")
local UI = require(SharedUI:WaitForChild("UI"))
local UIAnim = require(SharedUI:WaitForChild("UIAnim"))
local UiSound = require(SharedUI:WaitForChild("UiSound"))
local Notice = require(SharedUI:WaitForChild("Notice"))
local InputMode = require(SharedUI:WaitForChild("InputMode"))
local GunnerAim = require(script.Parent:WaitForChild("GunnerAim"))

local GunnerController = {}

local player = Players.LocalPlayer
local FIRE_KEY = Enum.KeyCode.F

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
local book: AnimKit.Book? = nil

-- Four ticks and a dot at dead centre: the camera converges on the aim ray, so screen centre IS
-- where the rocket goes. Sized in offset, not scale -- a crosshair that grows with the window stops
-- being one.
local function buildReticle(gui: ScreenGui)
	local hair = Instance.new("Frame")
	hair.Name = "Reticle"
	hair.AnchorPoint = Vector2.new(0.5, 0.5)
	hair.Position = UDim2.fromScale(0.5, 0.5)
	hair.Size = UDim2.fromOffset(34, 34)
	hair.BackgroundTransparency = 1
	hair.Parent = gui

	local dot = Instance.new("Frame")
	dot.AnchorPoint = Vector2.new(0.5, 0.5)
	dot.Position = UDim2.fromScale(0.5, 0.5)
	dot.Size = UDim2.fromOffset(3, 3)
	dot.BackgroundColor3 = READY_TINT
	dot.BorderSizePixel = 0
	dot.Parent = hair

	for _, tick in { Vector2.new(0.5, 0), Vector2.new(0.5, 1), Vector2.new(0, 0.5), Vector2.new(1, 0.5) } do
		local bar = Instance.new("Frame")
		bar.AnchorPoint = Vector2.new(0.5, 0.5)
		bar.Position = UDim2.fromScale(tick.X, tick.Y)
		bar.Size = if tick.X == 0.5 then UDim2.fromOffset(2, 9) else UDim2.fromOffset(9, 2)
		bar.BackgroundColor3 = Color3.fromRGB(240, 244, 255)
		bar.BackgroundTransparency = 0.15
		bar.BorderSizePixel = 0
		bar.Parent = hair
	end
end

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
	key.TextColor3 = Color3.fromRGB(226, 232, 248)
	key.TextScaled = true
	key.ZIndex = 3
	key.Parent = btn
	-- The trigger is FIRE_KEY, R2 or a click (see the InputBegan below) — so the badge names whichever
	-- of those the player can actually press, and goes away on touch, where the button IS the target.
	InputMode.bind(function()
		key.Text = if InputMode.isGamepad() then "R2" else FIRE_KEY.Name
		key.Visible = not InputMode.isTouch()
	end)

	local keyCorner = Instance.new("UICorner")
	keyCorner.CornerRadius = UDim.new(0.35, 0)
	keyCorner.Parent = key

	buildReticle(gui)
	screen, button, ring, fill, count = gui, btn, stroke, cd, num
end

local function fire()
	if not mounted or os.clock() < readyAt then
		return
	end
	-- Optimistic so the press answers on its own frame; the server decides if a rocket really leaves.
	readyAt = os.clock() + GunnerConfig.Cooldown
	wasReady = false
	Network:FireServer(GunnerConfig.FireRemote, GunnerAim.localAim())
	if button then
		UIAnim.punch(button, 0.88)
	end
	UiSound.play(UiSound.TICK, 0.5, 0.8)
end

local function animator(): Animator?
	return AnimKit.animatorOf(player.Character)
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

	local prev = book -- a second mount without an unmount would otherwise strand the previous book
	if prev then
		prev.release(0)
	end
	local b = AnimKit.book(a)
	book = b
	local idleAnim, shootAnim = clip(GunnerConfig.AnimIdle), clip(GunnerConfig.AnimShoot)
	local idle = if idleAnim then b.load(idleAnim) else nil
	if idle then
		tracks.idle = idle
		playIdle(idle)
	end
	local shoot = if shootAnim then b.load(shootAnim) else nil
	if shoot then
		shoot.Priority = Enum.AnimationPriority.Action4
		shoot.Looped = false
		tracks.shoot = shoot
	end
end

-- Released, not merely stopped: this Animator belongs to the lobby character and is never
-- reloaded, so two stopped tracks per mount stacked up to the engine's 64-track cap.
local FADE = 0.15

local function stopAnims()
	if book then
		book.release(FADE)
		book = nil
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
		-- The ride locks the cursor to the crosshair, so the panel is stranded with no pointer to
		-- close it. Imported here, not at the top: this file loads during boot, MenuManager does not.
		local menus = require(SharedUI:WaitForChild("MenuManager"))
		if menus.isOpen("AdminPanel") then -- unregistered for everyone but staff, and close() warns
			menus.close("AdminPanel")
		end
		startAnims()
		if fromDriverId then
			GunnerAim.attach(fromDriverId)
		end
	else
		stopAnims()
		GunnerAim.detach()
		driverId = nil
	end
end

local function onState(payload: any)
	if type(payload) ~= "table" then
		return
	end
	if type(payload.notice) == "string" and payload.notice ~= "" then
		Notice.ok(payload.notice, { icon = ROCKET_ICON or IconConfig.ABILITY })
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
	local kart = Karts.findByOwner(shooterId)
	-- The aim that was FIRED, not whatever this client last drew the gunner at: the pose stream is
	-- throttled and smoothed, so reading it here would send the rocket a few degrees off on every
	-- screen but the shooter's.
	local dir = if kart
		then GunnerAim.dirOf(kart, tonumber(payload.aimYaw) or 0, tonumber(payload.aimPitch) or 0)
		else nil
	RocketLauncher.fireGunnerShot(shooterId, kart, riderChar, GunnerConfig.Shot, dir)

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

	GunnerAim.startPosing()

	UserInputService.InputBegan:Connect(function(input, processed)
		if processed then
			return
		end
		-- The cursor is locked to the crosshair while riding, so a click is a trigger pull -- unless
		-- the rider freed it, and it is over the panel they freed it for.
		if GunnerAim.cursorFree() and input.UserInputType == Enum.UserInputType.MouseButton1 then
			return
		end
		if input.KeyCode == FIRE_KEY
			or input.KeyCode == Enum.KeyCode.ButtonR2
			or input.UserInputType == Enum.UserInputType.MouseButton1
		then
			fire()
		end
	end)

	task.spawn(function()
		Network.onClient(GunnerConfig.StateRemote, onState)
	end)
	task.spawn(function()
		Network.onClient(GunnerConfig.ShotRemote, onShot)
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
