--!strict
--@title: FootballBallView
--[[@description:
	Renders the football where it is NOW instead of where replication last said it was, without
	handing the client any authority.

	The ball is server-owned and its kick is resolved server-side against your replicated kart pose,
	so a touch costs a full round trip. This draws a local stand-in that reacts on contact using the
	same FootballKick maths the server independently runs, then eases onto the server's position.
	Matching maths is what keeps the correction invisible.

	Nothing is ever sent, so there is nothing to spoof -- a wrong guess only costs this client a few
	frames. The real part is hidden with LocalTransparencyModifier, so other clients are untouched.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)
local FootballConfig = Import("Config/FootballConfig")
local FootballKick = Import("Scripts/FootballKick")
local MatchScene = Import("Scripts/MatchScene")
local MathUtil = Import("Scripts/Kart/Util/MathUtil")

local FootballBallView = {}

local player = Players.LocalPlayer

local POS_TAU = 0.09 -- converge onto the server while a prediction runs
local IDLE_SNAP_TAU = 0.03 -- and harder when there is no prediction to protect
local PREDICT_WINDOW = 0.45
local GRAVITY = 120

-- A server-owned part arrives already interpolated, so its rendered position trails the server by
-- roughly ping plus Roblox's own smoothing. Running the replicated velocity forward by that much
-- cancels the lag for ALL motion, not just our own kicks.
local INTERP_BUFFER = 0.06
local MAX_LEAD_STUDS = 26 -- one clamp: bounds both a bad ping and a fast ball
local PING_REFRESH = 0.5 -- ping moves on a far slower timescale than a frame

local ball: BasePart? = nil
local ghost: BasePart? = nil
local radius = 1

local pingAt = 0
local pingCache = 0

local function leadTime(): number
	local now = os.clock()
	if now - pingAt >= PING_REFRESH then
		pingAt = now
		local ok, ping = pcall(player.GetNetworkPing, player)
		pingCache = if ok and type(ping) == "number" then ping else 0
	end
	return pingCache + INTERP_BUFFER
end

-- Where the server ball almost certainly is now, rather than where we were told it was.
local function extrapolated(part: BasePart, lead: number): Vector3
	local offset = part.AssemblyLinearVelocity * lead
	if offset.Magnitude > MAX_LEAD_STUDS then
		offset = offset.Unit * MAX_LEAD_STUDS
	end
	return part.Position + offset
end

local predictUntil = 0
local predPos = Vector3.zero
local predVel = Vector3.zero

local lastKartPos: Vector3? = nil
local conn: RBXScriptConnection? = nil

-- LocalTransparencyModifier hides the PART but not its Trail or light, so without this the real
-- ball's trail keeps streaking from the un-predicted position and you see two.
local function setSourceFXVisible(part: BasePart, visible: boolean)
	for _, d in part:GetDescendants() do
		if d:IsA("Trail") then
			d.Enabled = visible
		elseif d:IsA("PointLight") then
			d.Enabled = visible
		end
	end
end

local function releaseGhost()
	if ghost then
		ghost:Destroy()
		ghost = nil
	end
	if ball then
		ball.LocalTransparencyModifier = 0
		setSourceFXVisible(ball, true)
	end
	predictUntil = 0
	lastKartPos = nil
end

-- A visual-only twin. Cloned so it inherits the authored mesh/skin, then stripped of anything that
-- would make it act like a real ball on this client.
local function makeGhost(from: BasePart): BasePart
	local g = from:Clone()
	g.Name = "FootballBallGhost"
	g.Anchored = true
	g.CanCollide = false
	g.CanQuery = false
	g.CanTouch = false
	g.Massless = true
	for _, d in g:GetDescendants() do
		if d:IsA("Attachment") or d:IsA("Trail") or d:IsA("PointLight") then
			-- keep the look
		elseif d:IsA("BasePart") or d:IsA("Script") or d:IsA("LocalScript") then
			d:Destroy()
		end
	end
	g.Parent = from.Parent
	return g
end

-- Predict the kick from OUR kart only. We have no better information about anyone else's than the
-- server does, so guessing theirs would only add error.
local function tryPredict(part: BasePart, dt: number, serverPos: Vector3)
	local kart = MatchScene.findByOwner(player.UserId)
	local body = MatchScene.bodyOf(kart)
	if not (kart and body) then
		lastKartPos = nil
		return
	end

	local pivot = kart:GetPivot()
	local pos = pivot.Position
	local previous = lastKartPos
	lastKartPos = pos
	if not previous or dt <= 0 then
		return
	end
	local kartVel = (pos - previous) / dt

	local predicting = os.clock() < predictUntil
	local _, yaw = pivot:ToOrientation()
	local kartCF = CFrame.new(pos) * CFrame.fromOrientation(0, yaw, 0)
	-- Contact against where the ball actually is, or the kick fires late by the lag we are removing.
	local centre = if predicting then predPos else serverPos
	local dist, normal = FootballKick.contact(kartCF, body.Size / 2, centre, radius)
	if dist >= radius + FootballConfig.Kick.contactMargin then
		return
	end

	local base = if predicting then predVel else part.AssemblyLinearVelocity
	local vel = FootballKick.resolve(base, normal, kartVel:Dot(normal), radius)
	if vel == base then
		return -- a lean, not a kick: let the server own it
	end

	predictUntil = os.clock() + PREDICT_WINDOW
	predPos = centre
	predVel = vel
end

local function step(dt: number)
	local part = ball
	local g = ghost
	if not (part and g) then
		return
	end

	local serverPos = extrapolated(part, leadTime())
	tryPredict(part, dt, serverPos)

	if os.clock() < predictUntil then
		predVel -= Vector3.new(0, GRAVITY * dt, 0)
		predPos += predVel * dt
	end
	-- Bleed onto the authority either way, so handing back is never a step. Slower while a
	-- prediction is live so the kick is allowed to read, faster once it is over.
	local tau = if os.clock() < predictUntil then POS_TAU else IDLE_SNAP_TAU
	predPos += (serverPos - predPos) * MathUtil.expAlpha(dt, tau)

	g.CFrame = CFrame.new(predPos) * part.CFrame.Rotation
	if part.LocalTransparencyModifier ~= 1 then
		part.LocalTransparencyModifier = 1
	end
end

function FootballBallView.attach(part: BasePart)
	FootballBallView.detach()
	ball = part
	radius = math.max(part.Size.X, part.Size.Y, part.Size.Z) / 2
	predPos = part.Position
	predVel = Vector3.zero
	predictUntil = 0
	lastKartPos = nil
	ghost = makeGhost(part)
	setSourceFXVisible(part, false)
	conn = RunService.RenderStepped:Connect(step)
end

function FootballBallView.detach()
	if conn then
		conn:Disconnect()
		conn = nil
	end
	releaseGhost()
	ball = nil
end

function FootballBallView:Start()
	if not FootballConfig.Enabled then
		return
	end
	-- The pitch is world content and may not exist here; only bind once it does, and only while the
	-- local player is actually on it (the ghost is pure overhead everywhere else).
	local attempt = 0

	local function evaluate()
		local onPitch = player:GetAttribute("FootballTeam") ~= nil
		if not onPitch then
			attempt = 0
			FootballBallView.detach()
			return
		end
		local pitch = workspace:FindFirstChild(FootballConfig.RootName, true)
		local found = pitch and pitch:FindFirstChild(FootballConfig.BallName, true)
		if found and found:IsA("BasePart") then
			if found ~= ball then
				FootballBallView.attach(found)
			end
			return
		end
		-- Joining can beat the pitch streaming in, and there is no second attribute change to retry
		-- on. Bounded retry off this thread rather than a bare wait (see docs/client-boot-and-imports).
		attempt += 1
		if attempt <= 20 then
			task.delay(0.5, function()
				if player:GetAttribute("FootballTeam") ~= nil and not ball then
					evaluate()
				end
			end)
		else
			warn(`[FootballBallView] {FootballConfig.BallName} never appeared — prediction is off, the ball will use plain replication`)
		end
	end

	player:GetAttributeChangedSignal("FootballTeam"):Connect(evaluate)
	evaluate()
end

return FootballBallView
