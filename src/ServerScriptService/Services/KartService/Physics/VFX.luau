--!strict
--@title: KartCollisionVFX
--[[
	Spawns the "bonk" particles at kart-on-kart contact points.

	Constructor pattern so the module doesn't need to import KartService's
	per-kart tables -- the host passes in two lookups:
	  getKartByProbe(probe): a kart's BasePart -> the KartInstance
	  getContactInfo(probe): the BasePart -> the pre-tick Types.KartContactInfo

	State owned by the instance:
	  * Pairwise cooldown map keyed by sorted-pair collisionId -- prevents one
	    sustained contact from spamming particles.
]]

local Debris = game:GetService("Debris")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Kart = Shared:WaitForChild("Kart")
local Types = require(Kart:WaitForChild("Types"))

local DEFAULT_COOLDOWN = 0.2

local KartCollisionVFX = {}

export type KartLike = {
	collisionId: number,
	rootPart: BasePart,
	overlapProbe: BasePart,
	state: Types.KartState,
}

export type Options = {
	getKartByProbe: (probe: BasePart) -> KartLike?,
	getContactInfo: (probe: BasePart) -> Types.KartContactInfo?,
	cooldown: number?,
}

export type Instance = {
	spawnForKart: (inst: KartLike) -> (),
	clearCooldownsFor: (collisionId: number) -> (),
}

local function emitAll(parent: Instance)
	for _, emitter: ParticleEmitter in (parent :: any):QueryDescendants("ParticleEmitter") do
		local count = emitter:GetAttribute("EmitCount")
		if typeof(count) ~= "number" or count <= 0 then count = 1 end
		emitter:Emit(count)
	end
end

local function getVFXFolder(): Folder
	local existing = workspace:FindFirstChild("VFX")
	if existing and existing:IsA("Folder") then return existing end
	local folder = Instance.new("Folder")
	folder.Name = "VFX"
	folder.Parent = workspace
	return folder
end

local function getCollisionTemplate(): Instance?
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local vfx = assets and assets:FindFirstChild("VFX")
	return vfx and vfx:FindFirstChild("Collision") or nil
end

local function kartRootIfPresent(inst: KartLike?): BasePart?
	if not inst then return nil end
	local r = inst.rootPart
	if r and r.Parent then return r end
	return nil
end

local function vfxCFrame(position: Vector3, a: KartLike?, b: KartLike?, normal: Vector3?): CFrame?
	if typeof(normal) == "Vector3" and normal.Magnitude > 0.001 then
		return CFrame.lookAt(position, position + normal.Unit)
	end
	local rA, rB = kartRootIfPresent(a), kartRootIfPresent(b)
	if rA and rB then
		local dir = rB.Position - rA.Position
		if dir.Magnitude > 0.001 then
			return CFrame.lookAt(position, position + dir.Unit)
		end
	end
	return CFrame.new(position)
end

local function spawnVFX(position: Vector3, kartA: KartLike?, kartB: KartLike?, normal: Vector3?)
	local template = getCollisionTemplate()
	if not template then
		warn("[KartCollisionVFX] Missing ReplicatedStorage.Assets.VFX.Collision")
		return
	end
	local cf = vfxCFrame(position, kartA, kartB, normal)
	if not cf then return end
	local clone = template:Clone()
	if clone:IsA("BasePart") then
		clone.Anchored = true
		clone.CanCollide = false
		clone.CanTouch = false
		clone.CanQuery = false
		clone.CFrame = cf
	elseif clone:IsA("Model") then
		clone:PivotTo(cf)
	else
		clone:Destroy()
		return
	end
	clone.Parent = getVFXFolder()
	task.delay(0.05, function() emitAll(clone) end)
	Debris:AddItem(clone, 3)
end

local function pairKey(a: number, b: number): string
	if a < b then
		return tostring(a) .. "_" .. tostring(b)
	end
	return tostring(b) .. "_" .. tostring(a)
end

function KartCollisionVFX.new(opts: Options): Instance
	local getKartByProbe = opts.getKartByProbe
	local getContactInfo = opts.getContactInfo
	local cooldown = opts.cooldown or DEFAULT_COOLDOWN
	local cooldowns: { [string]: number } = {}

	local function spawnForContact(inst: KartLike, otherProbe: BasePart, now: number)
		if not inst.rootPart.Parent or not inst.overlapProbe.Parent or not otherProbe.Parent then return end
		local otherInfo = getContactInfo(otherProbe)
		if not otherInfo then return end
		local otherKart = getKartByProbe(otherProbe)
		if not otherKart then return end
		local key = pairKey(inst.collisionId, otherKart.collisionId)
		local last = cooldowns[key]
		if last ~= nil and now - last < cooldown then return end
		cooldowns[key] = now
		local dir = otherInfo.position - inst.state.position
		local normal = if dir.Magnitude > 0.001 then dir else nil
		spawnVFX((inst.state.position + otherInfo.position) * 0.5, inst, otherKart, normal)
	end

	local function spawnForKart(inst: KartLike)
		if not inst.state.collidedThisTick then return end
		local contacts = (inst :: any).world and (inst :: any).world.preTickContacts
		if not contacts then return end
		local now = os.clock()
		for _, otherProbe in contacts do
			spawnForContact(inst, otherProbe, now)
		end
	end

	local function clearCooldownsFor(collisionId: number)
		local id = tostring(collisionId)
		for key in cooldowns do
			local split = string.find(key, "_", 1, true)
			if split then
				if string.sub(key, 1, split - 1) == id or string.sub(key, split + 1) == id then
					cooldowns[key] = nil
				end
			end
		end
	end

	return {
		spawnForKart = spawnForKart,
		clearCooldownsFor = clearCooldownsFor,
	}
end

return KartCollisionVFX
