--!strict
--@title: Abilities.FreakyFriday
--[[
	A position SHUFFLE: the caster + up to (MaxParticipants-1) nearest racers in range
	rotate one seat around a cycle (1→2→3→4→1) — 2 racers is the classic swap, 3-4 is
	freaky chaos. During the wind-up each participant gets its own colour-coded arrow
	marker spinning + bobbing above it (authored VFX/<n> Arrow) and a "disappear" cue;
	then everyone GLIDES smoothly to the next seat (keeping their momentum) with a dust
	poof + "summon" cue on arrival. The glide is server-authoritative via Effects.swap.
]]

local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))

local Debris = game:GetService("Debris")
local RunService = game:GetService("RunService")
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local Effects = require(script.Parent.Util:WaitForChild("Effects"))
local Scope = require(script.Parent.Util:WaitForChild("Scope"))

local RANGE = 60
local MAX_PARTICIPANTS = 4
local WINDUP = 0.45 -- arrows charge above each kart
local SWAP_TIME = 0.35 -- smooth glide to the next seat
local ARROW_HEIGHT = 6 -- studs above each kart
-- One coloured arrow marker per swap slot (authored under FreakyFriday/VFX).
local ARROW_NAMES = { "1st Arrow", "2nd Arrow", "3rd Arrow", "4thArrow" }
-- Funk: arrows spin + bob while charging.
local ARROW_SPIN = 5 -- rad/sec
local ARROW_BOB = 0.6 -- studs

type Participant = { kart: Model, body: BasePart }

-- Caster + the nearest opponents in range, capped at MAX_PARTICIPANTS, in cycle order.
-- An admin force (ctx.forcedVictimId) makes it a plain caster↔target pair.
local function gatherParticipants(ownerId: number, ctx: any): { Participant }
	local out: { Participant } = {}
	local activator = Karts.findByOwner(ownerId)
	local actBody = Karts.getBody(activator)
	if not activator or not actBody then
		return out
	end
	table.insert(out, { kart = activator, body = actBody })

	if ctx and ctx.forcedVictimId then
		local v = Karts.findByOwner(ctx.forcedVictimId)
		local vb = Karts.getBody(v)
		if v and vb then
			table.insert(out, { kart = v, body = vb })
		end
		return out
	end

	local opps: { { kart: Model, body: BasePart, d: number } } = {}
	for _, o in Karts.opponents(ownerId) do
		if o.body then
			local d = (o.body.Position - actBody.Position).Magnitude
			if d <= RANGE then
				table.insert(opps, { kart = o.kart, body = o.body, d = d })
			end
		end
	end
	table.sort(opps, function(a, b)
		return a.d < b.d
	end)
	for i = 1, math.min(MAX_PARTICIPANTS - 1, #opps) do
		table.insert(out, { kart = opps[i].kart, body = opps[i].body })
	end
	return out
end

local function setEmitters(root: Instance, on: boolean)
	for _, d in root:GetDescendants() do
		if d:IsA("ParticleEmitter") then
			d.Enabled = on
		end
	end
end

-- Authored arrow marker hovering above `body`, emitters on. Returns it (or nil).
local function spawnArrow(body: BasePart, name: string): Attachment?
	local att = Assets.get("FreakyFriday", "VFX/" .. name)
	if not (att and att:IsA("Attachment")) then
		if att then
			att:Destroy()
		end
		return nil
	end
	att.Position = Vector3.new(0, ARROW_HEIGHT, 0)
	att.Parent = body
	setEmitters(att, true)
	return att
end

-- Authored DustPlump poof at a world position (Attachment ridden by a temp anchor part).
local function dustAt(pos: Vector3)
	local dust = Assets.get("FreakyFriday", "VFX/DustPlump")
	if not dust then
		return
	end
	local host = Instance.new("Part")
	host.Size = Vector3.one
	host.Transparency = 1
	host.Anchored = true
	host.CanCollide = false
	host.CanQuery = false
	host.CanTouch = false
	host.CFrame = CFrame.new(pos)
	dust.Parent = host
	host.Parent = workspace
	setEmitters(host, true)
	task.delay(0.45, function()
		setEmitters(host, false)
	end)
	Debris:AddItem(host, 2.5)
end

-- "Car Disappear" / "Car Summon" cues (tolerant of the dump's spelling).
local function playDisappear(parent: Instance)
	if not Assets.playSound("FreakyFriday", "Car Disappear", parent, 0.8) then
		Assets.playSound("FreakyFriday", "Car Dissapear", parent, 0.8)
	end
end

return Runtime.compile({
	Id = "FreakyFriday",
	Disabled = true, -- parked: out of the active roster (see Abilities/init.luau)
	Name = "Freaky Friday",
	Icon = "🔄",
	Description = "Shuffle places with up to 3 nearby racers at once.",
	Cooldown = 20.0,
	Shape = "nearest",
	Range = RANGE,
	requireTarget = true,

	-- VFX + sound handled in OnActivated.
	Steps = {},

	-- The shuffle: after WINDUP, recapture everyone's current spot and GLIDE each kart to
	-- the next one's (cyclic), smoothly + keeping momentum.
	OnServerActivated = function(ownerId: number, ctx: any)
		local parts = gatherParticipants(ownerId, ctx)
		if #parts < 2 then
			return
		end
		task.delay(WINDUP, function()
			local pos: { Vector3 } = {}
			for i, p in parts do
				if not p.body.Parent then
					return
				end
				pos[i] = p.body.Position
			end
			local n = #parts
			for i, p in parts do
				Effects.swap(p.kart, pos[(i % n) + 1], SWAP_TIME)
			end
		end)
	end,

	OnActivated = function(ownerId: number, _abilityId: string, _kartModel: Model?, ctx: any)
		local parts = gatherParticipants(ownerId, ctx)
		if #parts < 2 then
			return
		end

		local scope = Scope.new()
		local syncT = os.clock()
		local arrows: { Attachment } = {}
		for i, p in parts do
			local att = spawnArrow(p.body, ARROW_NAMES[((i - 1) % #ARROW_NAMES) + 1])
			if att then
				scope:Add(att)
				table.insert(arrows, att)
			end
			playDisappear(p.body)
			dustAt(p.body.Position)
		end

		-- Funky: spin + bob each arrow while it charges.
		scope:Connect(RunService.Heartbeat, function()
			local e = os.clock() - syncT
			for i, att in arrows do
				if att.Parent then
					att.CFrame = CFrame.new(0, ARROW_HEIGHT + math.sin(e * 6 + i) * ARROW_BOB, 0)
						* CFrame.Angles(0, e * ARROW_SPIN, 0)
				end
			end
		end)

		-- Glide starts: kill the arrow particles so the swap reads clean.
		task.delay(WINDUP, function()
			for _, att in arrows do
				setEmitters(att, false)
			end
		end)

		-- Arrival: dust poof + summon cue where each kart has glided to.
		task.delay(WINDUP + SWAP_TIME, function()
			for _, p in parts do
				if p.body.Parent then
					dustAt(p.body.Position)
					Assets.playSound("FreakyFriday", "Car Summon", p.body, 0.8)
				end
			end
		end)

		scope:CleanAfter(WINDUP + SWAP_TIME + 0.8)
	end,
})
