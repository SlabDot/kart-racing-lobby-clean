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

	Typical use: push() on open, moveTo() to your view, pop() on close.
]]

local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")

local CameraKit = {}

local DEFAULT_TWEEN = TweenInfo.new(0.7, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)

local stack: { { cframe: CFrame, cameraType: Enum.CameraType, fov: number } } = {}
local active: Tween? = nil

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
		-- Only restore the type if we actually arrived (a cancel = something else took the camera).
		if state == Enum.PlaybackState.Completed then
			c.CameraType = saved.cameraType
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

-- Convenience: a CFrame at `from` looking at `target`.
function CameraKit.lookAt(from: Vector3, target: Vector3): CFrame
	return CFrame.lookAt(from, target)
end

return CameraKit
