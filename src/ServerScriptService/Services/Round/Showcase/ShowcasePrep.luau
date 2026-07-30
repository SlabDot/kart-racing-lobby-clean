--!strict
--@title: ShowcasePrep
--@author: Catalinz9
--@copyright: (c) 2026 Catalinz9. All Rights Reserved. Unauthorized use prohibited. See LICENSE in repo root.
--[[@description:
	Wipes lingering ability state per winning kart before the podium showcase: delegates the ability
	state + Giant/Mini scale + cloak reset to PlayerReset, then destroys ability rigs (balloons,
	rocket gunner), reveals the podium, and sweeps decoy clones.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Import = require(script:FindFirstAncestor("Services").Import)
local PlayerReset = Import("PlayerReset")
local AbilitySweep = require(ReplicatedStorage.Scripts.Abilities.Util.AbilitySweep)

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

-- Wipe all ability state + visuals on one winning kart so it shows clean on the podium.
function ShowcasePrep.resetKart(kart: Model)
	if not kart or not kart.Parent then
		return
	end

	local ownerId = kart:GetAttribute("OwnerUserId")
	local player = if typeof(ownerId) == "number" then Players:GetPlayerByUserId(ownerId) else nil
	if player then
		PlayerReset.apply(player, kart)
	else
		PlayerReset.applyToKart(kart) -- bot: no character, but its scale/cloak still needs clearing
	end

	-- Tagged ability instances (authored rigs, sounds, hand props) go first; the name list below is
	-- the backstop for procedural rigs that aren't built from an AbilityAssets clone.
	AbilitySweep.purgeModel(kart)
	local rider = if player then player.Character else nil
	AbilitySweep.purgeModel(rider)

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

-- Reset EVERY kart in the folder — the podium winners AND the losers that get hidden — so no lingering
-- ability effect, rig or scale rides into the victory shot (resetKart alone only touched the winners).
function ShowcasePrep.resetAllKarts(kartFolder: Folder?)
	if not kartFolder then
		return
	end
	for _, kart in kartFolder:GetChildren() do
		if kart:IsA("Model") then
			ShowcasePrep.resetKart(kart)
		end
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

-- Flag every kart that ISN'T on the podium so the client hides it (LayerVisibilityController reads
-- ShowcaseHidden) — only the winning karts belong in the victory shot. The karts despawn at teardown, so
-- the flag never needs clearing.
function ShowcasePrep.hideNonWinners(kartFolder: Folder?, showcase: any)
	if not kartFolder then
		return
	end
	local keep: { [Instance]: boolean } = {}
	if showcase and showcase.placements then
		for _, pl in showcase.placements do
			if pl.kart then
				keep[pl.kart] = true
			end
		end
	end
	for _, kart in kartFolder:GetChildren() do
		if kart:IsA("Model") and not keep[kart] then
			kart:SetAttribute("ShowcaseHidden", true)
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
