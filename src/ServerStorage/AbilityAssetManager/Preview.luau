--!nonstrict
-- nonstrict: Studio plugin module; spawns clones into the edit-mode workspace.
--@title: AssetManager.Preview
--[[@description:
	Preview engine for the Ability Asset Manager plugin. PREVIEWS authored assets
	in the edit-mode workspace without polluting the real scene.

	Everything previewed lives under a single managed Folder, `workspace._AssetPreview`,
	so a single Preview.clear() removes every spawned clone at once:

	  * stageFolder()      — find-or-create the managed Folder, return it.
	  * clear()            — destroy the managed Folder (and its contents). Safe if absent.
	  * stageCFrame()      — a spot ~16 studs in front of the Studio camera to place at.
	  * sound(idOrInst)    — play a Sound (auto-cleaned via Debris).
	  * vfx(leaf, cf?)     — clone a VFX leaf, position it, PERSIST until clear().
	  * model(leaf, cf?)   — clone a Model/BasePart leaf, position it, PERSIST until clear().

	Sounds auto-clean (they're one-shots); VFX/Models persist so the artist can inspect
	the spawned clone in the explorer until they press clear. See Util/Assets.luau for
	the asset path scheme and the spawn/position conventions mirrored here.
]]

local Preview = {}

-- The single managed Folder under Workspace that holds every preview clone.
Preview.STAGE_NAME = "_AssetPreview"

-- Distance in front of the camera to drop previews, and the fallback when there's
-- no camera (rare in edit mode, but be defensive).
local PLACE_DISTANCE = 16
local FALLBACK_CFRAME = CFrame.new(0, 5, 0)

-- ── stage management ─────────────────────────────────────────────────────────

-- Find-or-create workspace._AssetPreview (a Folder). If something non-Folder is
-- squatting the name, replace it so callers always get a clean Folder.
function Preview.stageFolder(): Folder
	local existing = workspace:FindFirstChild(Preview.STAGE_NAME)
	if existing then
		if existing:IsA("Folder") then
			return existing
		end
		existing:Destroy()
	end
	local folder = Instance.new("Folder")
	folder.Name = Preview.STAGE_NAME
	folder.Parent = workspace
	return folder
end

-- Destroy the stage folder and everything previewed in it. Safe if absent.
function Preview.clear()
	local existing = workspace:FindFirstChild(Preview.STAGE_NAME)
	if existing then
		existing:Destroy()
	end
end

-- A spot to place previews: ~16 studs in front of the Studio camera at its focus
-- height. Falls back to CFrame.new(0, 5, 0) if there's no camera.
function Preview.stageCFrame(): CFrame
	local camera = workspace.CurrentCamera
	if not camera then
		return FALLBACK_CFRAME
	end
	local cf = camera.CFrame
	local pos = cf.Position + cf.LookVector * PLACE_DISTANCE
	-- Place at the camera's focus height so previews sit where the artist is looking.
	local focusY = camera.Focus.Position.Y
	return CFrame.new(Vector3.new(pos.X, focusY, pos.Z))
end

-- ── helpers ──────────────────────────────────────────────────────────────────

-- Position a (cloned) Instance at `cframe` using whatever handle it offers.
local function positionAt(inst: Instance, cframe: CFrame)
	if inst:IsA("BasePart") then
		inst.CFrame = cframe
		inst.Anchored = true
	elseif inst:IsA("Model") then
		if inst.PrimaryPart then
			inst:PivotTo(cframe)
		end
	elseif inst:IsA("Attachment") then
		inst.WorldCFrame = cframe
	end
	-- Anything else: leave it where it lands.
end

-- ── sound ────────────────────────────────────────────────────────────────────

-- Play a Sound preview. `idOrInstance` is either:
--   * a string: a bare numeric id ("1234") -> "rbxassetid://1234", or an already
--     qualified "rbxassetid://..." / "rbxasset://..." string used verbatim.
--   * a Sound Instance: cloned and played.
--   * any other Instance: returns nil.
-- The Sound is parented into the stage folder, played, and Debris-cleaned after its
-- length (or 5s, whichever is longer). Returns the playing Sound, or nil.
function Preview.sound(idOrInstance: string | Instance): Sound?
	local sound: Sound

	if type(idOrInstance) == "string" then
		local raw = idOrInstance
		local soundId: string
		if raw:match("^rbxassetid://") or raw:match("^rbxasset://") then
			soundId = raw
		else
			soundId = "rbxassetid://" .. raw
		end
		sound = Instance.new("Sound")
		sound.SoundId = soundId
	else
		local inst = idOrInstance :: Instance
		if not inst:IsA("Sound") then
			return nil
		end
		sound = inst:Clone()
	end

	sound.Parent = Preview.stageFolder()
	sound:Play()

	local Debris = game:GetService("Debris")
	Debris:AddItem(sound, math.max(sound.TimeLength + 0.5, 5))
	return sound
end

-- ── vfx ──────────────────────────────────────────────────────────────────────

-- Clone an authored VFX leaf (usually a BasePart-with-ParticleEmitter, or an
-- Attachment / Model), position it at `atCFrame` (default Preview.stageCFrame()),
-- and parent it into the stage folder. PERSISTS until Preview.clear() so the user
-- can inspect it. Returns the clone, or nil if `leaf` is nil.
function Preview.vfx(leaf: Instance, atCFrame: CFrame?): Instance?
	if not leaf then
		return nil
	end
	local clone = leaf:Clone()
	positionAt(clone, atCFrame or Preview.stageCFrame())
	clone.Parent = Preview.stageFolder()
	return clone
end

-- ── model ────────────────────────────────────────────────────────────────────

-- Clone a Model (or BasePart) leaf, position it at `atCFrame` (default
-- Preview.stageCFrame()), and parent it into the stage folder. PERSISTS until
-- Preview.clear(). Returns the clone, or nil if `leaf` is nil.
function Preview.model(leaf: Instance, atCFrame: CFrame?): Instance?
	if not leaf then
		return nil
	end
	local clone = leaf:Clone()
	positionAt(clone, atCFrame or Preview.stageCFrame())
	clone.Parent = Preview.stageFolder()
	return clone
end

return Preview
