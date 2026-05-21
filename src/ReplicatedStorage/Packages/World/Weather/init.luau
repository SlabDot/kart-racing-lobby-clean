--!nonstrict
-- World/Weather: client-side rain/snow/fog overlay. Owns a single ParticleEmitter
-- per active weather kind, parented to a hidden Attachment on CurrentCamera so
-- the effect always follows the player. Mutates Lighting.Atmosphere.Density
-- when an Atmosphere is present. Switching weather fades the previous
-- emitter's Rate to zero, then destroys it once particles have cleared.
--
-- local Weather = require(Packages.World.Weather)
-- Weather.set("Clear", 1.5)
-- Weather.set("Rain", 1.5, { intensity = 0.8 })
-- Weather.set("Snow", 1.5, { intensity = 0.5 })
-- Weather.set("Fog",  3.0, { density = 50 })
-- Weather.current() -> { kind, intensity }
-- Weather.Changed:Connect(function(kind, prevKind) end)

local Lighting = game:GetService("Lighting")

local Signal = require(script.Parent.Parent.Parent.Signal)
local Motion = require(script.Parent.Parent.Parent.Motion)

local Weather = {}
Weather.Changed = Signal.new()

local current = { kind = "Clear", intensity = 0 }
local activeEmitter: ParticleEmitter? = nil
local hostAttachment: Attachment? = nil

local function ensureHost(): Attachment?
	local cam = workspace.CurrentCamera; if not cam then return nil end
	if hostAttachment and hostAttachment.Parent then return hostAttachment end
	-- ParticleEmitter needs a BasePart-like host; use an invisible Part welded to camera.
	local rig = workspace:FindFirstChild("_WeatherRig")
	if not rig then
		rig = Instance.new("Part")
		rig.Name = "_WeatherRig"
		rig.Size = Vector3.new(1, 1, 1)
		rig.Transparency = 1
		rig.CanCollide = false
		rig.CanQuery = false
		rig.CanTouch = false
		rig.Anchored = true
		rig.Parent = workspace
	end
	hostAttachment = Instance.new("Attachment")
	hostAttachment.Name = "_WeatherAttach"
	hostAttachment.Parent = rig
	return hostAttachment
end

local function createEmitter(kind: string, intensity: number): ParticleEmitter?
	local host = ensureHost(); if not host then return nil end
	local p = Instance.new("ParticleEmitter")
	p.Name = "_Weather_" .. kind
	p.Speed = NumberRange.new(40, 60)
	p.Lifetime = NumberRange.new(1, 2)
	p.SpreadAngle = Vector2.new(8, 8)
	p.LightEmission = 0.2
	p.LockedToPart = false

	if kind == "Rain" then
		p.Texture = "rbxasset://textures/particles/water_main.dds"
		p.Color = ColorSequence.new(Color3.fromRGB(170, 200, 230))
		p.Size = NumberSequence.new(0.15, 0.05)
		p.Rate = 400 * intensity
		p.Transparency = NumberSequence.new(0.2, 1)
		p.Acceleration = Vector3.new(0, -120, 0)
	elseif kind == "Snow" then
		p.Texture = "rbxasset://textures/particles/sparkles_main.dds"
		p.Color = ColorSequence.new(Color3.fromRGB(240, 245, 255))
		p.Size = NumberSequence.new(0.25, 0.1)
		p.Rate = 200 * intensity
		p.Speed = NumberRange.new(4, 8)
		p.Lifetime = NumberRange.new(2, 4)
		p.Transparency = NumberSequence.new(0.1, 1)
		p.Acceleration = Vector3.new(0, -6, 0)
	else
		return nil
	end

	p.Parent = host
	return p
end

local function syncHostToCamera()
	local cam = workspace.CurrentCamera
	local host = hostAttachment and hostAttachment.Parent
	if cam and host and host:IsA("BasePart") then
		host.CFrame = cam.CFrame * CFrame.new(0, 30, 0)
	end
end

local hostTickConn: RBXScriptConnection? = nil
local function startHostTick()
	if hostTickConn then return end
	hostTickConn = game:GetService("RunService").Heartbeat:Connect(syncHostToCamera)
end

local function stopHostTick()
	if hostTickConn then hostTickConn:Disconnect(); hostTickConn = nil end
end

local function fadeOutAndDestroy(emitter: ParticleEmitter, secs: number)
	if not emitter then return end
	Motion.tween(emitter, { Rate = 0 }, secs):andThen(function()
		task.wait(emitter.Lifetime.Max)
		if emitter and emitter.Parent then emitter:Destroy() end
	end)
end

function Weather.set(kind: string, fadeSecs: number?, opts)
	opts = opts or {}
	fadeSecs = fadeSecs or 1
	local prev = current.kind
	if prev == kind and kind ~= "Fog" then return end

	if activeEmitter then
		fadeOutAndDestroy(activeEmitter, fadeSecs)
		activeEmitter = nil
	end

	local intensity = opts.intensity or 1
	current = { kind = kind, intensity = intensity }

	if kind == "Rain" or kind == "Snow" then
		activeEmitter = createEmitter(kind, intensity)
		if activeEmitter then
			local targetRate = activeEmitter.Rate
			activeEmitter.Rate = 0
			Motion.tween(activeEmitter, { Rate = targetRate }, fadeSecs)
		end
		startHostTick()
	elseif kind == "Fog" then
		local atmos = Lighting:FindFirstChildOfClass("Atmosphere")
		if atmos then
			Motion.tween(atmos, { Density = math.clamp((opts.density or 50) / 100, 0, 1) }, fadeSecs)
		end
	else  -- Clear
		stopHostTick()
		local atmos = Lighting:FindFirstChildOfClass("Atmosphere")
		if atmos then Motion.tween(atmos, { Density = 0.1 }, fadeSecs) end
	end

	Weather.Changed:Fire(kind, prev)
end

function Weather.current()
	return { kind = current.kind, intensity = current.intensity }
end

function Weather.Destroy()
	stopHostTick()
	if activeEmitter then activeEmitter:Destroy(); activeEmitter = nil end
	if hostAttachment then
		local rig = hostAttachment.Parent
		hostAttachment:Destroy(); hostAttachment = nil
		if rig and rig.Name == "_WeatherRig" then rig:Destroy() end
	end
end

return Weather
