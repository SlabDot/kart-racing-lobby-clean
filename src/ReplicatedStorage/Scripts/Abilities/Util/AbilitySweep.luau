--!strict
--@title: Abilities.Util.AbilitySweep
--[[@description:
	One call that ends every live ability effect: cancels the activation Scopes still running, then
	destroys everything an ability spawned — tagged instances wherever they are parented (hand props on
	a character, rigs on a kart, sounds on a Body) plus the scene's VFX / SFX / Props folders. Server
	and client both run it at PostRace so the podium shows clean karts.
]]

local CollectionService = game:GetService("CollectionService")

local MatchScene = require(script.Parent.Parent.Parent:WaitForChild("MatchScene"))
local Scope = require(script.Parent:WaitForChild("Scope"))

local AbilitySweep = {}

-- Ability-spawned instances carry this so a sweep finds the ones that live OUTSIDE a scene folder:
-- a hand prop parented to the character, a balloon/gunner rig welded to a kart, a sound on a Body.
AbilitySweep.TAG = "AbilityFX"

local SCENE_SUBFOLDERS = { "VFX", "SFX", "Props" }

function AbilitySweep.mark<T>(inst: T): T
	if typeof(inst) == "Instance" then
		CollectionService:AddTag(inst :: any, AbilitySweep.TAG)
	end
	return inst
end

local function kill(inst: Instance)
	if inst:IsA("Sound") then
		inst:Stop() -- Destroy alone lets a playing sound tail out
	end
	inst:Destroy()
end

-- Wipe the ability visuals/audio riding one kart or character (tagged rigs, props, sounds), for
-- callers that clean a single model rather than a whole scene.
function AbilitySweep.purgeModel(model: Instance?)
	if not model then
		return
	end
	local doomed: { Instance } = {}
	for _, d in model:GetDescendants() do
		if CollectionService:HasTag(d, AbilitySweep.TAG) then
			table.insert(doomed, d)
		end
	end
	for _, d in doomed do
		kill(d)
	end
end

-- `matchId` names the scene whose folders get cleared (nil/"" = Lobby, which is where the legacy
-- round and training live). Clients pass their ViewMatchId.
function AbilitySweep.purge(matchId: string?)
	Scope.cleanAll()

	local root = workspace:FindFirstChild(MatchScene.MATCHES_ROOT)
	local scene = MatchScene.scene(matchId)
	-- Ours to kill: anything in the world that isn't inside a DIFFERENT match's scene. Instances
	-- outside the world (a cached asset clone with no parent) keep the tag too, and destroying those
	-- templates would break the next race.
	local function owned(inst: Instance): boolean
		if not inst:IsDescendantOf(workspace) then
			return false
		end
		if root and inst:IsDescendantOf(root) then
			return scene ~= nil and inst:IsDescendantOf(scene)
		end
		return true
	end

	for _, inst in CollectionService:GetTagged(AbilitySweep.TAG) do
		if owned(inst) then
			kill(inst)
		end
	end
	for _, sub in SCENE_SUBFOLDERS do
		local folder = if scene then scene:FindFirstChild(sub) else nil
		if folder then
			folder:ClearAllChildren()
		end
	end
	MatchScene.sweepLoose()
end

return AbilitySweep
