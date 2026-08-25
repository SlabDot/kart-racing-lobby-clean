--!strict
--@title: PhysicsGuard
--[[@description:
	Non-finite physics gate (see docs/anticheat.md). A client that owns an unanchored assembly can
	replicate NaN or infinite CFrame/velocity into it; the value spreads through the assembly and
	every client that touches it, and NaN survives every ordinary sanity check because comparisons
	against it are all false. This sweeps the parts a client can own -- character roots and the
	training props whose ownership is handed to a driver -- and resets any that stop being finite.

	Character roots register themselves. Anything else opts in via PhysicsGuard.watch, which is the
	entire integration: one call where ownership leaves the server.
]]

local Players = game:GetService("Players")

local Import = require(script:FindFirstAncestor("Services").Import)
local PlayerConns = require(script:FindFirstAncestor("Services").Core.PlayerConns)

local PhysicsGuard = {}

local SWEEP_PERIOD = 0.2
-- Parts examined per sweep. At a full server this list is tens of entries, so the cap never bites --
-- it exists so a future caller registering hundreds can't turn a 5Hz timer into a frame cost.
local SWEEP_BUDGET = 64
-- Squared, so the test needs no sqrt. NaN and inf both survive the multiply, which is the whole
-- point: one comparison catches both without a branch per component.
local MAX_POS_SQ = 1e7 * 1e7
local MAX_VEL_SQ = 1e5 * 1e5
-- Repairs before the owner is flagged. One is a physics engine having a bad moment (a degenerate
-- constraint can produce NaN with no client involved); a stream of them is not.
local FLAG_AT = 3
-- A client still writing NaN gets the part handed back and repaired again every sweep, so the line is
-- spaced out: the repair count it carries already says how many there were between two of them.
local WARN_GAP = 10

type Entry = {
	part: BasePart,
	safe: CFrame,
	owner: (() -> Player?)?,
	repairs: number,
	flagged: boolean,
	lastWarn: number,
}

local entries: { Entry } = {}
local byPart: { [BasePart]: Entry } = {}
local cursor = 1

local function finiteSq(v: Vector3, limitSq: number): boolean
	local m = v.X * v.X + v.Y * v.Y + v.Z * v.Z
	return m == m and m <= limitSq
end

-- Rotation is checked as well as position: a NaN'd orientation with a finite pivot still poisons
-- every assembly it touches, and it is what a fling exploit actually writes.
local function isSane(part: BasePart): boolean
	local cf = part.CFrame
	return finiteSq(cf.Position, MAX_POS_SQ)
		and finiteSq(cf.LookVector, 4)
		and finiteSq(cf.UpVector, 4)
		and finiteSq(part.AssemblyLinearVelocity, MAX_VEL_SQ)
		and finiteSq(part.AssemblyAngularVelocity, MAX_VEL_SQ)
end

local function repair(entry: Entry)
	local part = entry.part
	entry.repairs += 1
	part.AssemblyLinearVelocity = Vector3.zero
	part.AssemblyAngularVelocity = Vector3.zero
	part.CFrame = entry.safe
	-- Ownership goes back to the server. Both prop services reassign it from their own proximity loop
	-- within a second or so, so this is a pause rather than a confiscation -- and if the client is
	-- still writing NaN, it gets handed back and taken away again instead of holding a poisoned part.
	pcall(function()
		part:SetNetworkOwner(nil)
	end)

	local player = if entry.owner then entry.owner() else nil
	if os.clock() - entry.lastWarn >= WARN_GAP then
		entry.lastWarn = os.clock()
		warn(string.format("[PhysicsGuard] reset non-finite physics on %s (repair #%d%s)",
			part:GetFullName(), entry.repairs, if player then ", owner " .. player.Name else ""))
	end
	if player and not entry.flagged and entry.repairs >= FLAG_AT then
		entry.flagged = true
		Import("Honeypot").flag(player, "physics-nonfinite",
			string.format("%d non-finite resets on %s", entry.repairs, part.Name))
	end
end

-- `owner` resolves who is driving the part RIGHT NOW; the prop services hand ownership around, so a
-- player captured at watch time would be the wrong one to flag by the time anything goes wrong.
function PhysicsGuard.watch(part: BasePart, owner: (() -> Player?)?)
	if byPart[part] then
		return
	end
	local entry: Entry = {
		part = part,
		safe = if isSane(part) then part.CFrame else CFrame.new(part.Position),
		owner = owner,
		repairs = 0,
		flagged = false,
		lastWarn = -math.huge,
	}
	byPart[part] = entry
	table.insert(entries, entry)
end

function PhysicsGuard.unwatch(part: BasePart)
	local entry = byPart[part]
	if not entry then
		return
	end
	byPart[part] = nil
	local index = table.find(entries, entry)
	if index then
		table.remove(entries, index)
	end
end

-- Round-robin rather than a full pass per tick, so cost is a function of SWEEP_BUDGET and nothing
-- else. `cursor` walks the list across sweeps and survives removals by being clamped, not reset --
-- restarting at 1 on every removal would starve the tail of the list.
local function sweep()
	local total = #entries
	if total == 0 then
		return
	end
	if cursor > total then
		cursor = 1
	end
	for _ = 1, math.min(SWEEP_BUDGET, total) do
		local entry = entries[cursor]
		if not entry then
			break
		end
		local part = entry.part
		if not part.Parent then
			PhysicsGuard.unwatch(part)
			total -= 1
			if total == 0 then
				return
			end
			if cursor > total then
				cursor = 1
			end
			continue
		end
		if isSane(part) then
			entry.safe = part.CFrame
		else
			repair(entry)
		end
		cursor += 1
		if cursor > total then
			cursor = 1
		end
	end
end

local function watchCharacter(player: Player, character: Model)
	local root = character:WaitForChild("HumanoidRootPart", 10) :: BasePart?
	if not root then
		return
	end
	-- A character is one welded assembly, so its root carries the whole rig's physics -- watching the
	-- limbs individually would multiply the cost for no extra coverage.
	PhysicsGuard.watch(root, function()
		return player
	end)
end

function PhysicsGuard:Start()
	local function bind(player: Player)
		PlayerConns.track(player, player.CharacterAdded:Connect(function(character)
			task.spawn(watchCharacter, player, character)
		end))
		if player.Character then
			task.spawn(watchCharacter, player, player.Character)
		end
	end
	for _, player in Players:GetPlayers() do
		bind(player)
	end
	Players.PlayerAdded:Connect(bind)

	task.spawn(function()
		while true do
			task.wait(SWEEP_PERIOD)
			sweep()
		end
	end)
end

return PhysicsGuard
