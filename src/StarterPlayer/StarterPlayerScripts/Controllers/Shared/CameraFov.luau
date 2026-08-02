--!strict
--@title: CameraFov
--[[@description:
	The Settings FOV preference (Setting_Fov, a degree offset) in one place: cached for the scripted
	cameras that add it to their own framing, and written straight onto the default character camera —
	which has no owner, so on foot (lobby, training, walking the pits) nothing else would ever apply it.
]]

local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")

local CameraFov = {}

local RANGE = 20
local DEFAULT_FOV = 70 -- the engine's own default; the "Normal" option is offset 0

local player = Players.LocalPlayer
local offset = 0
local subs: { (number) -> () } = {}
local started = false

function CameraFov.offset(): number
	return offset
end

-- Where the default character camera sits, so an additive on-foot effect (the lobby dash) knows
-- what it is adding to and what to hand back.
function CameraFov.base(): number
	return DEFAULT_FOV + offset
end

function CameraFov.onChanged(fn: (number) -> ())
	table.insert(subs, fn)
end

local function applyDefault()
	local cam = Workspace.CurrentCamera
	if cam and cam.CameraType ~= Enum.CameraType.Scriptable then
		cam.FieldOfView = DEFAULT_FOV + offset
	end
end

local function read()
	local v = player:GetAttribute("Setting_Fov")
	offset = if typeof(v) == "number" then math.clamp(v, -RANGE, RANGE) else 0
	applyDefault()
	for _, fn in subs do
		task.spawn(fn, offset)
	end
end

function CameraFov.start()
	if started then
		return
	end
	started = true
	read()
	player:GetAttributeChangedSignal("Setting_Fov"):Connect(read)

	local typeConn: RBXScriptConnection? = nil
	local function watchCamera()
		if typeConn then
			typeConn:Disconnect()
		end
		local cam = Workspace.CurrentCamera
		-- Handing back from a scripted camera (kart, garage) restores the FOV it saved, not ours.
		typeConn = if cam then cam:GetPropertyChangedSignal("CameraType"):Connect(applyDefault) else nil
		applyDefault()
	end
	watchCamera()
	Workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(watchCamera)
	player.CharacterAdded:Connect(applyDefault)
end

return CameraFov
