--!nonstrict
--@title: CameraKit
--[[@description:
	One client-side helper for scripted camera moves, so features don't each re-implement the
	"save CameraType + CFrame → go Scriptable → tween → restore" dance (kart showroom, spectate,
	winner sequence, …). Lifecycle-free; require on demand.

	  CameraKit.push()              -- remember the current CFrame + CameraType (LIFO stack)
	  CameraKit.moveTo(cf, info?)   -- go Scriptable + tween to cf (returns the Tween)
	  CameraKit.snapTo(cf)          -- go Scriptable + jump to cf
	  CameraKit.pop(info?)          -- tween back to the last pushed state, restoring its type
	  CameraKit.release()           -- hand the camera back to Roblox's default player camera
	  CameraKit.claim(name, scope?) / .unclaim(name, grace?)  -- who is driving the camera right now
	  CameraKit.isTop(name)         -- per-frame owners: am I still the one that should be writing?

	Typical use: claim() + push() on open, moveTo() to your view, pop() + unclaim() on close.

	OWNERSHIP. The garage, the two spectate controllers, the winner shot and KartCamera each drove the
	camera through their own private save/restore, with no arbitration. Two consequences, both of which
	ended in a stuck view that only a rejoin fixed: a save that never ran (or a restore skipped because
	its tween got cancelled) stranded the camera Scriptable with nothing driving it; and two owners at
	once — the garage opened from a kart — fought over Camera.CFrame every frame.

	Claims are a LIFO stack, so the most recent claimant drives and per-frame owners park themselves
	via isTop() until it lifts (rather than being torn down and rebuilt). Nobody claiming means the
	camera must be the player's own, so a watchdog releases it if it's anything else — an exit path
	that forgets to restore now self-heals. Claims made by controllers that get unloaded outside a
	match take Scope.Match so the lobby can retire a claim they never got to release.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")

local Log = require(game:GetService("ReplicatedStorage"):WaitForChild("Scripts"):WaitForChild("Log"))

local CameraKit = {}

local DEFAULT_TWEEN = TweenInfo.new(0.7, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)

local stack: { { cframe: CFrame, cameraType: Enum.CameraType, fov: number } } = {}
local active: Tween? = nil

local WATCH_INTERVAL = 0.25
local WATCH_STRIKES = 4 -- ~1s unowned-and-wrong before we take it back
local HANDOFF_GRACE = 1.0

local owners: { { name: string, scope: string, priority: number, seq: number } } = {}
local claimSeq = 0
local graceUntil = 0
local accum = 0
local strikes = 0
-- Latched: the no-character fault below cannot self-heal, so it would otherwise print four times a
-- second for the rest of the match. Cleared by the next claim.
local unownedWarned = false

-- Highest priority wins, most recent claim breaks ties. KartCamera is Background because it re-claims
-- on its own schedule (any kart respawn restarts it) and must never outrank a screen the player
-- deliberately opened: equipping a kart inside the garage respawns it, and a plain recency stack let
-- that pull the camera off the podium mid-browse.
CameraKit.Priority = { Background = 1, Foreground = 2 }

-- "match" owners live in controllers that are unloaded outside a match: if a match ends without a
-- clean handoff they can never unclaim, which would pin the camera forever. Returning to the lobby
-- retires them (see retireScope).
CameraKit.Scope = { Global = "global", Match = "match" }

local function cam(): Camera?
	return Workspace.CurrentCamera
end

local function cancelActive()
	if active then
		active:Cancel()
		active = nil
	end
end

-- Remember the current camera state so a later pop() can return to it.
function CameraKit.push()
	local c = cam()
	if c then
		table.insert(stack, { cframe = c.CFrame, cameraType = c.CameraType, fov = c.FieldOfView })
	end
end

-- Go Scriptable and tween to `cf` (and, if given, `fov` for a cinematic lens). Returns the Tween.
function CameraKit.moveTo(cf: CFrame, info: TweenInfo?, fov: number?): Tween?
	local c = cam()
	if not c then
		return nil
	end
	cancelActive()
	c.CameraType = Enum.CameraType.Scriptable
	local goal: { [string]: any } = { CFrame = cf }
	if fov then
		goal.FieldOfView = fov
	end
	local t = TweenService:Create(c, info or DEFAULT_TWEEN, goal)
	active = t
	t.Completed:Once(function()
		if active == t then
			active = nil
		end
	end)
	t:Play()
	return t
end

-- Tween only the field of view (cinematic lens punch).
function CameraKit.setFOV(fov: number, info: TweenInfo?): Tween?
	local c = cam()
	if not c then
		return nil
	end
	local t = TweenService:Create(c, info or DEFAULT_TWEEN, { FieldOfView = fov })
	t:Play()
	return t
end

-- Go Scriptable and jump instantly.
function CameraKit.snapTo(cf: CFrame)
	local c = cam()
	if not c then
		return
	end
	cancelActive()
	c.CameraType = Enum.CameraType.Scriptable
	c.CFrame = cf
end

-- Tween back to the most recently pushed state, restoring its CameraType on arrival. Returns the
-- Tween (or nil if the stack is empty / no camera).
function CameraKit.pop(info: TweenInfo?): Tween?
	local saved = table.remove(stack)
	local c = cam()
	if not (saved and c) then
		return nil
	end
	cancelActive()
	local t = TweenService:Create(c, info or DEFAULT_TWEEN, { CFrame = saved.cframe, FieldOfView = saved.fov })
	active = t
	t.Completed:Once(function(state)
		if active == t then
			active = nil
		end
		-- Only restore the type if we actually arrived (a cancel = something else took the camera) and
		-- nobody claimed it during the tween — a new owner's CameraType must not be overwritten.
		if state == Enum.PlaybackState.Completed and not CameraKit.isOwned() then
			c.CameraType = saved.cameraType
		elseif state ~= Enum.PlaybackState.Completed and not CameraKit.isOwned() then
			warn("[CameraKit] pop() was cancelled with nobody owning the camera - CameraType not restored")
		end
	end)
	t:Play()
	return t
end

-- Instantly restore the most recently pushed state (CFrame + FOV + CameraType), no tween. Use when
-- the return move would fly the camera across the map and you're hiding it behind a fade cover.
function CameraKit.popSnap()
	local saved = table.remove(stack)
	local c = cam()
	if not (saved and c) then
		return
	end
	cancelActive()
	c.CFrame = saved.cframe
	c.FieldOfView = saved.fov
	c.CameraType = saved.cameraType
end

-- Discard the most recently pushed state WITHOUT moving the camera. Use when another system is
-- taking the camera over (e.g. the kart chase cam at race start), so pop() wouldn't tween back to
-- a now-stale view (the lobby) and fight the hand-off. Leaves the camera exactly where it is.
function CameraKit.drop()
	table.remove(stack)
end

-- Stop whatever move is in flight, leaving the camera exactly where it is. For an owner tearing down
-- MID-TWEEN: unclaim() deliberately doesn't do this (a hand-off often wants the move to land), so an
-- exit that writes its restore by hand has a tween still driving CFrame + FieldOfView over the top of
-- it for the rest of its run.
function CameraKit.cancel()
	cancelActive()
end

-- Convenience: a CFrame at `from` looking at `target`.
function CameraKit.lookAt(from: Vector3, target: Vector3): CFrame
	return CFrame.lookAt(from, target)
end

-- Armed by release() when there is no character to hand the camera back to; dropped the moment it
-- fires or another release() supersedes it. One at a time, or a match that releases twice leaves a
-- second listener to re-point a camera somebody has since claimed.
local releaseWaiter: RBXScriptConnection? = nil

local function dropReleaseWaiter()
	if releaseWaiter then
		releaseWaiter:Disconnect()
		releaseWaiter = nil
	end
end

local function localHumanoid(): Humanoid?
	local char = Players.LocalPlayer and Players.LocalPlayer.Character
	return char and char:FindFirstChildOfClass("Humanoid")
end

-- Hand the camera back to Roblox's default player camera. This is the ONLY correct way to end a
-- scripted camera when no other system is taking over: restoring a remembered CameraType isn't
-- enough, because the remembered type may itself be Scriptable (we were in a kart) and because
-- Custom with a nil CameraSubject doesn't re-target until the next CharacterAdded.
function CameraKit.release()
	local c = cam()
	if not c then
		return
	end
	cancelActive()
	dropReleaseWaiter()
	c.CameraType = Enum.CameraType.Custom
	local hum = localHumanoid()
	if hum then
		c.CameraSubject = hum
		return
	end
	-- No character to point at. Not always a respawn in flight: a racer whose rider is drawn locally
	-- (PlayerRider) has no character for the whole match, and the wait then outlasts any poll worth
	-- running -- the old 4s ceiling gave up and left the camera pointed at nothing until something else
	-- happened to claim it. Wait on the event instead, and let the next claim cancel us.
	local function retake(character: Model)
		dropReleaseWaiter() -- one shot: a later release() arms its own
		if #owners > 0 then
			return -- somebody claimed the camera while we waited; it is theirs to point now
		end
		local h = character:FindFirstChildOfClass("Humanoid") or character:WaitForChild("Humanoid", 5)
		local cc = cam()
		if h and h:IsA("Humanoid") and cc and #owners == 0 then
			cc.CameraType = Enum.CameraType.Custom
			cc.CameraSubject = h
		end
	end
	Log.print("[CameraKit] released with no character to point at - the lens holds its last pose until one spawns")
	local lp = Players.LocalPlayer
	if lp then
		releaseWaiter = lp.CharacterAdded:Connect(retake)
		-- The character can land between the check above and the connect.
		local existing = lp.Character
		if existing then
			task.spawn(retake, existing)
		end
	end
end

local function indexOf(name: string): number?
	for i, o in owners do
		if o.name == name then
			return i
		end
	end
	return nil
end

-- Declare that `name` is driving the camera. Suppresses the watchdog until the matching unclaim().
-- Re-claiming an existing owner just refreshes it.
function CameraKit.claim(name: string, scope: string?, priority: number?)
	local i = indexOf(name)
	if i then
		table.remove(owners, i)
	end
	strikes = 0
	unownedWarned = false
	claimSeq += 1
	table.insert(owners, {
		name = name,
		scope = scope or CameraKit.Scope.Global,
		priority = priority or CameraKit.Priority.Foreground,
		seq = claimSeq,
	})
end

local function topOwner()
	local best = nil
	for _, o in owners do
		if best == nil or o.priority > best.priority or (o.priority == best.priority and o.seq > best.seq) then
			best = o
		end
	end
	return best
end

-- `grace` overrides how long the watchdog stays quiet afterwards. Pass a longer one when the next
-- owner is expected but may take a while to arrive (a kart still streaming in at race start).
function CameraKit.unclaim(name: string, grace: number?)
	local i = indexOf(name)
	if i then
		table.remove(owners, i)
	end
	graceUntil = math.max(graceUntil, os.clock() + (grace or HANDOFF_GRACE))
end

function CameraKit.isOwned(): boolean
	return #owners > 0
end

-- True when `name` is the current top claimant, i.e. it should be the one writing to the camera.
-- Per-frame owners check this and park themselves when something else has taken over.
function CameraKit.isTop(name: string): boolean
	local top = topOwner()
	return top ~= nil and top.name == name
end

function CameraKit.topName(): string?
	local top = topOwner()
	return top and top.name
end

-- Drop one owner by name, whoever made the claim. For a parked owner that can prove the top claim is
-- dead (KartCamera watching its kart drive away under a frozen lens): unclaim() only ever removes
-- your own, and a claim whose controller was torn down has nobody left to call it.
function CameraKit.evict(name: string)
	local i = indexOf(name)
	if i then
		table.remove(owners, i)
		graceUntil = math.max(graceUntil, os.clock() + HANDOFF_GRACE)
	end
end

-- Drop every claim in `scope`. Used on the return to the lobby to retire match-scoped owners whose
-- controller was unloaded before it could unclaim.
function CameraKit.retireScope(scope: string)
	local retired: { string } = {}
	for i = #owners, 1, -1 do
		if owners[i].scope == scope then
			table.insert(retired, owners[i].name)
			table.remove(owners, i)
		end
	end
	-- Expected when the lobby return beats an owner's own teardown timer (WinnerShowcase), so not a warn.
	if #retired > 0 then
		Log.print(string.format("[CameraKit] retired %s claim(s) that were never unclaimed: %s",
			scope, table.concat(retired, ", ")))
	end
	graceUntil = math.max(graceUntil, os.clock() + HANDOFF_GRACE)
end

-- Nobody claims the camera => it must be the player's own default view. Anything else (left
-- Scriptable, or Custom still pointed at a despawned kart) is a stuck camera, so put it back.
-- The grace window lets a hand-off (kart switch, spectate -> own kart) unclaim and re-claim across a
-- few frames without the watchdog flashing the character cam in between.
local function watch(dt: number)
	accum += dt
	if accum < WATCH_INTERVAL then
		return
	end
	accum = 0
	local c = cam()
	if not c or #owners > 0 or os.clock() < graceUntil then
		strikes = 0
		return
	end
	local hum = localHumanoid()
	-- A RACER HAS NO CHARACTER (PlayerRider.stow), so bailing here disarmed this watchdog for exactly
	-- the state it exists to catch: nobody claiming and nothing writing CFrame, which is a lens frozen
	-- wherever the last owner left it. There is nothing to hand back to, so say so instead.
	if not hum then
		strikes += 1
		if strikes >= WATCH_STRIKES and not unownedWarned then
			unownedWarned = true
			Log.print("[CameraKit] camera is unowned with no character to hand it back to - nothing is driving the lens")
		end
		return
	end
	if c.CameraType == Enum.CameraType.Custom and c.CameraSubject == hum then
		strikes = 0
		return
	end
	strikes += 1
	if strikes >= WATCH_STRIKES then
		strikes = 0
		warn("[CameraKit] camera was left unowned - releasing to the default player camera")
		CameraKit.release()
	end
end

-- Roblox's PlayerModule only runs its transparency controller while one of ITS camera controllers is
-- active, and CameraType.Scriptable switches that off — so whatever LocalTransparencyModifier the
-- character is wearing at that instant is frozen there. Zoom to first person (parts at 1 = invisible),
-- then walk into training: the kart cam goes Scriptable and the player's own rider stays invisible for
-- as long as anything scripted drives the camera. Clearing it is safe — the module takes the property
-- back the moment the camera returns to Custom.
local function unfreezeLocalCharacter()
	local char = Players.LocalPlayer and Players.LocalPlayer.Character
	if not char then
		return
	end
	for _, d in char:GetDescendants() do
		if d:IsA("BasePart") or d:IsA("Decal") then
			(d :: any).LocalTransparencyModifier = 0
		end
	end
end

local typeConn: RBXScriptConnection? = nil

local function watchCameraType()
	if typeConn then
		typeConn:Disconnect()
		typeConn = nil
	end
	local c = cam()
	if not c then
		return
	end
	typeConn = c:GetPropertyChangedSignal("CameraType"):Connect(function()
		if c.CameraType ~= Enum.CameraType.Custom then
			task.defer(unfreezeLocalCharacter) -- after the module has stood its controller down
		end
	end)
end

if RunService:IsClient() then
	RunService.Heartbeat:Connect(watch)
	watchCameraType()
	Workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(watchCameraType)
end

return CameraKit
