--!strict
--@title: PropAnim
--@description: The shared setup for moving lobby props. Props are found by tag, only animate while you
-- could see them, and update less often the further away they are. See docs/lobby-props.md.

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Conns = require(script.Parent.Conns)
local MotionTuning = require(script.Parent.MotionTuning)
local PerfMode = require(script.Parent.PerfMode)
local PlayerState = require(script.Parent.PlayerState)
local UIAnim = require(script.Parent.UIAnim)

local MID_HZ = 24
local FAR_HZ = 8
local PERF_HZ = 30
local PERF_RANGE_SCALE = 0.6
local SCREEN_MARGIN = 200 -- we only check the prop's centre, so leave room for its size

export type Lod = { owed: number, near: number, mid: number, cull: number }
export type Rig = { refresh: () -> () }
export type RigOptions = {
	tag: string,
	system: string,
	active: (() -> boolean)?,
	bind: (Model) -> (),
	unbind: (Model) -> (),
	ready: () -> boolean,
	step: (dt: number, at: Vector3?, clock: number) -> (),
}

local eyePart: BasePart? = nil

local PropAnim = {}

function PropAnim.perf(): boolean
	return PerfMode.on()
end

local function characterRoot(): BasePart?
	local character = Players.LocalPlayer.Character
	local root = character and (character.PrimaryPart or character:FindFirstChild("HumanoidRootPart"))
	-- A character the server destroyed can leave its parts behind, so check it's really in Workspace.
	if root and root:IsA("BasePart") and root:IsDescendantOf(Workspace) then
		return root
	end
	return nil
end

-- Where the player is, or where the camera is if they have no character (e.g. while driving).
function PropAnim.eye(): Vector3?
	local held = eyePart
	if not (held and held:IsDescendantOf(Workspace)) then
		held = characterRoot()
		eyePart = held
	end
	if held then
		return held.Position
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

local function tickInterval(distance: number, prop: Lod, perf: boolean): number
	local interval = if distance <= prop.near then 0 elseif distance <= prop.mid then 1 / MID_HZ else 1 / FAR_HZ
	return if perf then math.max(interval, 1 / PERF_HZ) else interval
end

local function drain(prop: Lod): number
	local owed = prop.owed
	prop.owed = 0
	return owed
end

-- Returns how much time the prop should move by (nil = skip this frame) and whether the player is near.
-- Time spent out of view is thrown away, otherwise the prop would jump when you look back.
function PropAnim.due(prop: Lod, center: Vector3, at: Vector3?, dt: number): (number?, boolean)
	local perf = PerfMode.on()
	local distance = if at then (center - at).Magnitude else 0
	if distance > prop.cull * (if perf then PERF_RANGE_SCALE else 1) then
		drain(prop)
		return nil, false
	end

	local near = distance <= prop.near
	prop.owed += dt
	if prop.owed < tickInterval(distance, prop, perf) then
		return nil, near
	end
	if offScreen(center) then
		drain(prop)
		return nil, near
	end
	return drain(prop), near
end

function PropAnim.rig(options: RigOptions): Rig
	local label = `Prop {options.system}`
	local conn: RBXScriptConnection? = nil
	local inZone = false

	local function frame(dt: number)
		if UIAnim.isReduced() then
			return
		end
		-- Fine to profile, because `step` never waits, so it starts and ends in the same frame.
		debug.profilebegin(label)
		options.step(dt, PropAnim.eye(), os.clock())
		debug.profileend()
	end

	local function refresh()
		local shouldRun = inZone and not MotionTuning.lobbyStops(options.system) and options.ready()
		if shouldRun and not conn then
			conn = RunService.RenderStepped:Connect(frame)
		elseif not shouldRun and conn then
			conn:Disconnect()
			conn = nil
		end
	end

	-- Don't check Workspace here: by the time a tag goes, the model has usually already left.
	local function unbind(inst: Instance)
		if inst:IsA("Model") then
			options.unbind(inst)
			refresh()
		end
	end

	local function bind(inst: Instance)
		if not (inst:IsA("Model") and inst:IsDescendantOf(Workspace)) then
			return
		end
		options.bind(inst)
		refresh()
		-- When the server removes a model it keeps its tag, so the tag-removed event never fires.
		Conns.instance(inst, inst.AncestryChanged:Connect(function(_, parent)
			if not parent then
				unbind(inst)
			end
		end))
	end

	PlayerState.observe(function()
		inZone = if options.active then options.active() else PlayerState.isLobby()
		refresh()
	end)
	MotionTuning.onChanged(refresh)

	for _, inst in CollectionService:GetTagged(options.tag) do
		bind(inst)
	end
	CollectionService:GetInstanceAddedSignal(options.tag):Connect(bind)
	CollectionService:GetInstanceRemovedSignal(options.tag):Connect(unbind)

	return { refresh = refresh }
end

return PropAnim
