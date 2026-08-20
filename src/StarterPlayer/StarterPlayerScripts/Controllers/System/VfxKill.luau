--!strict
--@title: VfxKill
--[[@description:
	Staff diagnostic (Settings > Karts > All VFX): switches off every world VFX emitter in Workspace
	so a frame-rate problem can be attributed to them or ruled out in one toggle. Client-local and
	fully reversible -- only emitters this module actually disabled are restored, so anything already
	off for its own reasons stays off.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local VfxKill = {}

local ATTR = "Setting_VfxOff"

local CLASSES = {
	ParticleEmitter = true,
	Trail = true,
	Beam = true,
	Smoke = true,
	Fire = true,
	Sparkles = true,
	Highlight = true,
}

-- Kart cosmetic drivers re-enable their emitters every frame (see Effects/VfxGate), so a one-shot
-- sweep loses the race against them. Re-asserting over the recorded set only -- never a fresh
-- Workspace walk -- keeps the cost bounded and off the measurement being taken.
local REASSERT_PERIOD = 0.5

local disabled: { [Instance]: true } = {}
local addedConn: RBXScriptConnection? = nil
local reassertConn: RBXScriptConnection? = nil
local on = false

local function silence(inst: Instance)
	if not CLASSES[inst.ClassName] or disabled[inst] then
		return
	end
	if (inst :: any).Enabled ~= true then
		return
	end
	;(inst :: any).Enabled = false
	disabled[inst] = true
end

local function stop()
	if addedConn then
		addedConn:Disconnect()
		addedConn = nil
	end
	if reassertConn then
		reassertConn:Disconnect()
		reassertConn = nil
	end
	for inst in disabled do
		if inst.Parent then
			(inst :: any).Enabled = true
		end
	end
	table.clear(disabled)
end

local function start()
	for _, d in workspace:GetDescendants() do
		silence(d)
	end
	addedConn = workspace.DescendantAdded:Connect(silence)

	local elapsed = 0
	reassertConn = RunService.Heartbeat:Connect(function(dt)
		elapsed += dt
		if elapsed < REASSERT_PERIOD then
			return
		end
		elapsed = 0
		for inst in disabled do
			if inst.Parent == nil then
				disabled[inst] = nil
			elseif (inst :: any).Enabled then
				(inst :: any).Enabled = false
			end
		end
	end)
end

local function sync()
	local want = Players.LocalPlayer:GetAttribute(ATTR) == true
	if want == on then
		return
	end
	on = want
	if want then
		start()
	else
		stop()
	end
end

function VfxKill:Init() end

function VfxKill:Start()
	Players.LocalPlayer:GetAttributeChangedSignal(ATTR):Connect(sync)
	sync()
end

return VfxKill
