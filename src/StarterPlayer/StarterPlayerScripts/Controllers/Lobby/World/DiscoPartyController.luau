--@title: DiscoPartyController
--[[@description: The Disco Party's ball, drawn client-side. DiscoPartyService arms the party and
	hands out the ability; all that reaches here is three Workspace attributes, and from those this hangs
	the real Dance Party disco ball -- the ability's own model, skins and all -- over whatever part the
	lobby tags DiscoBall, with the ability's own music.

	The party ARRIVES rather than switching on: the ball is lowered in from above, silent and with its
	emitters off, and only once it is most of the way down do the VFX, the music and a ring of rainbow
	lights under it come up together.

	Client-side because the ball spins and the music loops: built on the server it would replicate a
	CFrame per frame to every player for the whole party, which is precisely what the ability itself
	avoids by drawing its ball locally.

	Found by TAG, not by name, so moving the hole is a Studio edit (docs/lobby-props.md). The rig is
	torn down past RenderRange rather than spun for a lobby nobody is standing in, and rebuilt on
	approach -- the same distance ladder every animated lobby prop is on. ]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Config = require(ReplicatedStorage.Config.DiscoPartyConfig)
local DiscoFever = require(ReplicatedStorage.Scripts.Abilities.DiscoFever)

local Controllers = script:FindFirstAncestor("Controllers")
local Shared = Controllers:WaitForChild("Shared")
local Loop = require(Shared:WaitForChild("Loop"))
local PerfMode = require(Shared:WaitForChild("PerfMode"))

local DiscoPartyController = {}

local player = Players.LocalPlayer

local ball: Instance? = nil
local music: Sound? = nil
local lights: { PointLight } = {}
local rig: Folder? = nil
local ringAt: CFrame? = nil
-- Bumped by every clear(), so the go-live delay of a rig that has since been torn down (the player
-- walked out of range mid-descent) cannot light up its replacement early.
local generation = 0

local function anchor(): BasePart?
	for _, tagged in CollectionService:GetTagged(Config.AnchorTag) do
		if tagged:IsA("BasePart") then
			return tagged
		end
	end
	return nil
end

-- The anchor is a MARKER: it says where the ball hangs and is never itself seen. Hidden on the client
-- rather than authored invisible so it can stay a visible, grabbable shape in Studio -- an anchor you
-- cannot see in the viewport is one nobody can put in the hole.
local function conceal(at: Instance)
	if at:IsA("BasePart") then
		at.Transparency = 1
		at.CanCollide = false
		at.CanQuery = false
		at.CanTouch = false
	end
end

-- Highest point of the anchor in WORLD space. Not `Size.Y / 2`: the marker is a cylinder laid on its
-- side, so its height is along local X, and any anchor an artist rotates would hang the ball at the
-- wrong altitude for the same reason.
local function topOf(at: BasePart): number
	local cf, size = at.CFrame, at.Size
	local half = math.abs(cf.XVector.Y) * size.X
		+ math.abs(cf.YVector.Y) * size.Y
		+ math.abs(cf.ZVector.Y) * size.Z
	return at.Position.Y + half / 2
end

local function partyIsOn(): boolean
	if Workspace:GetAttribute(Config.Attr) == nil then
		return false
	end
	local ends = Workspace:GetAttribute(Config.EndsAttr)
	-- A record with no deadline is a half-written state, not a party that runs forever.
	return typeof(ends) == "number" and os.time() < ends
end

-- Seconds since the party was armed, or nil if the server never stamped it. Anything but "just now"
-- skips the arrival: a lobby streaming back in hour two of the party must find the ball already there.
local function sinceStart(): number?
	local began = Workspace:GetAttribute(Config.StartAttr)
	return if typeof(began) == "number" then os.time() - began else nil
end

local function lightCount(): number
	return if PerfMode.on() then Config.PerfLights else Config.LightCount
end

local function buildLights(at: BasePart, centre: Vector3)
	local holder = Instance.new("Folder")
	holder.Name = "DiscoLights"
	-- Parented to the anchor for the same reason the ball is: this is lobby furniture, and it has to
	-- come and go with the part the lobby streams, not with a match scene's VFX folder.
	holder.Parent = at
	rig = holder
	ringAt = CFrame.new(centre)

	for _ = 1, lightCount() do
		local bulb = Instance.new("Part")
		bulb.Name = "Bulb"
		bulb.Size = Vector3.one
		bulb.Transparency = 1
		bulb.Anchored = true
		bulb.CanCollide = false
		bulb.CanQuery = false
		bulb.CanTouch = false
		bulb.CastShadow = false
		bulb.Parent = holder

		local light = Instance.new("PointLight")
		light.Range = Config.LightRange
		light.Brightness = 0
		light.Shadows = false
		light.Parent = bulb
		table.insert(lights, light)
	end
end

-- One frame of the party: the ring sweeps round the anchor, each bulb a step further along the colour
-- wheel, and the whole ring breathes on the beat. The lights stay ON for the whole party -- colour is
-- what reads across a lobby, and the pulse only shades it (PulseDepth). A ring that blinks off is a
-- fault light, not a dance floor.
local function paint()
	local base = ringAt
	if #lights == 0 or not base then
		return
	end
	local t = os.clock()
	local n = #lights
	local sweep = (t / Config.CycleTime) * math.pi * 2
	local beat = 1 - Config.PulseDepth + Config.PulseDepth * math.sin(t * math.pi * 2 / Config.BeatTime)
	for i, light in lights do
		local turn = sweep + (i - 1) / n * math.pi * 2
		local bulb = light.Parent :: BasePart
		bulb.CFrame = base * CFrame.new(math.cos(turn) * Config.LightRing, 0, math.sin(turn) * Config.LightRing)
		light.Color = Color3.fromHSV(((t / Config.CycleTime) + (i - 1) / n) % 1, 1, 1)
		light.Brightness = Config.LightBrightness * beat
	end
end

local function clear()
	generation += 1
	if music then
		music:Destroy()
		music = nil
	end
	if ball then
		-- Destroying it is also what ends the ability's own spin loop; it runs `while sphere.Parent`.
		ball:Destroy()
		ball = nil
	end
	if rig then
		rig:Destroy()
		rig = nil
	end
	table.clear(lights)
	ringAt = nil
end

-- The party proper: the ball's own emitters, the track, and the ring. Held back until the ball is most
-- of the way down, which is the whole point of the arrival.
local function goLive(at: BasePart, centre: Vector3)
	local current = ball
	if not (current and current.Parent) then
		return
	end
	DiscoFever.Beacon.vfx(current, true)
	local ends = Workspace:GetAttribute(Config.EndsAttr)
	local left = if typeof(ends) == "number" then math.max(1, ends - os.time()) else 60
	music = DiscoFever.Beacon.music(DiscoFever.Beacon.host(current), left)
	buildLights(at, centre)
end

local function build(at: BasePart)
	-- Off the anchor's TOP, so a slab sunk into the hole and a thin plate over it settle the ball at the
	-- same height rather than one of them burying it.
	--
	-- The arc measures from the ability's OWN origin, so the origin is the resting height minus the hang
	-- the arc lands on -- otherwise RestStuds stacks on top of ZoneBallHeight and the ball floats 26
	-- studs higher than the anchor says. Read from DiscoFever's config rather than copied, or the two
	-- drift the first time the ability is retuned.
	local hang = DiscoFever.Config.ZoneBallHeight
	local rest = topOf(at) + Config.RestStuds
	local origin = Vector3.new(at.Position.X, rest - hang, at.Position.Z)

	local since = sinceStart()
	-- 2s, not EntryTime: os.time() is second-granular and a client that walks into range halfway down
	-- would otherwise start the descent again from the top. Missing the arrival costs nothing; playing
	-- it twice is a ball yo-yoing over the lobby.
	local arriving = since ~= nil and since < 2
	local arc = if arriving
		then { from = hang + Config.EntryStuds, to = hang, time = Config.EntryTime }
		else { from = hang, to = hang, time = 0.01 }

	-- Parented to the anchor, not to a match scene's VFX folder: that folder is swept when a scene is
	-- torn down, and this is lobby furniture that has to outlive every race started from next to it.
	ball = DiscoFever.Beacon.hang(origin, at, nil, arc)
	local hung = ball
	if not hung then
		return
	end

	local centre = Vector3.new(at.Position.X, rest - Config.LightDrop, at.Position.Z)
	if not arriving then
		goLive(at, centre)
		return
	end
	DiscoFever.Beacon.vfx(hung, false)
	local mine = generation
	task.delay(Config.EntryTime * Config.LiveAt, function()
		if mine == generation then
			goLive(at, centre)
		end
	end)
end

local function step()
	local at = anchor()
	local want = partyIsOn() and at ~= nil
	if want and at then
		local character = player.Character
		local root = character and character:FindFirstChild("HumanoidRootPart")
		if root and root:IsA("BasePart") then
			want = (root.Position - at.Position).Magnitude <= Config.RenderRange
		end
	end

	-- Rebuilt when the ball is gone from under us as well as when the party turns on: the lobby
	-- streams, and an anchor that has been out and back takes its children with it.
	if want and (not ball or not (ball :: Instance).Parent) then
		clear()
		build(at :: BasePart)
	elseif not want and ball then
		clear()
	end
end

local function lightsUp(): boolean
	return #lights > 0
end

function DiscoPartyController:Start()
	-- Concealing runs whether or not a party is on, and off the tag rather than the step loop: the step
	-- loop is parked between parties, and a marker only hidden during one is a neon disc in the lobby
	-- for all the time in between. The lobby streams, so a re-added tag is a NEW instance to hide.
	for _, tagged in CollectionService:GetTagged(Config.AnchorTag) do
		conceal(tagged)
	end
	CollectionService:GetInstanceAddedSignal(Config.AnchorTag):Connect(conceal)

	-- Parked unless a party is actually running, which for almost every session is the whole session.
	-- The attribute change wakes it: without that the loop's own idle poll decides how late the ball is.
	--
	-- `or ball` is what TAKES IT DOWN. A gate of plain partyIsOn parks the loop the instant the party
	-- expires, so step never runs again and the ball, the music and the lights stay over the lobby for
	-- the rest of the session -- every path out of a party has to leave this loop one more tick.
	Loop.every(0.5, step, { active = function()
		return partyIsOn() or ball ~= nil
	end, idle = 2 })
	Workspace:GetAttributeChangedSignal(Config.Attr):Connect(step)

	Loop.every(1 / 20, paint, { active = lightsUp, idle = 1 })
end

return DiscoPartyController
