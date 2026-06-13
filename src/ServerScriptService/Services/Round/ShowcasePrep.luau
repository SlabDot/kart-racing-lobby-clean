--!strict
--@title: ShowcasePrep
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--[[@description:
	Server-side cleanup so the winner showcase shows CLEAN karts. A race can end
	with abilities still mid-effect (giant/mini scale, boosts, cloak, balloons,
	rockets) and decoy clones still in the world; this wipes that per winning kart
	right before they're posed on the podium.

	What it resets, and why each needs it:
	  - Effects.clear(kart) / clearImmunity — every Effect_* attribute the ability
	    channel stamps. Tidy + stops anything still server-driven.
	  - Scale (kart + driver character) — GiantMode/MiniMode only un-scale on their
	    own expiry; a race ending mid-effect leaves the model giant/tiny. We restore
	    the shared Kart_OrigScale and bump the scale token so any in-flight tween bails.
	  - Ability rig children (balloons, rocket gunner) — short-lived via Debris, but a
	    last-second cast can linger into the shot; best-effort destroy by name.
	  - sweepClones — decoy karts live in Workspace.AbilityClones; clear the folder so
	    a fake kart doesn't photobomb the podium.

	NOTE: client kart views are frozen during the showcase, so client-applied cosmetics
	that read Effect_* each tick (e.g. Cloak transparency) won't re-evaluate from the
	attribute clear here. Karts despawn seconds later, so that's an accepted edge case.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Util = ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Abilities"):WaitForChild("Util")
local Effects = require(Util:WaitForChild("Effects"))
local Scale = require(Util:WaitForChild("Scale"))

local ShowcasePrep = {}

-- Named ability-rig artifacts that can hang off a kart. Exact names first, then a
-- couple of substrings for the gunner/balloon model clones whose names vary by skin.
local RIG_NAMES: { [string]: boolean } = {
	BalloonMotor = true,
	BalloonBoostTrail = true,
	BalloonConfetti = true,
	Balloon = true,
	Balloons = true,
	_rocketRigWeld = true,
}
local RIG_SUBSTRINGS = { "Rocket", "Gunner", "Balloon" }

local function isRigArtifact(name: string): boolean
	if RIG_NAMES[name] then
		return true
	end
	for _, sub in RIG_SUBSTRINGS do
		if string.find(name, sub, 1, true) then
			return true
		end
	end
	return false
end

-- Restore a model (kart or character) to its true original scale, superseding any
-- in-flight GiantMode/MiniMode tween. No-op if the model was never scaled.
local function resetScale(m: Model)
	local orig = m:GetAttribute(Scale.ORIG_ATTR)
	if typeof(orig) ~= "number" then
		return
	end
	-- Bump the shared token so any running Scale.tween restore bails on its next frame.
	Scale.nextToken(m, Scale.TOKEN_ATTR)
	if m.PrimaryPart then
		pcall(function()
			m:ScaleTo(orig)
		end)
	end
	m:SetAttribute(Scale.ORIG_ATTR, nil)
end

-- Wipe all ability state + visuals on one winning kart so it shows clean on the podium.
function ShowcasePrep.resetKart(kart: Model)
	if not kart or not kart.Parent then
		return
	end

	Effects.clear(kart) -- nil kind = every registered Effect_* kind
	Effects.clearImmunity(kart)

	resetScale(kart)

	local ownerId = kart:GetAttribute("OwnerUserId")
	if typeof(ownerId) == "number" then
		local player = Players:GetPlayerByUserId(ownerId)
		if player and player.Character then
			resetScale(player.Character)
		end
	end

	-- Best-effort destroy of lingering ability rigs. Collect first (don't mutate
	-- the hierarchy mid-iteration).
	local doomed: { Instance } = {}
	for _, child in kart:GetDescendants() do
		if isRigArtifact(child.Name) then
			table.insert(doomed, child)
		end
	end
	for _, inst in doomed do
		inst:Destroy()
	end
end

-- Reveal the per-map podium geometry. The podium lives under GameLogic.Showcase but
-- is authored hidden (Transparency 1, non-collide) so it doesn't sit on the start grid
-- during the race; here we make each part visible by restoring its authored
-- "ShowTransparency" (default 0 = solid). The map unloads after PostRace, so there's
-- no need to re-hide.
function ShowcasePrep.revealPodium(gameLogic: Instance?)
	if not gameLogic then
		return
	end
	local marker = gameLogic:FindFirstChild("Showcase")
	if not marker then
		return
	end
	for _, d in marker:GetDescendants() do
		if d:IsA("BasePart") then
			local show = d:GetAttribute("ShowTransparency")
			d.Transparency = if typeof(show) == "number" then show else 0
		end
	end
end

-- Remove decoy/clone karts so they don't clutter the showcase shot.
function ShowcasePrep.sweepClones()
	local clones = workspace:FindFirstChild("AbilityClones")
	if clones then
		for _, c in clones:GetChildren() do
			c:Destroy()
		end
	end
end

return ShowcasePrep
