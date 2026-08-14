--!strict
--@title: RampTestBot
--[[@description:
	Debug rig for remote-kart RENDERING. Drives one dummy kart back and forth between two markers you
	place yourself, so a second client can watch a remote kart climb and descend the same slope on a
	loop. A parked training dummy never exercises that path, and a real match is too fiddly to stage.

	Place `Workspace.RampTest.A` and `.B` anywhere (drag them onto a ramp), then set
	workspace.Kart_RampTest = true. Speed is workspace.Kart_RampTestSpeed (default 110).
	Pairs with the client trace behind workspace.Kart_RemoteYLog.

	Debug only: does nothing at all until armed, and tears the dummy down when disarmed.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Log = require(ReplicatedStorage.Scripts.Log)
local Import = require(script:FindFirstAncestor("Services").Import)

local RampTestBot = {}

local ARM_ATTR = "Kart_RampTest"
local SPEED_ATTR = "Kart_RampTestSpeed"
-- Return leg drives BACKWARDS (facing held toward B) rather than turning round. Default on: reversing
-- down a slope is the case this rig exists to reproduce. Set false for a plain there-and-back.
local REVERSE_ATTR = "Kart_RampTestReverse"
-- Reaching B snaps back to A rather than driving home. Default ON: it makes the run a clean, repeatable
-- one-way climb, which is what you actually want to watch. Set false for the two-way version, where
-- REVERSE_ATTR then decides whether the return leg reverses or turns round.
local RESPAWN_ATTR = "Kart_RampTestRespawn"
-- Beat at A after a snap, so the climb reads as a fresh run rather than one continuous smear.
local RESPAWN_PAUSE = 0.6
-- Hard cap on how long one run lasts before it snaps back anyway (workspace.Kart_RampTestRespawnEvery).
-- Without it a kart that can't climb what it was pointed at grinds against it indefinitely.
local RESPAWN_EVERY_ATTR = "Kart_RampTestRespawnEvery"
local DEFAULT_RESPAWN_EVERY = 4
local DEFAULT_SPEED = 110
-- Margin at each end of the A->B axis, measured along it. Height is ignored entirely: the markers sit
-- wherever you dropped them and the kart is on the surface, so a 3D test could never arrive.
local ARRIVE_STUDS = 12
-- Distance from each end over which the cruise tapers off, and the floor it tapers to. Sized to stop
-- a run up a ramp crest launching: it has to bleed the climb off before the lip, not at it.
local SLOW_ZONE_STUDS = 35
local SLOW_MIN_FRACTION = 0.22
local DRIVE_INTERVAL = 0.1 -- re-assert heading/speed; a locked dummy coasts down between pushes

local ownerId: number? = nil
local running = false

local function markers(): (BasePart?, BasePart?)
	local root = workspace:FindFirstChild("RampTest")
	if not root then
		return nil, nil
	end
	local a = root:FindFirstChild("A")
	local b = root:FindFirstChild("B")
	return (if a and a:IsA("BasePart") then a else nil), (if b and b:IsA("BasePart") then b else nil)
end

local function stop()
	running = false
	local id = ownerId
	ownerId = nil
	if id then
		Import("BotDriver").despawnDummy(id)
		Log.print("[RampTestBot] stopped")
	end
end

local function start()
	local a, b = markers()
	if not (a and b) then
		warn("[RampTestBot] needs Workspace.RampTest.A and .B (two Parts) — not found")
		return
	end
	local BotDriver = Import("BotDriver")
	-- Spawned slightly above A: the dummy settles onto whatever surface is under the marker, so the
	-- marker can be dropped roughly rather than placed exactly on the ramp face.
	local spawned = BotDriver.spawnDummies({ { cf = CFrame.new(a.Position + Vector3.new(0, 5, 0)) } })
	local first = spawned[1]
	if not first then
		warn("[RampTestBot] BotDriver refused to spawn a dummy")
		return
	end
	local id = first.model:GetAttribute("OwnerUserId")
	if typeof(id) ~= "number" then
		warn("[RampTestBot] spawned dummy has no OwnerUserId")
		return
	end
	ownerId = id
	running = true
	Log.printf("[RampTestBot] driving dummy %d between A and B — arm Kart_RemoteYLog on the watching client", id)

	task.spawn(function()
		local headingToB = true
		local lastResetAt = os.clock()
		while running and ownerId == id do
			local mA, mB = markers()
			local model = first.model
			if not (mA and mB and model.Parent) then
				stop()
				return
			end
			local pos = model:GetPivot().Position
			-- Turn round by PROJECTION onto the A->B axis, not by a radius. At 110 studs/s this loop
			-- steps ~11 studs, so any radius small enough to be a turn-around point is one the kart can
			-- jump straight over -- which is exactly "it doesn't stop at B", it sails past and keeps
			-- going. Past the end of the axis is a condition it cannot skip.
			local axis = Vector3.new(mB.Position.X - mA.Position.X, 0, mB.Position.Z - mA.Position.Z)
			local len = axis.Magnitude
			if len < 1 then
				warn("[RampTestBot] A and B are on top of each other — move them apart")
				task.wait(1)
				continue
			end
			local dir = axis / len
			local along = (pos.X - mA.Position.X) * dir.X + (pos.Z - mA.Position.Z) * dir.Z

			-- RESPAWN MODE (default): reaching B snaps the kart straight back to A and it runs the slope
			-- again. Nothing has to be steered downhill, so it cannot launch off a lip, reverse into a
			-- wall or wander -- every failure this rig has had was on the return leg. resetDummy puts it
			-- on `home`, which is where the rig spawned it, i.e. A. Re-arm after moving A so home follows.
			if workspace:GetAttribute(RESPAWN_ATTR) ~= false then
				-- Back to A on EITHER condition: reached B, or the run timed out. The timer is what makes
				-- this self-recovering -- a kart that stalls against geometry it can't climb, or gets
				-- knocked off the line, never reaches B and would otherwise grind there forever. Every
				-- lap starts clean from A regardless.
				local interval = math.clamp(tonumber(workspace:GetAttribute(RESPAWN_EVERY_ATTR)) or DEFAULT_RESPAWN_EVERY, 1, 60)
				if along >= len - ARRIVE_STUDS or os.clock() - lastResetAt >= interval then
					BotDriver.resetDummy(id)
					lastResetAt = os.clock()
					headingToB = true
					task.wait(RESPAWN_PAUSE)
					continue
				end
				headingToB = true
			elseif headingToB and along >= len - ARRIVE_STUDS then
				headingToB = false
			elseif not headingToB and along <= ARRIVE_STUDS then
				headingToB = true
			end

			local speed = tonumber(workspace:GetAttribute(SPEED_ATTR)) or DEFAULT_SPEED
			-- Ease off approaching whichever end we are running at. Flat out into a ramp crest the sim
			-- does the right thing and TAKES OFF (climbVY ~40 at 110 studs/s up a 37 deg slope) -- and a
			-- kart in the air is driven by airHorizontalVel, which aimDummy has no authority over, so it
			-- sails past the marker and the turn-around can do nothing about it. Braking into the end
			-- keeps it on the surface, which is the whole point of the rig.
			local remaining = if headingToB then (len - along) else along
			speed *= math.clamp(remaining / SLOW_ZONE_STUDS, SLOW_MIN_FRACTION, 1)
			-- Return leg REVERSES by default: the kart keeps facing B and drives backwards down to A
			-- (negative velocity along its own facing), which is the case that started all this. Set
			-- Kart_RampTestReverse = false to have it turn round and drive forwards instead.
			local reverseBack = workspace:GetAttribute(REVERSE_ATTR) ~= false
			local face, signed
			if headingToB then
				face, signed = mB.Position - pos, speed
			elseif reverseBack then
				face, signed = mB.Position - pos, -speed
			else
				face, signed = mA.Position - pos, speed
			end
			-- aimDummy, not pushDummy: a shove only sets the travel direction, and the grounded sim
			-- pulls that back toward the chassis heading, which a locked dummy never turns -- so a
			-- pushed dummy drives off along its spawn facing and never reaches either marker.
			BotDriver.aimDummy(id, face, signed)
			task.wait(DRIVE_INTERVAL)
		end
	end)
end

function RampTestBot:Start()
	if not RunService:IsServer() then
		return
	end
	workspace:GetAttributeChangedSignal(ARM_ATTR):Connect(function()
		if workspace:GetAttribute(ARM_ATTR) == true then
			if not running then
				start()
			end
		else
			stop()
		end
	end)
	if workspace:GetAttribute(ARM_ATTR) == true then
		task.defer(start)
	end
end

return RampTestBot
