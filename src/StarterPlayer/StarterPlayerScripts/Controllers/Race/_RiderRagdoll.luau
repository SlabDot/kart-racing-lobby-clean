--!strict
--@title: _RiderRagdoll
--[[@description:
	Throwing a drawn rider out of its kart and putting it back (wreck, black hole). The rider never leaves
	the seat: a clone ragdolls while the seated one is hidden. Pure helper.
]]

local PhysicsService = game:GetService("PhysicsService")
local RunService = game:GetService("RunService")

local RiderRagdoll = {}

-- Collides with the world, passes through every kart group (KartService/Physics/Groups).
local RAGDOLL_GROUP = "BounceBall"

local decalRest: { [Instance]: number } = setmetatable({}, { __mode = "k" }) :: any
local guiRest: { [Instance]: boolean } = setmetatable({}, { __mode = "k" }) :: any
local rng = Random.new()

-- Decals and GUIs ignore LocalTransparencyModifier, so a face or the rear name plate would hang in the air.
function RiderRagdoll.paint(root: Instance, hide: boolean)
	for _, d in root:GetDescendants() do
		if d:IsA("BasePart") then
			d.LocalTransparencyModifier = if hide then 1 else 0
		elseif d:IsA("LayerCollector") then
			if hide then
				if guiRest[d] == nil then
					guiRest[d] = d.Enabled
				end
				d.Enabled = false
			elseif guiRest[d] ~= nil then
				d.Enabled = guiRest[d]
				guiRest[d] = nil
			end
		elseif d:IsA("Decal") then
			if hide then
				if decalRest[d] == nil then
					decalRest[d] = d.Transparency
				end
				d.Transparency = 1
			elseif decalRest[d] ~= nil then
				d.Transparency = decalRest[d]
				decalRest[d] = nil
			end
		end
	end
end

function RiderRagdoll.jointed(rig: Model): boolean
	return rig:FindFirstChildWhichIsA("Motor6D", true) ~= nil
		or rig:FindFirstChildWhichIsA("AnimationConstraint", true) ~= nil
end

-- `bounce` (0..1 elasticity) makes the body rebound off the road instead of landing dead.
function RiderRagdoll.spawn(rig: Model, launch: Vector3, spin: number, bounce: number?): (Model, { BasePart })
	local source = rig:GetDescendants()
	local body = rig:Clone()
	-- The clone carries the rider's tags, and the root-motion pin would keep posing it.
	for _, t in body:GetTags() do
		body:RemoveTag(t)
	end
	local root = body:FindFirstChild("HumanoidRootPart")
	local hum = body:FindFirstChildOfClass("Humanoid")
	if hum then
		-- A standing Humanoid balances and damps its root; welded into a rolling kart it pins the whole assembly.
		hum.PlatformStand = true
	end
	local physics = if bounce then PhysicalProperties.new(0.7, 0.3, bounce, 1, 100) else nil
	local angular = Vector3.new(rng:NextNumber(-1, 1), rng:NextNumber(-1, 1), rng:NextNumber(-1, 1)) * spin
	local parts: { BasePart } = {}
	local copied = body:GetDescendants()
	for i, d in copied do
		if d:IsA("Motor6D") and d.Part0 and d.Part1 then
			local a0 = Instance.new("Attachment")
			a0.CFrame = d.C0
			a0.Parent = d.Part0
			local a1 = Instance.new("Attachment")
			a1.CFrame = d.C1
			a1.Parent = d.Part1
			local socket = Instance.new("BallSocketConstraint")
			socket.Attachment0 = a0
			socket.Attachment1 = a1
			socket.LimitsEnabled = true
			socket.TwistLimitsEnabled = true
			socket.UpperAngle = 40
			socket.Parent = d.Part0
			d.Enabled = false
		elseif d:IsA("AnimationConstraint") and d.Parent and d.Parent:FindFirstChild(d.Name .. "BallSocket") then
			-- Real avatars ship an idle socket beside each joint; the Root has none and stays on.
			d.Enabled = false
		elseif d:IsA("Decal") then
			-- A rider already hidden by paint() clones with its face blanked.
			local rest = decalRest[source[i]]
			if rest then
				d.Transparency = rest
			end
		elseif d:IsA("BasePart") then
			d.Anchored = false
			d.Massless = false
			d.CanCollide = d ~= root
			d.LocalTransparencyModifier = 0
			if physics then
				d.CustomPhysicalProperties = physics
			end
			if PhysicsService:IsCollisionGroupRegistered(RAGDOLL_GROUP) then
				d.CollisionGroup = RAGDOLL_GROUP
			end
			table.insert(parts, d)
		end
	end
	body.Parent = rig.Parent
	for _, p in parts do
		p.AssemblyLinearVelocity = launch
		p.AssemblyAngularVelocity = angular
	end
	return body, parts
end

-- Knock every hat and hair piece loose so it tumbles off on its own.
function RiderRagdoll.popAccessories(body: Model, speed: number)
	for _, acc in body:GetChildren() do
		if not acc:IsA("Accessory") then
			continue
		end
		local handle = acc:FindFirstChild("Handle")
		if not (handle and handle:IsA("BasePart")) then
			continue
		end
		for _, j in handle:GetChildren() do
			if j:IsA("JointInstance") or j:IsA("WeldConstraint") or j:IsA("RigidConstraint") then
				j:Destroy()
			end
		end
		handle.CanCollide = true
		handle.AssemblyLinearVelocity += Vector3.new(rng:NextNumber(-1, 1), 1.5, rng:NextNumber(-1, 1)) * speed
		handle.AssemblyAngularVelocity = Vector3.new(rng:NextNumber(-20, 20), rng:NextNumber(-20, 20), rng:NextNumber(-20, 20))
	end
end

-- A random kick per limb, scaled by its own mass so arms and legs flail equally hard.
function RiderRagdoll.flail(parts: { BasePart }, strength: number)
	for _, p in parts do
		if p.Parent and not p.Anchored then
			local kick = Vector3.new(rng:NextNumber(-1, 1), rng:NextNumber(-0.3, 1), rng:NextNumber(-1, 1))
			p:ApplyImpulse(kick * strength * p.AssemblyMass)
		end
	end
end

function RiderRagdoll.focus(body: Model): BasePart?
	local found = body:FindFirstChild("UpperTorso") or body:FindFirstChild("Torso")
		or body:FindFirstChild("HumanoidRootPart")
	if found and found:IsA("BasePart") then
		return found
	end
	return nil
end

-- Accessory handles all share a name, so parts pair up by parent name too.
local function partKey(p: Instance): string
	return (if p.Parent then p.Parent.Name else "") .. "/" .. p.Name
end

-- `arc` lifts the body mid-flight so it sails back in; it is zero at both ends, so the seat is exact.
function RiderRagdoll.pullBack(body: Model, seated: Model, seconds: number, done: () -> (), arc: number?)
	local targets: { [string]: BasePart } = {}
	for _, p in seated:GetDescendants() do
		if p:IsA("BasePart") then
			targets[partKey(p)] = p
		end
	end
	local moves: { { part: BasePart, target: BasePart, from: CFrame } } = {}
	for _, p in body:GetDescendants() do
		if p:IsA("BasePart") then
			local target = targets[partKey(p)]
			if target then
				p.Anchored = true
				table.insert(moves, { part = p, target = target, from = p.CFrame })
			else
				p.Transparency = 1
			end
		end
	end
	local lift = arc or 0
	local t = 0
	local conn: RBXScriptConnection
	conn = RunService.RenderStepped:Connect(function(dt)
		t += dt
		local a = math.min(t / seconds, 1)
		local eased = a * a * (3 - 2 * a)
		local up = Vector3.new(0, math.sin(math.pi * eased) * lift, 0)
		for _, m in moves do
			m.part.CFrame = m.from:Lerp(m.target.CFrame, eased) + up
		end
		if a >= 1 or not body.Parent then
			conn:Disconnect()
			done()
		end
	end)
end

export type Jump = { follow: () -> CFrame?, conn: RBXScriptConnection? }

-- Share of the leap the limbs take to fold into the seated pose, and the one flip it turns on the way.
local TUCK_SHARE = 0.35
local FLIP_TURN = math.pi * 2

-- A leap onto a moving seat: tucked early, one flip over `apex`, landing on `follow()` at server time `landAt`,
-- then riding it until stopJump. `seatedOn` is the kart pose the seated rig's parts are measured against.
function RiderRagdoll.jumpInto(body: Model, seated: Model, seatedOn: CFrame, follow: () -> CFrame?, landAt: number,
	seconds: number, apex: number): Jump
	local targets: { [string]: BasePart } = {}
	for _, p in seated:GetDescendants() do
		if p:IsA("BasePart") then
			targets[partKey(p)] = p
		end
	end
	local torso = RiderRagdoll.focus(body)
	local parts: { BasePart } = {}
	local from: { CFrame } = {}
	local rel: { CFrame } = {}
	local centreIdx = 1
	for _, p in body:GetDescendants() do
		if p:IsA("BasePart") then
			local target = targets[partKey(p)]
			if target then
				p.Anchored = true
				table.insert(parts, p)
				table.insert(from, p.CFrame)
				table.insert(rel, seatedOn:ToObjectSpace(target.CFrame))
				if p == torso then
					centreIdx = #parts
				end
			else
				p.Transparency = 1
			end
		end
	end
	local frames = table.create(#parts) :: { CFrame }
	local jump: Jump = { follow = follow }
	local startAt = landAt - seconds
	local last = seatedOn
	if #parts == 0 then
		return jump
	end
	jump.conn = RunService.RenderStepped:Connect(function()
		if not body.Parent then
			RiderRagdoll.stopJump(jump)
			return
		end
		local pivot = jump.follow() or last
		last = pivot
		local a = math.clamp((workspace:GetServerTimeNow() - startAt) / seconds, 0, 1)
		if a >= 1 then
			for i, r in rel do
				frames[i] = pivot * r
			end
		else
			local e = a * a * (3 - 2 * a)
			local tuck = math.min(a / TUCK_SHARE, 1)
			tuck = tuck * tuck * (3 - 2 * tuck)
			local lift = Vector3.new(0, math.sin(math.pi * a) * apex, 0)
			local centre = from[centreIdx].Position:Lerp((pivot * rel[centreIdx]).Position, e) + lift
			-- Kart forward is -RightVector, so LookVector is its axle: the flip goes head over heels.
			local flip = CFrame.new(centre) * CFrame.fromAxisAngle(pivot.LookVector, (1 - e) * FLIP_TURN) * CFrame.new(-centre)
			for i, r in rel do
				local goal = pivot * r
				frames[i] = flip * (CFrame.new(from[i].Position:Lerp(goal.Position, e) + lift) * from[i].Rotation:Lerp(goal.Rotation, tuck))
			end
		end
		workspace:BulkMoveTo(parts, frames, Enum.BulkMoveMode.FireCFrameChanged)
	end)
	return jump
end

function RiderRagdoll.stopJump(jump: Jump?)
	if jump and jump.conn then
		jump.conn:Disconnect()
		jump.conn = nil
	end
end

return RiderRagdoll
