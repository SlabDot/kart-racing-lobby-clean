--!strict
--@title: PropAnim
--[[@description:
	The wiring every animated lobby prop repeats: found by tag, moved by ONE render step that is
	connected only while the prop could be seen, and asked per frame whether a write is worth it.
	docs/lobby-props.md
]]

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Shared = script.Parent
local UIAnim = require(Shared:WaitForChild("UIAnim"))
local PlayerState = require(Shared:WaitForChild("PlayerState"))
local PerfMode = require(Shared:WaitForChild("PerfMode"))
local MotionTuning = require(Shared:WaitForChild("MotionTuning"))
local Conns = require(Shared:WaitForChild("Conns"))

local PropAnim = {}

-- A prop forty studs away written at 24Hz is indistinguishable from one written at 144. Time is carried in
-- the caller's accumulator, so a slower tick still moves it exactly as far per second.
local MID_HZ, FAR_HZ, PERF_HZ = 24, 8, 30
local PERF_RANGE_SCALE = 0.6
-- The screen test is the prop's CENTRE, so the margin has to cover its radius or the far edge pops in frame.
local SCREEN_MARGIN = 200

-- `owed` is the caller's accumulator; the rest are studs.
export type Lod = { owed: number, near: number, mid: number, cull: number }
export type Rig = { refresh: () -> () }

local perf = PerfMode.on()
PerfMode.onChanged(function()
	perf = PerfMode.on()
end)

function PropAnim.perf(): boolean
	return perf
end

local eyePart: BasePart? = nil -- held; this is asked every frame

-- Where the player is standing, falling back to the camera -- which is also the eye of a player with no
-- body at all: a drawn rider's character is destroyed for the whole of training and every match.
--
-- IN WORKSPACE, not merely parented. A character destroyed on the server unparents the MODEL, so its
-- root part keeps a parent on the client and a `.Parent` test holds that dead body forever: the eye
-- froze where the player last stood, and every prop further than `cull` from it stopped animating.
function PropAnim.eye(): Vector3?
	local held = eyePart
	if held and held:IsDescendantOf(Workspace) then
		return held.Position
	end
	local character = Players.LocalPlayer.Character
	local root = character and (character.PrimaryPart or character:FindFirstChild("HumanoidRootPart"))
	eyePart = if root and root:IsA("BasePart") and root:IsDescendantOf(Workspace) then root :: BasePart else nil
	if eyePart then
		return (eyePart :: BasePart).Position
	end
	local camera = Workspace.CurrentCamera
	return if camera then camera.CFrame.Position else nil
end

local function offScreen(center: Vector3): boolean
	local camera = Workspace.CurrentCamera
	if not camera then
		return false
	end
	local point, inFrame = camera:WorldToViewportPoint(center)
	if inFrame then
		return false
	end
	local size = camera.ViewportSize
	return point.Z <= 0
		or point.X < -SCREEN_MARGIN
		or point.X > size.X + SCREEN_MARGIN
		or point.Y < -SCREEN_MARGIN
		or point.Y > size.Y + SCREEN_MARGIN
end

-- How much time this prop is owed, or nil to leave it alone this frame; plus whether somebody is stood at
-- it. Time owed while it could not be seen is DROPPED, not banked: spending it in one frame on the way back
-- is a prop that jumps.
function PropAnim.due(prop: Lod, center: Vector3, at: Vector3?, dt: number): (number?, boolean)
	local distance = if at then (center - at).Magnitude else 0
	if distance > (if perf then prop.cull * PERF_RANGE_SCALE else prop.cull) then
		prop.owed = 0
		return nil, false
	end

	local near = distance <= prop.near
	local interval = if near then 0 elseif distance <= prop.mid then 1 / MID_HZ else 1 / FAR_HZ
	if perf then
		interval = math.max(interval, 1 / PERF_HZ)
	end
	prop.owed += dt
	if prop.owed < interval then
		return nil, near
	end
	-- Behind the tick gate, so scenery projects its centre 8 times a second rather than every frame.
	if offScreen(center) then
		prop.owed = 0
		return nil, near
	end

	local owed = prop.owed
	prop.owed = 0
	return owed, near
end

-- Binds every model wearing `tag`, now and later, and runs `step` on RenderStepped while the player is
-- somewhere the prop can be seen, the lobby motion rung allows `system`, and `ready()` says there is
-- something to move. refresh() re-asks that for a reason only the caller knows about.
function PropAnim.rig(opts: {
	tag: string,
	system: string,
	-- Which zones the prop moves in, when lobby-side is not the answer: the training room's golden
	-- wheels are the first props standing outside the lobby. Re-asked on every zone change.
	active: (() -> boolean)?,
	bind: (Model) -> (),
	unbind: (Model) -> (),
	ready: () -> boolean,
	step: (dt: number, at: Vector3?, clock: number) -> (),
}): Rig
	local conn: RBXScriptConnection? = nil
	local inZone = false

	-- Named for the MicroProfiler. Safe to annotate because `step` is a per-frame writer that never
	-- yields: an annotation lives on the current frame's stack, so a begin whose end is on the far side
	-- of a yield never closes (see Scripts/Network.luau, which is why remote handlers are unlabelled).
	local label = `Prop {opts.system}`

	local function frame(dt: number)
		-- No changed signal to hang off, so this one is asked per frame rather than gating the connect.
		if not UIAnim.isReduced() then
			debug.profilebegin(label)
			opts.step(dt, PropAnim.eye(), os.clock())
			debug.profileend()
		end
	end

	local function refresh()
		local on = inZone and not MotionTuning.lobbyStops(opts.system) and opts.ready()
		if on == (conn ~= nil) then
			return
		end
		if on then
			conn = RunService.RenderStepped:Connect(frame)
		else
			(conn :: RBXScriptConnection):Disconnect()
			conn = nil
		end
	end

	local unbind: (Instance) -> ()

	local function bind(inst: Instance)
		if inst:IsA("Model") and inst:IsDescendantOf(Workspace) then
			opts.bind(inst :: Model)
			refresh()
			-- The tag survives a replicated removal, so GetInstanceRemovedSignal is not what fires for a
			-- model the server drops or streaming takes -- leaving the world is.
			Conns.instance(inst, inst.AncestryChanged:Connect(function(_, parent)
				if not parent then
					unbind(inst)
				end
			end))
		end
	end

	-- No Workspace test here: the usual way a tag is dropped is the model leaving, and refusing to unbind
	-- one that has already gone is how a ledger leaks.
	function unbind(inst: Instance)
		if inst:IsA("Model") then
			opts.unbind(inst :: Model)
			refresh()
		end
	end

	PlayerState.observe(function()
		inZone = if opts.active then opts.active() else PlayerState.isLobby()
		refresh()
	end)
	MotionTuning.onChanged(refresh)

	for _, inst in CollectionService:GetTagged(opts.tag) do
		bind(inst)
	end
	CollectionService:GetInstanceAddedSignal(opts.tag):Connect(bind)
	CollectionService:GetInstanceRemovedSignal(opts.tag):Connect(unbind)

	return { refresh = refresh }
end

return PropAnim
