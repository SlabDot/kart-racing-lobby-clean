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
local AbilityConfigs = require(game:GetService("ReplicatedStorage").Scripts.Abilities)
local Karts = require(AbilUtil:WaitForChild("Karts"))
local Types = require(Shared:WaitForChild("Kart"):WaitForChild("Types"))
local VfxGate = require(script.Parent:WaitForChild("VfxGate"))

local NitroFlames = {}

export type Handle = { detach: () -> () }

-- Left + right exhaust mounts on the kart (authored attachments, named per the model).
local MOUNTS = { "PipeLeft", "PipeRight" }
local SPECTATOR_RATE = 0.6 -- lighter emission on other players' karts

-- Which VFX part to mount, and how to tint it. An AUTHORED pack (VFX/<SkinId>) wins outright;
-- otherwise the skin is a COLOUR over the shared DefaultNitro pack, taken from the palette the
-- ability owns. Same resolution the garage Preview runs, so the two can't drift apart.
local function resolveFlames(skin: string?): (string, { Color3 }?)
	if skin and #skin > 0 and Assets.has("NitroBoost", "VFX/" .. skin) then
		return skin, nil
	end
	local palette = AbilityConfigs.get("NitroBoost")
	palette = palette and palette.Config and palette.Config.FlamePalette
	return "DefaultNitro", if skin and palette then palette[skin] else nil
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
	roots: { Instance },
	tint: { Color3 }?
)
	local clone = Assets.get("NitroBoost", "VFX/" .. vfxName)
	if not clone then
		return
	end
	if tint then
		Assets.recolourVFX(clone, tint)
	end
	clone.Name = "_NitroFX"

	-- Position the flame at the kart's real pipe attachment (authored at the rear, +X), falling
	-- back to the Models/Default offset, then a rough rear-corner offset. Orientation is NOT taken
	-- from those attachments: every pipe attachment is authored Look=-Z while kart forward is local
	-- -X (MathUtil.forwardFromYaw), so a raw body.CFrame*offset vents the Back-emitting flames out
	-- the side. Instead aim the clone's front (-Z) down the kart's forward, so Back fires out the rear.
	local pos: Vector3
	local kmount = kart:FindFirstChild(mountName, true)
	if kmount and kmount:IsA("Attachment") then
		pos = kmount.WorldPosition
	else
		local offsetAtt = Assets.get("NitroBoost", "Models/Default/" .. mountName)
		if offsetAtt and offsetAtt:IsA("Attachment") then
			pos = (body.CFrame * offsetAtt.CFrame).Position
			offsetAtt:Destroy()
		else
			if offsetAtt then
				offsetAtt:Destroy()
			end
			local sideSign = if mountName == "PipeLeft" then -1 else 1
			pos = (body.CFrame * CFrame.new(5, -1.5, sideSign * 1.5)).Position
		end
	end
	local placeCF = CFrame.lookAt(pos, pos - body.CFrame.RightVector, body.CFrame.UpVector)

	-- Weld to the body so it rides the kart, parented under the body.
	if clone:IsA("BasePart") then
		scrub(clone)
		clone.Transparency = 1 -- the VFX root is just an emitter carrier (authored as a solid block)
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
	local vfxName, tint = resolveFlames(Karts.getSkin(kartModel, "NitroBoost"))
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
			mountNitro(kartModel, body, name, vfxName, isSelf, roots, tint)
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
