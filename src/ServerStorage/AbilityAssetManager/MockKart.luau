--!nonstrict
-- nonstrict: Studio plugin module; builds rigs in the edit-mode workspace and
-- (experimentally) runs real ability code outside a running game.
--@title: AssetManager.MockKart
--[[@description:
	Builds a throwaway MOCK KART rig in the edit-mode workspace so an artist can
	preview an ability's authored assets — and, EXPERIMENTALLY, run the ability's
	cosmetic entrypoint — without launching the game.

	The rig mirrors just enough of the real kart convention (see
	ReplicatedStorage.Scripts.Abilities.Util.Karts) for ability cosmetic code to
	resolve it:
	  * a "Body" BasePart set as the Model.PrimaryPart (forward is local -X),
	  * the standard mount Attachments (FrontMount / BackMount / AbilityMount_*),
	    so Karts.getMount() finds a real spawn pose,
	  * a numeric `OwnerUserId` attribute, so Karts.findByOwner / modelFromDescendant
	    and friends accept it.

	Everything is parented under Preview.stageFolder() (workspace._AssetPreview), so
	Preview.clear() wipes the mock kart along with every other preview clone.

	Three layers, increasingly experimental:
	  * spawn()/get()/clear() — pure rig management (always safe).
	  * layAbilityAssets()    — STATIC preview: clone the authored VFX/Models/Sounds
	    onto the rig. Runs no gameplay code.
	  * invoke()              — DYNAMIC preview: actually call the ability descriptor's
	    .OnActivated(-1, abilityId, kart) on the rig. This runs REAL ability code in
	    edit mode; see the heavy caveats on invoke() below.

	NOTE: the real kart lives under workspace.Karts; this mock lives under the
	preview stage on purpose (so it's isolated / one-click-clearable). Abilities that
	look the kart up via Karts.findByOwner(-1) instead of the passed model therefore
	WON'T find it — which is why invoke() passes the model explicitly and why most
	OnActivated entrypoints (which call Karts.onActivatedSetup(ownerId, kartModel),
	preferring the passed model) work regardless. See invoke()'s caveats.
]]

local AssetPaths = require(script.Parent:FindFirstChild("AssetPaths"))
local Preview = require(script.Parent:FindFirstChild("Preview"))

local MockKart = {}

-- The single managed mock kart's Model name. Distinct, leading-underscore name so
-- it's obviously a tool artifact and easy to find/destroy.
MockKart.MODEL_NAME = "_AssetPreviewKart"

-- ── rig dimensions / layout ──────────────────────────────────────────────────
-- Roughly a real kart's footprint. Forward is local -X per the kart convention,
-- so "front" mounts sit at -X and "back" mounts at +X. Width is along Z.
local BODY_SIZE = Vector3.new(12, 2, 6) -- (X length / Y height / Z width)
local HALF_LEN = BODY_SIZE.X / 2 -- distance from centre to nose/tail
local HALF_HEIGHT = BODY_SIZE.Y / 2

-- Local offsets for each mount Attachment, relative to Body's centre. Front is
-- toward -X, back toward +X, mounts lifted slightly above the deck. These are
-- reasonable guesses — existence + rough placement is what matters for preview.
local MOUNT_OFFSETS: { [string]: Vector3 } = {
	FrontMount = Vector3.new(-(HALF_LEN - 1), HALF_HEIGHT, 0),
	BackMount = Vector3.new(HALF_LEN - 1, HALF_HEIGHT, 0),
	AbilityMount_Center = Vector3.new(0, HALF_HEIGHT + 1, 0),
	AbilityMount_Front = Vector3.new(-(HALF_LEN - 2), HALF_HEIGHT + 1, 0),
	AbilityMount_Back = Vector3.new(HALF_LEN - 2, HALF_HEIGHT + 1, 0),
}

-- ── internal helpers ─────────────────────────────────────────────────────────

-- The Body part of a (mock) kart Model, or nil. Mirrors Karts.getBody.
local function getBody(kart: Model?): BasePart?
	if not kart then
		return nil
	end
	local body = kart:FindFirstChild("Body")
	return if body and body:IsA("BasePart") then body else nil
end

-- ── rig management ───────────────────────────────────────────────────────────

-- Build a fresh mock kart under the preview stage. Destroys any existing one
-- first (only ever ONE mock kart at a time). Returns the new Model.
function MockKart.spawn(): Model
	-- Replace any previous mock kart so repeated spawns don't pile up.
	MockKart.clear()

	local stage = Preview.stageFolder()
	local at = Preview.stageCFrame()

	local model = Instance.new("Model")
	model.Name = MockKart.MODEL_NAME

	-- Body: the anchored, semi-transparent reference slab everything hangs off.
	local body = Instance.new("Part")
	body.Name = "Body"
	body.Size = BODY_SIZE
	body.Anchored = true
	body.CanCollide = false
	body.CanQuery = false
	body.CanTouch = false
	body.Transparency = 0.5
	body.Color = Color3.fromRGB(120, 140, 170)
	body.Material = Enum.Material.SmoothPlastic
	body.CFrame = at
	body.Parent = model
	model.PrimaryPart = body

	-- Mount Attachments at their local offsets. Their WorldCFrame is the spawn
	-- pose abilities read via Karts.getMount, so placement (even rough) matters.
	for name, offset in MOUNT_OFFSETS do
		local att = Instance.new("Attachment")
		att.Name = name
		att.CFrame = CFrame.new(offset)
		att.Parent = body
	end

	-- DriverSeat on top of the deck, so a rig audit (and anything that looks for a
	-- seat) finds it. Welded to the Body so it tracks if the Body is ever moved.
	local seat = Instance.new("Seat")
	seat.Name = "DriverSeat"
	seat.Size = Vector3.new(2, 1, 2)
	seat.Anchored = false
	seat.CanCollide = false
	seat.CanQuery = false
	seat.CanTouch = false
	seat.Color = Color3.fromRGB(60, 70, 90)
	seat.Material = Enum.Material.SmoothPlastic
	-- Sit it just above the deck, centred along the length.
	seat.CFrame = body.CFrame * CFrame.new(0, HALF_HEIGHT + 0.5, 0)
	seat.Parent = model

	local weld = Instance.new("WeldConstraint")
	weld.Part0 = body
	weld.Part1 = seat
	weld.Parent = seat

	-- Identity attributes that the kart-resolution helpers key off of. -1 is a
	-- sentinel "no real player" owner; KartId mirrors the real spawn stamp.
	model:SetAttribute("OwnerUserId", -1)
	model:SetAttribute("KartId", "Default")

	model.Parent = stage
	return model
end

-- The current mock kart in the stage, or nil. Only consults an EXISTING stage
-- folder — never creates one — so a plain "is there a kart?" query is side-effect
-- free.
function MockKart.get(): Model?
	local stage = workspace:FindFirstChild(Preview.STAGE_NAME)
	if not stage then
		return nil
	end
	local found = stage:FindFirstChild(MockKart.MODEL_NAME)
	return if found and found:IsA("Model") then found else nil
end

-- Destroy the mock kart but leave the rest of the preview stage intact (use
-- Preview.clear() to wipe everything).
function MockKart.clear()
	local existing = MockKart.get()
	if existing then
		existing:Destroy()
	end
end

-- ── static asset layout (no gameplay code) ───────────────────────────────────

-- Best-effort STATIC preview of an ability's authored assets onto the rig. Clones
-- each direct child of AbilityAssets/<abilityId>/{VFX,Models,Sounds} via the
-- Preview helpers:
--   VFX/*    -> at the Body's world CFrame
--   Models/* -> at BackMount.WorldCFrame if present, else the Body CFrame
--   Sounds/* -> played (one-shot, auto-cleaned)
-- Each placement is pcall-guarded so one malformed asset can't abort the rest.
-- No-ops cleanly when the ability has no folder / no assets. Runs NO ability code.
function MockKart.layAbilityAssets(kart: Model, abilityId: string)
	if not kart or type(abilityId) ~= "string" or #abilityId == 0 then
		return
	end

	-- Where to drop things. Body must exist (spawn always makes one) but guard
	-- anyway in case a caller passed a hand-built / partial model.
	local body = getBody(kart)
	local bodyCFrame = if body then body.CFrame else Preview.stageCFrame()

	-- Models prefer the BackMount pose (the "spawn-behind" convention), else Body.
	local modelCFrame = bodyCFrame
	if body then
		local back = body:FindFirstChild("BackMount")
		if back and back:IsA("Attachment") then
			modelCFrame = back.WorldCFrame
		end
	end

	-- The per-ability asset folder; nothing to do if the ability has none.
	local idFolder = AssetPaths.idFolder(abilityId)
	if not idFolder then
		return
	end

	-- Resolve a category folder ("VFX"/"Models"/"Sounds") under the ability.
	local function categoryFolder(name: string): Instance?
		return idFolder:FindFirstChild(name)
	end

	-- VFX: clone each direct child at the Body pose.
	local vfxFolder = categoryFolder("VFX")
	if vfxFolder then
		for _, child in vfxFolder:GetChildren() do
			pcall(function()
				Preview.vfx(child, bodyCFrame)
			end)
		end
	end

	-- Models: clone each direct child at the BackMount (else Body) pose.
	local modelsFolder = categoryFolder("Models")
	if modelsFolder then
		for _, child in modelsFolder:GetChildren() do
			pcall(function()
				Preview.model(child, modelCFrame)
			end)
		end
	end

	-- Sounds: play each direct child (Preview.sound clones + auto-cleans).
	local soundsFolder = categoryFolder("Sounds")
	if soundsFolder then
		for _, child in soundsFolder:GetChildren() do
			pcall(function()
				Preview.sound(child)
			end)
		end
	end
end

-- ── experimental: run real ability code ──────────────────────────────────────

-- Locate the descriptor table whose `.Id == abilityId` among the direct-child
-- ModuleScripts of ReplicatedStorage.Scripts.Abilities. Each require is pcall'd
-- because requiring an ability in edit mode can error (it may pull in runtime-only
-- dependencies). Returns the descriptor table, or nil.
local function findDescriptor(abilityId: string): any?
	local root = AssetPaths.abilitiesRoot()
	if not root then
		return nil
	end
	for _, child in root:GetChildren() do
		if child:IsA("ModuleScript") then
			local ok, mod = pcall(require, child)
			if ok and type(mod) == "table" and mod.Id == abilityId then
				return mod
			end
		end
	end
	return nil
end

-- EXPERIMENTAL: actually run the ability's client cosmetic entrypoint on the mock
-- kart by calling cfg.OnActivated(-1, abilityId, kart).
--
-- !! HEAVY CAVEAT !! This runs REAL ability code in EDIT MODE, outside a running
-- game. It is a convenience, NOT a guarantee:
--   * Edit mode has no LocalPlayer, no running server, no player Characters, and
--     no replication. Ability code that touches those (Players.LocalPlayer, remotes,
--     RunService loops, server clock) may silently no-op, partially work, or error.
--   * The mock kart lives under the preview stage, NOT workspace.Karts. Abilities
--     that re-resolve the kart via Karts.findByOwner(-1) (instead of trusting the
--     passed model) won't find it. We pass the model explicitly because the standard
--     entrypoint uses Karts.onActivatedSetup(ownerId, kartModel), which PREFERS it.
--   * Spawned effects land in the live edit-mode workspace and may NOT be parented
--     under the preview stage, so Preview.clear() might not remove them — the artist
--     may need to clean up by hand / undo.
--   * Owner id is -1 (a non-player sentinel); anything keyed to a real UserId is moot.
--
-- Returns (true, nil) on a successful call; (false, reason) if the descriptor isn't
-- found, has no callable OnActivated, or the call itself errored.
function MockKart.invoke(kart: Model, abilityId: string): (boolean, string?)
	if not kart then
		return false, "no mock kart (call MockKart.spawn() first)"
	end
	if type(abilityId) ~= "string" or #abilityId == 0 then
		return false, "invalid abilityId"
	end

	local cfg = findDescriptor(abilityId)
	if not cfg then
		return false, string.format("no ability descriptor with Id %q found", abilityId)
	end

	local onActivated = cfg.OnActivated
	if type(onActivated) ~= "function" then
		return false, string.format("ability %q has no callable OnActivated", abilityId)
	end

	-- Run the real cosmetic entrypoint. Owner = -1 (sentinel), kart = the mock.
	-- Pcall so an edit-mode failure surfaces as a reason string, not a hard error.
	local ok, err = pcall(onActivated, -1, abilityId, kart)
	if not ok then
		return false, string.format("OnActivated errored: %s", tostring(err))
	end
	return true, nil
end

return MockKart
