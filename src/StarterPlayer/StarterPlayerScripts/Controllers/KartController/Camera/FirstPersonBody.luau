--!strict
--@title: FirstPersonBody
--[[@description:
	First-person view of your OWN rider: everything but the hands is hidden, so the cockpit shows the
	pair of hands DriverGripIK holds on the wheel instead of the inside of your own torso.

	Only the local client sees any of this -- LocalTransparencyModifier never replicates, and the face
	decal is blanked on this client's copy alone. Driven by KartCamera on the first-person edge (its
	`firstPerson`, not the raw setting: the spectacle beats hand back to the chase rig, and a headless
	driver in a showcase shot is exactly what this must not do).

	Pure helper: no Init/Start, required by KartCamera. ]]

local Players = game:GetService("Players")

local Import = require(script:FindFirstAncestor("Controllers").Shared.Import)

local FirstPersonBody = {}

-- The body actually in the seat: the real character, or the rig this client drew for our own kart
-- under Kart_LocalRiders. First person hides whichever it is.
local function seatedBody(): Model?
	return Import("BotRiderController").ownRig() or Players.LocalPlayer.Character
end

-- The R15 arms, whole: shoulder to fingertips. DriverGripIK poses this exact chain onto the wheel
-- (see its RIG table), so keeping the lot is what makes the hands read as attached to you rather
-- than floating in front of the lens.
local KEEP = {
	LeftUpperArm = true, LeftLowerArm = true, LeftHand = true,
	RightUpperArm = true, RightLowerArm = true, RightHand = true,
}

local active = false
local watched: Model? = nil
local charConn: RBXScriptConnection? = nil
local addedConn: RBXScriptConnection? = nil
-- LayerVisibilityController repaints the local player's whole body to LocalTransparencyModifier 0
-- every time it refreshes (its rule is "never hide your own"), which lands mid-race on any kart or
-- layer change. So one part is watched and the body repainted when someone else clears it, rather
-- than this re-asserting itself every frame.
local sentinelConn: RBXScriptConnection? = nil
local painting = false
-- Decals/Textures carry their own Transparency and ignore LocalTransparencyModifier, so the face has
-- to be blanked outright -- and its authored value remembered, because restoring it to 0 would paint
-- a face onto a head that never had one. Weak keys: a destroyed rig takes its entries with it.
local decalRest: { [Instance]: number } = (setmetatable({}, { __mode = "k" }) :: any)

local function paint(rig: Model, hide: boolean)
	painting = true
	for _, d in rig:GetDescendants() do
		if d:IsA("BasePart") then
			d.LocalTransparencyModifier = if hide and not KEEP[d.Name] then 1 else 0
		elseif d:IsA("Decal") or d:IsA("Texture") then
			local host = d.Parent
			local onHand = host ~= nil and KEEP[host.Name] == true
			if hide and not onHand then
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
	painting = false
end

-- A part that is HIDDEN while active, so a foreign write shows up as its modifier dropping back to 0.
local function sentinel(rig: Model): BasePart?
	local part = rig:FindFirstChild("Head") or rig:FindFirstChild("HumanoidRootPart")
	return if part and part:IsA("BasePart") then part else nil
end

local function watch(rig: Model?)
	if addedConn then
		addedConn:Disconnect()
		addedConn = nil
	end
	if sentinelConn then
		sentinelConn:Disconnect()
		sentinelConn = nil
	end
	watched = rig
	if not rig then
		return
	end
	paint(rig, true)

	local watchPart = sentinel(rig)
	if watchPart then
		sentinelConn = watchPart:GetPropertyChangedSignal("LocalTransparencyModifier"):Connect(function()
			if active and not painting and watchPart.LocalTransparencyModifier ~= 1 then
				paint(rig, true)
			end
		end)
	end

	-- An accessory welded on after the rig mounts (or a re-seat rebuilding the body) would otherwise
	-- arrive at full opacity and hang in front of the lens.
	addedConn = rig.DescendantAdded:Connect(function(d)
		if not active then
			return
		end
		if d:IsA("BasePart") then
			d.LocalTransparencyModifier = if KEEP[d.Name] then 0 else 1
		elseif d:IsA("Decal") or d:IsA("Texture") then
			local host = d.Parent
			if not (host and KEEP[host.Name]) then
				decalRest[d] = d.Transparency
				d.Transparency = 1
			end
		end
	end)
end

-- `on` is KartCamera's live first-person state. Idempotent: called on the edge, but a repeat is free.
function FirstPersonBody.set(on: boolean)
	local player = Players.LocalPlayer
	if not player then
		return
	end
	if on == active then
		local body = seatedBody()
		if on and body ~= watched then
			watch(body)
		end
		return
	end
	active = on

	if on then
		watch(seatedBody())
		charConn = player.CharacterAdded:Connect(function()
			if active then
				watch(seatedBody())
			end
		end)
	else
		if charConn then
			charConn:Disconnect()
			charConn = nil
		end
		if addedConn then
			addedConn:Disconnect()
			addedConn = nil
		end
		if sentinelConn then
			sentinelConn:Disconnect()
			sentinelConn = nil
		end
		local rig = watched or seatedBody()
		if rig then
			paint(rig, false)
		end
		watched = nil
	end
end

return FirstPersonBody
