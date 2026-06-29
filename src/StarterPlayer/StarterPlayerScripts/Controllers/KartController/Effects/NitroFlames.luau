--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: NitroFlames
--[[@description:
	Per-kart boost-flame controller, driven by boost STATE (state.boostTimer > 0), not any
	one ability. On boost, the chosen nitro VFX is cloned+welded onto both pipe mounts
	(PipeLeft / PipeRight); on release the emitters cut and the clones burn out.
]]

local RunService = game:GetService("RunService")
local Debris = game:GetService("Debris")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local AbilUtil = Shared:WaitForChild("Abilities"):WaitForChild("Util")
local Assets = require(AbilUtil:WaitForChild("Assets"))
local Karts = require(AbilUtil:WaitForChild("Karts"))
local Types = require(Shared:WaitForChild("Kart"):WaitForChild("Types"))
local VfxGate = require(script.Parent:WaitForChild("VfxGate"))

local NitroFlames = {}

export type Handle = { detach: () -> () }

-- Left + right exhaust mounts on the kart (authored attachments, named per the model).
local MOUNTS = { "PipeLeft", "PipeRight" }
local SPECTATOR_RATE = 0.6 -- lighter emission on other players' karts

-- Which VFX part to use: the player's NitroBoost skin if it names a real VFX part
-- (e.g. "BlueNitro"), else the default orange one.
local function resolveVfxName(skin: string?): string
	if skin and #skin > 0 and Assets.has("NitroBoost", "VFX/" .. skin) then
		return skin
	end
	return "DefaultNitro"
end

local function scrub(part: BasePart)
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.Massless = true
end

-- Clone the nitro VFX onto one mount, welded so it rides the kart. Pushes the clone into
-- `roots`. Spectator karts emit lighter.
local function mountNitro(
	kart: Model,
	body: BasePart,
	mountName: string,
	vfxName: string,
	isSelf: boolean,
	roots: { Instance }
)
	local clone = Assets.get("NitroBoost", "VFX/" .. vfxName)
	if not clone then
		return
	end
	clone.Name = "_NitroFX"

	-- The pipe offset comes FROM THE MODEL (Models/Default/<PipeLeft|PipeRight>),
	-- applied relative to the kart body so the nitro sits on the kart at the authored
	-- spot. Falls back to a same-named attachment on the kart, then a rough L/R offset.
	local placeCF: CFrame
	local offsetAtt = Assets.get("NitroBoost", "Models/Default/" .. mountName)
	if offsetAtt and offsetAtt:IsA("Attachment") then
		placeCF = body.CFrame * offsetAtt.CFrame
		offsetAtt:Destroy()
	else
		if offsetAtt then
			offsetAtt:Destroy()
		end
		local kmount = kart:FindFirstChild(mountName, true)
		if kmount and kmount:IsA("Attachment") then
			placeCF = kmount.WorldCFrame
		else
			local sideSign = if mountName == "PipeLeft" then 1 else -1
			placeCF = body.CFrame * CFrame.new(0, 0, 2 * sideSign)
		end
	end

	-- Weld to the body so it rides the kart, parented under the body.
	if clone:IsA("BasePart") then
		scrub(clone)
		clone.Anchored = false
		clone.CFrame = placeCF
		local w = Instance.new("WeldConstraint")
		w.Part0 = body
		w.Part1 = clone
		w.Parent = clone
		clone.Parent = body
	elseif clone:IsA("Attachment") then
		clone.Parent = body
		clone.WorldCFrame = placeCF
	else
		clone.Parent = body
	end

	for _, d in clone:GetDescendants() do
		if d:IsA("BasePart") then
			scrub(d)
		elseif d:IsA("ParticleEmitter") and not isSelf then
			d.Rate = d.Rate * SPECTATOR_RATE
		end
	end
	table.insert(roots, clone)
end

function NitroFlames.attach(kartModel: Model, state: Types.KartState, isSelf: boolean): Handle
	local vfxName = resolveVfxName(Karts.getSkin(kartModel, "NitroBoost"))
	local active = false
	local roots: { Instance } = {}

	local function startFlames()
		if active then
			return
		end
		local body = Karts.getBody(kartModel)
		if not body then
			return
		end
		roots = {}
		for _, name in MOUNTS do
			mountNitro(kartModel, body, name, vfxName, isSelf, roots)
		end
		if #roots == 0 then
			return
		end
		active = true
	end

	local function stopFlames()
		if not active then
			return
		end
		active = false
		-- Cut emission and let the live particles burn out before freeing the clone.
		for _, r in roots do
			if r.Parent then
				if r:IsA("ParticleEmitter") then
					(r :: any).Enabled = false
				end
				for _, d in r:GetDescendants() do
					if d:IsA("ParticleEmitter") then
						d.Enabled = false
					end
				end
				Debris:AddItem(r, 1.2)
			end
		end
		roots = {}
	end

	local conn = RunService.Heartbeat:Connect(function()
		if not kartModel.Parent then
			stopFlames()
			return
		end
		-- Cross-layer kart (another match): cut its flames so they don't leak.
		if VfxGate.suppressed(kartModel) then
			if active then
				stopFlames()
			end
			return
		end
		local boosting = (state.boostTimer or 0) > 0
		if boosting and not active then
			startFlames()
		elseif (not boosting) and active then
			stopFlames()
		end
	end)

	local bound = true
	local function detach()
		if not bound then
			return
		end
		bound = false
		conn:Disconnect()
		stopFlames()
	end
	return { detach = detach }
end

return NitroFlames
