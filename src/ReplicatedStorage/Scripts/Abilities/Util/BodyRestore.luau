--!strict
--@title: Abilities.Util.BodyRestore
--[[@description:
	One owner for the reversible visual mutations abilities apply to a body (a kart or a rider
	character): scale, per-part transparency, and emitter enable. Every mutation stashes the ORIGINAL
	value on the mutated instance, so undoing is a stateless sweep of the model — no closure, no
	bookkeeping table.

	That property is the point. These mutations are applied per-client (abilities dispatch through
	AbilityFX), so the server can't undo them and no single client holds the state for everyone.
	Because the originals live on the instances, ANY script that can see the model can restore it,
	which is what lets one reset clear a cloak or a Giant that some other client applied.

	  BodyRestore.rememberTransparency(inst) / rememberEnabled(inst)  -- before you mutate
	  BodyRestore.restore(model)                                     -- undo everything, stateless
]]

local TweenService = game:GetService("TweenService")

local Scale = require(script.Parent:WaitForChild("Scale"))

local BodyRestore = {}

local INSTANT = TweenInfo.new(0)

-- Scale keys are Scale's, re-exported so callers have one place to look.
BodyRestore.SCALE_ORIG_ATTR = Scale.ORIG_ATTR
BodyRestore.SCALE_TOKEN_ATTR = Scale.TOKEN_ATTR
-- Kept as "Invisibility_*" rather than renamed: CloneDecoy stores originals under these too, and a
-- rename would silently orphan anything mid-fade across a version boundary.
BodyRestore.TRANSPARENCY_ORIG_ATTR = "Invisibility_Orig"
BodyRestore.TRANSPARENCY_TOKEN_ATTR = "Invisibility_Token"
BodyRestore.ENABLED_ORIG_ATTR = "FX_OrigEnabled"

function BodyRestore.isFadeable(inst: Instance): boolean
	return inst:IsA("BasePart") or inst:IsA("Decal") or inst:IsA("Texture")
end

function BodyRestore.isEmitter(inst: Instance): boolean
	return inst:IsA("ParticleEmitter") or inst:IsA("Beam") or inst:IsA("Trail") or inst:IsA("Light")
end

-- Stash the pre-mutation value. First writer wins, so a second cloak over a first doesn't record the
-- already-faded value as the original.
function BodyRestore.rememberTransparency(inst: Instance)
	if BodyRestore.isFadeable(inst) and inst:GetAttribute(BodyRestore.TRANSPARENCY_ORIG_ATTR) == nil then
		inst:SetAttribute(BodyRestore.TRANSPARENCY_ORIG_ATTR, (inst :: any).Transparency)
	end
end

function BodyRestore.rememberEnabled(inst: Instance)
	if BodyRestore.isEmitter(inst) and inst:GetAttribute(BodyRestore.ENABLED_ORIG_ATTR) == nil then
		inst:SetAttribute(BodyRestore.ENABLED_ORIG_ATTR, (inst :: any).Enabled)
	end
end

local function restoreInstance(inst: Instance)
	local t = inst:GetAttribute(BodyRestore.TRANSPARENCY_ORIG_ATTR)
	if typeof(t) == "number" and BodyRestore.isFadeable(inst) then
		-- Restore THROUGH a tween rather than by assignment: cloak fades are TweenService-driven, and
		-- TweenService cancels an existing tween only when a new one targets the same property. A plain
		-- write would be overwritten a frame later by the fade we were trying to cancel.
		TweenService:Create(inst, INSTANT, { Transparency = t }):Play()
	end
	if t ~= nil then
		inst:SetAttribute(BodyRestore.TRANSPARENCY_ORIG_ATTR, nil)
	end

	local e = inst:GetAttribute(BodyRestore.ENABLED_ORIG_ATTR)
	if typeof(e) == "boolean" and BodyRestore.isEmitter(inst) then
		(inst :: any).Enabled = e
	end
	if e ~= nil then
		inst:SetAttribute(BodyRestore.ENABLED_ORIG_ATTR, nil)
	end
end

-- Put `model` back to how it looked before any ability touched it. Safe to call on a clean model
-- (every step is a no-op without a stored original) and safe to call twice.
function BodyRestore.restore(model: Model)
	-- Bump the tokens FIRST: in-flight fade/scale tasks compare against them and bail, so a restore
	-- landing mid-transform can't be overwritten a moment later by the tween it interrupted. Only for
	-- models that actually carry a token, so this doesn't stamp attributes onto untouched bodies.
	local scaleToken = model:GetAttribute(BodyRestore.SCALE_TOKEN_ATTR)
	if typeof(scaleToken) == "number" then
		model:SetAttribute(BodyRestore.SCALE_TOKEN_ATTR, scaleToken + 1)
	end
	local invisToken = model:GetAttribute(BodyRestore.TRANSPARENCY_TOKEN_ATTR)
	if typeof(invisToken) == "number" then
		model:SetAttribute(BodyRestore.TRANSPARENCY_TOKEN_ATTR, invisToken + 1)
	end

	local origScale = model:GetAttribute(BodyRestore.SCALE_ORIG_ATTR)
	if typeof(origScale) == "number" then
		pcall(function()
			model:ScaleTo(origScale)
		end)
		model:SetAttribute(BodyRestore.SCALE_ORIG_ATTR, nil)
	end

	restoreInstance(model)
	for _, d in model:GetDescendants() do
		restoreInstance(d)
	end
end

return BodyRestore
