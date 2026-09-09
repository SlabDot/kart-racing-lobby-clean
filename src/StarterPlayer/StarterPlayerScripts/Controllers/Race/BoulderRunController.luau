--!strict
--@title: BoulderRunController
--[[@description:
	The look of Boulder Run. BoulderRunService owns where the roller and every shed rock are, and sends
	those positions a few times a second; this smooths between them, spins each rock at the rate its own
	travel implies, and throws the dust.

	YOU FEEL IT BEFORE YOU SEE IT, which is the point of a thing that comes from behind: a gravel rumble
	that rides the distance, and a THUD in the camera each time the rock lands. One kick per bounce, not
	a shake applied every frame -- that is not a rumble, it is a vibrating screen, and it says nothing
	about how close the thing is.

	It bounces and it grows: the server sends its radius with its position (so the rock you see is the
	rock that flattens you) and the hop is drawn here, squashing on the landing.
]]

local RunService = game:GetService("RunService")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local Config = Import("Config/BoulderRunConfig")
local Network = Import("Scripts/Network")
local MatchScene = Import("Scripts/MatchScene")
local NavArrow = Import("NavArrowController")
local CameraShake = Import("CameraShake")
local PerfMode = Import("PerfMode")
local SoundKit = Import("Scripts/SoundKit")

local BoulderRunController = {}

type Rock = { id: number, part: BasePart, pos: Vector3, want: Vector3, spin: CFrame, size: number }

-- Smooth over the send rate rather than chase it: at 8Hz a tighter follow is a rock that arrives in
-- steps, which reads as the jitter it is.
local LERP_TAU = 0.14
local SQUASH = 0.16 -- how much it flattens at the bottom of a hop

local live = false
local bouncePhase = 0
local roller: Rock? = nil
local debris: { [number]: Rock } = {}
local conn: RBXScriptConnection? = nil
local rumble: Sound? = nil

local function vfxParent(): Instance
	return MatchScene.localVfxParent()
end

local function build(size: number, at: Vector3): BasePart
	local rock = Instance.new("Part")
	rock.Shape = Enum.PartType.Ball
	rock.Size = Vector3.one * size
	rock.Color = Config.Color
	rock.Material = Enum.Material.Sandstone
	rock.Anchored, rock.CanCollide, rock.CanQuery, rock.CanTouch = true, false, false, false
	rock.CFrame = CFrame.new(at)
	rock.Parent = vfxParent()
	return rock
end

-- Dust off the base of the roller. Only the big one gets it: seven smaller rocks each trailing their
-- own emitter is a lot of particles for something the size of a bin.
local function dust(part: BasePart)
	if PerfMode.on() then
		return
	end
	local att = Instance.new("Attachment")
	att.Position = Vector3.new(0, -Config.Radius * 0.4, 0)
	att.Parent = part
	local pe = Instance.new("ParticleEmitter")
	pe.Texture = "rbxasset://textures/particles/smoke_main.dds"
	pe.Color = ColorSequence.new(Config.Color)
	pe.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.4),
		NumberSequenceKeypoint.new(1, 1),
	})
	pe.Lifetime = NumberRange.new(0.7, 1.4)
	pe.Rate = 40
	pe.Size = NumberSequence.new(10, 34)
	pe.Speed = NumberRange.new(4, 12)
	pe.SpreadAngle = Vector2.new(60, 60)
	pe.Parent = att
end

local function startRumble()
	if rumble or PerfMode.on() then
		return
	end
	local sound = SoundKit.fromId(Config.RumbleId)
	sound.Looped = true
	sound.PlaybackSpeed = Config.RumbleSpeed
	sound.Volume = 0
	sound.Parent = vfxParent()
	sound:Play()
	rumble = sound
end

local function clear()
	if roller then
		roller.part:Destroy()
		roller = nil
	end
	for id, rock in debris do
		rock.part:Destroy()
		debris[id] = nil
	end
	if rumble then
		rumble:Destroy()
		rumble = nil
	end
end

local function applyRoller(row: any)
	if typeof(row) ~= "table" or typeof(row.p) ~= "Vector3" then
		return
	end
	local rock: Rock
	local known = roller
	if known then
		rock = known
	else
		rock = { id = 0, part = build(Config.Radius * 2, row.p), pos = row.p, want = row.p, spin = CFrame.identity,
			size = Config.Radius * 2 }
		roller = rock
		dust(rock.part)
		startRumble()
		-- Announced when the rock ARRIVES rather than at the flag: it is a lap behind at the start, and
		-- two events banner over each other into one banner nobody read.
		NavArrow.notify("boulder", Config.Title, Config.Blurb, Config.BannerSeconds)
	end
	rock.want = row.p
	-- It grows across a wave, and the drawn size IS the hit size: the server sends the number it uses.
	if typeof(row.r) == "number" then
		rock.size = row.r * 2
	end
end

local function applyDebris(rows: { any })
	local seen: { [number]: boolean } = {}
	for _, row in rows do
		local id = row.i
		if typeof(id) ~= "number" or typeof(row.p) ~= "Vector3" then
			continue
		end
		seen[id] = true
		local rock = debris[id]
		if not rock then
			rock = { id = id, part = build(Config.DebrisRadius * 2, row.p), pos = row.p, want = row.p,
				spin = CFrame.identity, size = Config.DebrisRadius * 2 }
			debris[id] = rock
		end
		rock.want = row.p
	end
	for id, rock in debris do
		if not seen[id] then
			rock.part:Destroy()
			debris[id] = nil
		end
	end
end

-- A rock's spin is its own travel: roll it about the axis across its direction by the distance it
-- covered, and it grips the road instead of sliding along it like a marble on glass.
local function roll(rock: Rock, dt: number, alpha: number, hop: number)
	local was = rock.pos
	rock.pos = rock.pos:Lerp(rock.want, alpha)
	local moved = rock.pos - was
	local flat = Vector3.new(moved.X, 0, moved.Z)
	if flat.Magnitude > 1e-3 then
		local axis = Vector3.yAxis:Cross(flat.Unit)
		rock.spin = CFrame.fromAxisAngle(axis, flat.Magnitude / (rock.size * 0.5)) * rock.spin
	end
	-- Squashed at the bottom of the hop and stretched at the top: the whole cartoon is in those two
	-- frames, and it costs one Size write.
	local squash = 1 - SQUASH * (1 - hop)
	rock.part.Size = Vector3.new(rock.size * (2 - squash), rock.size * squash, rock.size * (2 - squash)) * 0.5
	rock.part.CFrame = CFrame.new(rock.pos + Vector3.yAxis * (hop * Config.BounceHeight)) * rock.spin
end

local function step(dt: number)
	local alpha = 1 - math.exp(-dt / LERP_TAU)
	local cam = workspace.CurrentCamera
	local eye = if cam then cam.CFrame.Position else Vector3.zero

	local big = roller
	if big then
		-- A bigger rock hops slower, which is the whole reason it reads as heavy.
		local rate = Config.BounceSeconds * (big.size / (Config.Radius * 2))
		local was = bouncePhase
		bouncePhase = (bouncePhase + dt / math.max(rate, 0.1)) % 1
		local hop = math.abs(math.sin(bouncePhase * math.pi))
		roll(big, dt, alpha, hop)
		local away = (big.pos - eye).Magnitude
		big.part.LocalTransparencyModifier = if away <= Config.DrawRange then 0 else 1
		if rumble then
			-- Loudest right behind you and gone by the time it is a rock on the horizon: this is the
			-- warning, so it has to arrive before the thing does.
			rumble.Volume = Config.RumbleVolume * math.clamp(1 - away / Config.RumbleRange, 0, 1)
		end
		-- ONE kick, on the landing (the phase wrapping past 0), scaled by how close it is.
		if bouncePhase < was and away < Config.ShakeRange then
			CameraShake.impulse(Config.ThudShake * (1 - away / Config.ShakeRange))
		end
	end
	for _, rock in debris do
		roll(rock, dt, alpha, math.abs(math.sin((bouncePhase + rock.id * 0.37) * math.pi * 2)) * 0.5)
		rock.part.LocalTransparencyModifier = if (rock.pos - eye).Magnitude <= Config.DrawRange then 0 else 1
	end

	if conn and not live then
		conn:Disconnect()
		conn = nil
	end
end

local function wake()
	if not conn then
		conn = RunService.RenderStepped:Connect(step)
	end
end

local function stop()
	live = false
	clear()
	if conn then
		conn:Disconnect()
		conn = nil
	end
end

local function start()
	if live then
		return
	end
	live = true
	wake()
end

function BoulderRunController:Init() end

function BoulderRunController:Start()
	Network.onClient(Config.Remote, function(payload: any)
		if typeof(payload) ~= "table" then
			return
		end
		if payload.live == false then
			stop()
			return
		end
		if payload.live == true then
			stop() -- a snapshot replaces whatever we were drawing; the run may be another match's
			start()
		end
		if not live then
			return
		end
		-- BETWEEN WAVES there is no rock at all, so everything it owns goes with it: the arrival of the
		-- next one has to be an arrival, not a rock fading back in where it left off.
		if payload.rolling == false then
			clear()
			return
		end
		if payload.roller then
			applyRoller(payload.roller)
		end
		if payload.debris then
			applyDebris(payload.debris)
		end
		wake()
	end)
	Network:FireServer(Config.Remote) -- hello: whatever the match we are watching is already under
end

return BoulderRunController
