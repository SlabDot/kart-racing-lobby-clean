--!nonstrict
-- nonstrict: Studio plugin module; raw Instance reflection trips strict typing.
--@title: DumpTree
--[[@description:
	Serialize any selected Instance (a workspace VFX rig, a Model, a folder of
	emitters, …) to a readable TEXT tree so it can be copy-pasted out of Studio and
	handed to chat. This is the "show me what you have" half of importing assets:
	you select the thing in the Explorer, hit the button, and get a plain-text dump
	of the hierarchy + the import-relevant properties of each instance.

	Curated, NOT a full reflection dump: for each class we print the handful of
	properties that actually matter to recreate a visual effect (ParticleEmitter
	curves, Beam widths, Light range, Part size/material, Sound id, …) plus any
	Attributes. Anything we don't have a property list for still prints its
	class + name + children, so structure is never lost.

	Pure: no `plugin` global, no UI. `dump(roots)` -> string.
]]

local DumpTree = {}

-- Import-relevant properties per class. Small and visual on purpose — enough to
-- understand / rebuild a rig, not every reflected member. BasePart / Light fall
-- back to a base list when an exact class isn't keyed.
local PROPS: { [string]: { string } } = {
	ParticleEmitter = {
		"Texture", "Enabled", "Rate", "Lifetime", "Speed", "Rotation", "RotSpeed",
		"Size", "Transparency", "Color", "LightEmission", "LightInfluence",
		"Orientation", "EmissionDirection", "Acceleration", "Drag", "VelocityInheritance",
		"SpreadAngle", "ZOffset", "TimeScale", "Shape", "ShapeStyle", "LockedToPart",
		"FlipbookLayout", "Brightness", "WindAffectsDrag",
	},
	Beam = {
		"Texture", "TextureLength", "TextureSpeed", "TextureMode", "Color",
		"Transparency", "Width0", "Width1", "CurveSize0", "CurveSize1",
		"FaceCamera", "Segments", "LightEmission", "LightInfluence", "ZOffset", "Enabled",
	},
	Trail = {
		"Texture", "Color", "Transparency", "Lifetime", "WidthScale", "MinLength",
		"MaxLength", "FaceCamera", "LightEmission", "LightInfluence", "TextureMode",
		"TextureLength", "Enabled",
	},
	PointLight = { "Color", "Brightness", "Range", "Shadows", "Enabled" },
	SpotLight = { "Color", "Brightness", "Range", "Angle", "Face", "Shadows", "Enabled" },
	SurfaceLight = { "Color", "Brightness", "Range", "Angle", "Face", "Shadows", "Enabled" },
	Sound = { "SoundId", "Volume", "Looped", "PlaybackSpeed", "TimePosition", "RollOffMaxDistance", "RollOffMinDistance", "RollOffMode" },
	Attachment = { "Position", "Orientation", "Visible" },
	Part = { "Size", "Color", "Material", "Transparency", "Reflectance", "Shape", "CanCollide", "Anchored", "CastShadow" },
	MeshPart = { "Size", "Color", "Material", "Transparency", "Reflectance", "MeshId", "TextureID", "CanCollide", "Anchored" },
	UnionOperation = { "Size", "Color", "Material", "Transparency", "Reflectance", "CanCollide", "Anchored" },
	SpecialMesh = { "MeshId", "TextureId", "Scale", "Offset", "MeshType", "VertexColor" },
	BlockMesh = { "Scale", "Offset" },
	Decal = { "Texture", "Color3", "Transparency", "Face" },
	Texture = { "Texture", "Color3", "Transparency", "Face", "StudsPerTileU", "StudsPerTileV" },
	Model = { "PrimaryPart" },
	Highlight = { "FillColor", "FillTransparency", "OutlineColor", "OutlineTransparency", "DepthMode", "Enabled" },
	ParticleEmitterWind = {},
}

-- ── value formatting ─────────────────────────────────────────────────────────

local function color3(c: Color3): string
	return string.format("(%d, %d, %d)", math.round(c.R * 255), math.round(c.G * 255), math.round(c.B * 255))
end

local function numberSequence(ns: NumberSequence): string
	local parts: { string } = {}
	for _, kp in ns.Keypoints do
		if kp.Envelope ~= 0 then
			table.insert(parts, string.format("%.3g@%.2f±%.3g", kp.Value, kp.Time, kp.Envelope))
		else
			table.insert(parts, string.format("%.3g@%.2f", kp.Value, kp.Time))
		end
	end
	return "seq{ " .. table.concat(parts, ", ") .. " }"
end

local function colorSequence(cs: ColorSequence): string
	local parts: { string } = {}
	for _, kp in cs.Keypoints do
		table.insert(parts, string.format("%s@%.2f", color3(kp.Value), kp.Time))
	end
	return "colseq{ " .. table.concat(parts, ", ") .. " }"
end

local function value(v: any): string
	local t = typeof(v)
	if t == "Color3" then
		return "Color3" .. color3(v)
	elseif t == "Vector3" then
		return string.format("Vector3(%.3g, %.3g, %.3g)", v.X, v.Y, v.Z)
	elseif t == "Vector2" then
		return string.format("Vector2(%.3g, %.3g)", v.X, v.Y)
	elseif t == "NumberSequence" then
		return numberSequence(v)
	elseif t == "ColorSequence" then
		return colorSequence(v)
	elseif t == "NumberRange" then
		if v.Min == v.Max then return string.format("%.3g", v.Min) end
		return string.format("%.3g..%.3g", v.Min, v.Max)
	elseif t == "EnumItem" then
		return tostring(v)
	elseif t == "CFrame" then
		local p = v.Position
		return string.format("CFrame(pos %.3g, %.3g, %.3g)", p.X, p.Y, p.Z)
	elseif t == "Instance" then
		return v.ClassName .. " \"" .. v.Name .. "\""
	elseif t == "string" then
		return "\"" .. v .. "\""
	elseif t == "boolean" or t == "number" then
		return tostring(v)
	else
		return tostring(v)
	end
end

-- Pick the property list for an instance: exact class first, then base-class fallbacks.
local function propsFor(inst: Instance): { string }?
	local exact = PROPS[inst.ClassName]
	if exact then return exact end
	if inst:IsA("BasePart") then return PROPS.Part end
	if inst:IsA("Light") then return PROPS.PointLight end
	return nil
end

-- ── public ───────────────────────────────────────────────────────────────────

-- Serialize one or more root instances to a text tree. Returns the dump string.
function DumpTree.dump(roots: { Instance }): string
	local L: { string } = {}
	local function add(s: string) table.insert(L, s) end

	local count = 0
	local function walk(inst: Instance, depth: number)
		count += 1
		local indent = string.rep("  ", depth)
		add(string.format("%s%s  \"%s\"", indent, inst.ClassName, inst.Name))

		local props = propsFor(inst)
		if props then
			for _, p in props do
				local ok, val = pcall(function() return (inst :: any)[p] end)
				if ok and val ~= nil then
					add(string.format("%s    %s = %s", indent, p, value(val)))
				end
			end
		end

		local attrs = inst:GetAttributes()
		for k, v in attrs do
			add(string.format("%s    @%s = %s", indent, k, value(v)))
		end

		for _, child in inst:GetChildren() do
			walk(child, depth + 1)
		end
	end

	for _, r in roots do
		walk(r, 0)
		add("")
	end

	-- Header is prepended once `count` is known.
	table.insert(L, 1, "")
	table.insert(L, 1, "(curated import-relevant properties per class; full hierarchy preserved)")
	table.insert(L, 1, string.format("INSTANCE DUMP — %d instance(s) across %d root(s). Copy this back to chat.", count, #roots))
	return table.concat(L, "\n")
end

return DumpTree
