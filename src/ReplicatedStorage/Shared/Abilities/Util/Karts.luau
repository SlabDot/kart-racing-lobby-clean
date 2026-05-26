--!strict
--@title: Abilities.Util.Karts
--[[
	Shared kart lookups for ability modules. Every ability used to roll
	its own `findKartByOwner` / iterate-workspace-Karts helper; this
	collects the common ones in one place.

	Conventions:
	  * Karts live under workspace.Karts as Model instances with an
	    OwnerUserId number attribute and a child BasePart named "Body".
	  * "Opponent" = any kart whose OwnerUserId differs from the
	    excludeOwnerId argument (callers usually pass the activator's id).
	  * Returns nil / empty arrays when prerequisites are missing — never
	    asserts. Abilities fire on every client and many edges (mid-
	    respawn, network race) leave the folder briefly empty.
]]

local Players = game:GetService("Players")

local Karts = {}

export type KartRef = {
	kart: Model,
	body: BasePart,
	ownerId: number,
}

local function getFolder(): Folder?
	local f = workspace:FindFirstChild("Karts")
	return if f and f:IsA("Folder") then f :: Folder else nil
end

function Karts.findByOwner(ownerId: number): Model?
	local folder = getFolder()
	if not folder then return nil end
	for _, m in folder:GetChildren() do
		if m:IsA("Model") and m:GetAttribute("OwnerUserId") == ownerId then
			return m
		end
	end
	return nil
end

function Karts.getBody(kartModel: Model?): BasePart?
	if not kartModel then return nil end
	local body = kartModel:FindFirstChild("Body")
	return if body and body:IsA("BasePart") then body :: BasePart else nil
end

function Karts.isLocalActivator(ownerId: number): boolean
	local lp = Players.LocalPlayer
	return lp ~= nil and lp.UserId == ownerId
end

function Karts.getRiderCharacter(ownerId: number): Model?
	local p = Players:GetPlayerByUserId(ownerId)
	return if p then p.Character else nil
end

-- Every kart in workspace.Karts whose OwnerUserId differs from
-- excludeOwnerId AND that has a Body part. Order is not guaranteed.
function Karts.opponents(excludeOwnerId: number): { KartRef }
	local out: { KartRef } = {}
	local folder = getFolder()
	if not folder then return out end
	for _, m in folder:GetChildren() do
		if m:IsA("Model") then
			local oid = m:GetAttribute("OwnerUserId")
			if typeof(oid) == "number" and oid ~= excludeOwnerId then
				local body = Karts.getBody(m)
				if body then
					table.insert(out, { kart = m, body = body, ownerId = oid :: number })
				end
			end
		end
	end
	return out
end

-- Nearest opponent kart within maxRange of fromKart's Body. Returns nil
-- if no kart matches. Useful for targeted abilities (Slime, BEWARE,
-- FreakyFriday, CutTheBrakes).
function Karts.findNearestOpponent(fromKart: Model, excludeOwnerId: number, maxRange: number): (KartRef?, number)
	local fromBody = Karts.getBody(fromKart)
	if not fromBody then return nil, math.huge end
	local best: KartRef? = nil
	local bestDist = math.huge
	for _, opp in Karts.opponents(excludeOwnerId) do
		local d = (opp.body.Position - fromBody.Position).Magnitude
		if d <= maxRange and d < bestDist then
			best = opp
			bestDist = d
		end
	end
	return best, bestDist
end

-- Every opponent kart whose Body sits within `radius` studs of `origin`.
-- Cheap broad-phase for AoE abilities (Shockwave, BlackHole, Magnetizer).
function Karts.opponentsInRadius(origin: Vector3, excludeOwnerId: number, radius: number): { KartRef }
	local out: { KartRef } = {}
	for _, opp in Karts.opponents(excludeOwnerId) do
		if (opp.body.Position - origin).Magnitude <= radius then
			table.insert(out, opp)
		end
	end
	return out
end

return Karts
