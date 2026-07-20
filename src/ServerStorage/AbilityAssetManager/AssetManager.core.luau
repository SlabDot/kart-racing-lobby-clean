--!nonstrict
-- nonstrict: Studio plugin module; reads ModuleScript.Source (edit-time only).
--@title: AssetManager.core
--[[@description:
	Pure logic for the Ability Asset Manager plugin (no `plugin` global, no UI):

	  * scan()              — for every ability, cross-reference what the CODE asks
	    for (parsed from each ModuleScript's Source) against what EXISTS under
	    ReplicatedStorage.Scripts.AbilityAssets, returning a structured report.
	  * formatReport(report)— a copy-paste text dump (for feeding the state back).

	Stub CREATION lives in AssetManager.scaffold; location/resolve helpers live in
	AssetPaths (shared with the scaffold). This module only reads the tree.

	WHY parse the Source: the manifest (Abilities/ASSET_MANIFEST.md) is hand-kept and
	drifts; the live source never lies. We read `Assets.spawnVFX/playSound/.../get`
	call sites, resolving literal ids/names plus same-file `FOO = "..."` constants
	(so ABILITY_ID / CONFIG.AmmoModelPath resolve). Anything dynamic ("VFX/"..name)
	is counted, not guessed. See Util/Assets.luau for the path scheme.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local AssetPaths = require(script.Parent:FindFirstChild("AssetPaths"))

local Core = {}

local CATEGORIES = AssetPaths.CATEGORIES
-- Parsing the Assets module's own function bodies would yield its parameter names
-- ("abilityId") as ids; skip it. Its signatures are skipped anyway (non-literal).
local SKIP_MODULE_NAMES = { Assets = true }

-- Coverage supplement: a few abilities route asset lookups through SHARED helpers
-- (Util/Traps, the primitive engine, dynamic "VFX/"..name) where the literal id is a
-- PARAMETER, not at the call site — so the static parser can't attribute them. These
-- are seeded from Abilities/ASSET_MANIFEST.md and merged in, tagged "(manifest)" so
-- the report stays honest about what was statically proven vs. hand-listed. Anything
-- the parser CAN see (direct Assets.* calls) is authoritative and overrides this.
local SUPPLEMENT: { [string]: { string } } = {
	CutTheBrakes = { "VFX/SkidTrail", "Sounds/Screech" },
	FreakyFriday = { "VFX/Swirl", "Sounds/Chime" },
	Magnetizer = { "VFX/Magnetic Ray", "VFX/Sparkle" },
	NitroBoost = { "VFX/Default/PipeLeft", "VFX/Default/PipeRight", "VFX/Default/PipeMiddle" },
	OilSpill = { "Sounds/Slip", "Models/DefaultOilSpill" },
	SlimeThrow = { "VFX/Splat", "VFX/Drip", "Sounds/Throw", "Sounds/Splat", "Models/Projectile" },
	SmokeScreen = { "VFX/SmokeCloud", "Sounds/Hiss" },
	SpikeStrip = { "Models/DefaultSpike", "Sounds/TirePop" },
	TNTDrop = { "Models/DefaultTNT" },
	TripMine = { "VFX/Explosion", "Sounds/Alarm", "Models/Mine" },
	UFO = { "Models/UFO", "Sounds/Hovering" },
}

local function trim(s: string): string
	return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

-- ── needs extraction (parse Source) ──────────────────────────────────────────

-- Same-file string constants so ABILITY_ID / CONFIG.AmmoModelPath resolve. Captures
-- any `name = "literal"` (locals AND table fields), which is all we look up by key.
local function symbolMap(src: string): { [string]: string }
	local map: { [string]: string } = {}
	for name, val in string.gmatch(src, '([%a_][%w_]*)%s*=%s*"([^"]*)"') do
		map[name] = val
	end
	return map
end

-- Resolve a call argument to a string: a "literal", or a same-file constant
-- (ABILITY_ID, CONFIG.Field). Returns nil for concatenations / unknown symbols.
local function resolveArg(raw: string, symbols: { [string]: string }): string?
	raw = trim(raw)
	local lit = raw:match('^"([^"]*)"$')
	if lit then return lit end
	if raw:find("..", 1, true) then return nil end -- string concat -> dynamic
	local field = raw:match("%.([%a_][%w_]*)$") or raw:match("^([%a_][%w_]*)$")
	if field and symbols[field] then return symbols[field] end
	return nil
end

-- fn + 2nd-arg name -> a "<Category>/<Name>" path, or nil if the fn isn't a leaf
-- lookup (getFolder is category-level).
local function needPathFor(fn: string, name: string): string?
	if fn == "spawnVFX" then
		return "VFX/" .. name
	elseif fn == "playSound" or fn == "playSoundWithFallback" then
		return "Sounds/" .. name
	elseif fn == "get" or fn == "has" then
		-- name is already a category path ("VFX/Burst"); only count real leaves.
		return if name:find("/") then name else nil
	end
	return nil
end

-- Parse one module's Source: fills needsById[id][path] = true, bumps `dynamic` for
-- leaf calls we couldn't fully resolve (honest about the gaps).
local function parseSource(src: string, needsById: { [string]: { [string]: boolean } }, counters: { dynamic: number })
	local symbols = symbolMap(src)
	-- Assets.<fn>( arg1 , arg2  ...   arg1/arg2 carry no commas or parens.
	for fn, a1, a2 in string.gmatch(src, "Assets%.([%a]+)%s*%(%s*([^,%(%)]-)%s*,%s*([^,%(%)]-)%s*[,%)]") do
		if fn == "getFolder" then continue end
		local id = resolveArg(a1, symbols)
		local name = resolveArg(a2, symbols)
		if not id or not name then
			-- Only count calls that WOULD have produced a leaf (ignore signatures etc).
			if needPathFor(fn, name or "x/y") then
				counters.dynamic += 1
			end
			continue
		end
		local path = needPathFor(fn, name)
		if not path then continue end
		needsById[id] = needsById[id] or {}
		needsById[id][path] = true
	end
end

-- ── public: scan ─────────────────────────────────────────────────────────────

export type Item = { path: string, status: string, detail: string, source: string }
export type AbilityReport = {
	id: string,
	hasFolder: boolean,
	items: { Item },   -- one per asset the code asks for
	extras: { string },-- present under the folder but never referenced
}
export type SkinReport = {
	abilityId: string,
	skinId: string,
	name: string,
	hasFolder: boolean,
	needs: { Item },        -- the skin's declared Needs + their status
	overrides: { string },  -- what it actually authors (informational)
}
export type Report = {
	abilities: { AbilityReport },
	skins: { SkinReport },
	dynamicCalls: number,
	summary: { abilities: number, ok: number, missing: number, empty: number, skinGaps: number },
}

-- Status of one needed asset path under a start folder (an ability folder, or a skin's).
local function statusOf(idFolder: Instance?, hasFolder: boolean, path: string): (string, string)
	if not hasFolder then return "MISSING", "asset folder absent" end
	local leaf = AssetPaths.resolveLeaf(idFolder, path)
	if not leaf then return "MISSING", "" end
	if leaf:IsA("Sound") then
		if leaf.SoundId == nil or leaf.SoundId == "" then
			return "EMPTY", "Sound has no SoundId"
		end
		return "OK", "id " .. tostring(leaf.SoundId)
	end
	if leaf:IsA("Model") then
		return "OK", if leaf.PrimaryPart then "Model (PrimaryPart set)" else "Model (NO PrimaryPart)"
	end
	return "OK", leaf.ClassName
end

-- Direct children under each category folder that no need references = extras.
local function extrasFor(idFolder: Instance?, needSet: { [string]: boolean }): { string }
	local extras: { string } = {}
	if not idFolder then return extras end
	for _, cat in CATEGORIES do
		local catFolder = idFolder:FindFirstChild(cat)
		if catFolder then
			for _, child in catFolder:GetChildren() do
				local p = cat .. "/" .. child.Name
				if not needSet[p] then
					table.insert(extras, p)
				end
			end
		end
	end
	return extras
end

function Core.scan(): Report
	local needsById: { [string]: { [string]: boolean } } = {}
	local counters = { dynamic = 0 }

	local aroot = AssetPaths.abilitiesRoot()
	if aroot then
		for _, d in aroot:GetDescendants() do
			if d:IsA("ModuleScript") and not SKIP_MODULE_NAMES[d.Name] then
				local ok, src = pcall(function() return d.Source end)
				if ok and type(src) == "string" then
					parseSource(src, needsById, counters)
				end
			end
		end
	end

	-- Merge the manifest supplement (helper-indirected abilities). Code-resolved
	-- paths win; supplement only ADDS paths the parser couldn't see. Track which
	-- (id|path) came solely from the supplement so the report can tag them.
	local supplementOnly: { [string]: boolean } = {}
	for id, paths in SUPPLEMENT do
		needsById[id] = needsById[id] or {}
		for _, p in paths do
			if not needsById[id][p] then
				needsById[id][p] = true
				supplementOnly[id .. "|" .. p] = true
			end
		end
	end

	local froot = AssetPaths.assetsRoot()

	-- Union of ids: those referenced in code + those with an asset folder.
	local idSet: { [string]: boolean } = {}
	for id in needsById do idSet[id] = true end
	if froot then
		for _, child in froot:GetChildren() do
			if child:IsA("Folder") then idSet[child.Name] = true end
		end
	end
	local ids: { string } = {}
	for id in idSet do table.insert(ids, id) end
	table.sort(ids)

	local report: Report = {
		abilities = {},
		skins = {},
		dynamicCalls = counters.dynamic,
		summary = { abilities = 0, ok = 0, missing = 0, empty = 0, skinGaps = 0 },
	}

	for _, id in ids do
		local idFolder = if froot then froot:FindFirstChild(id) else nil
		local hasFolder = idFolder ~= nil
		local needSet = needsById[id] or {}

		-- Stable-ordered list of needed paths.
		local paths: { string } = {}
		for p in needSet do table.insert(paths, p) end
		table.sort(paths)

		local items: { Item } = {}
		for _, p in paths do
			local status, detail = statusOf(idFolder, hasFolder, p)
			local source = if supplementOnly[id .. "|" .. p] then "manifest" else "code"
			table.insert(items, { path = p, status = status, detail = detail, source = source })
			if status == "OK" then
				report.summary.ok += 1
			elseif status == "EMPTY" then
				report.summary.empty += 1
			else
				report.summary.missing += 1
			end
		end

		table.insert(report.abilities, {
			id = id,
			hasFolder = hasFolder,
			items = items,
			extras = extrasFor(idFolder, needSet),
		})
	end

	report.summary.abilities = #report.abilities

	-- ── ability skins ────────────────────────────────────────────────────────
	-- A skin silently inherits anything it doesn't author, so "no override" is usually
	-- CORRECT and can't be flagged on its own. Only a skin's declared `Needs` counts as
	-- a gap; `overrides` is listed purely so you can see what it actually carries.
	local okSkinCfg, SkinConfig = pcall(function()
		return require(ReplicatedStorage.Config.AbilitySkinConfig)
	end)
	if okSkinCfg and type(SkinConfig) == "table" and type(SkinConfig.Skins) == "table" then
		local abilityIds: { string } = {}
		for abilityId in SkinConfig.Skins do table.insert(abilityIds, abilityId) end
		table.sort(abilityIds)

		for _, abilityId in abilityIds do
			for _, skin in SkinConfig.Skins[abilityId] do
				local skinFolder = AssetPaths.skinFolder(abilityId, skin.Id)
				local hasFolder = skinFolder ~= nil

				local needs: { Item } = {}
				for _, path in (skin.Needs or {}) do
					local status, detail = statusOf(skinFolder, hasFolder, path)
					table.insert(needs, { path = path, status = status, detail = detail, source = "skin" })
					if status ~= "OK" then
						report.summary.skinGaps += 1
					end
				end

				local overrides: { string } = {}
				if skinFolder then
					for _, cat in CATEGORIES do
						local catFolder = skinFolder:FindFirstChild(cat)
						if catFolder then
							for _, child in catFolder:GetChildren() do
								table.insert(overrides, cat .. "/" .. child.Name)
							end
						end
					end
					table.sort(overrides)
				end

				table.insert(report.skins, {
					abilityId = abilityId,
					skinId = skin.Id,
					name = skin.Name,
					hasFolder = hasFolder,
					needs = needs,
					overrides = overrides,
				})
			end
		end
	end

	return report
end

-- ── public: derived queries ──────────────────────────────────────────────────

-- Collect every MISSING/EMPTY path in the report, grouped by ability id. Used by the
-- "Scaffold all missing" action.
function Core.missingByAbility(report: Report): { [string]: { string } }
	local out: { [string]: { string } } = {}
	for _, ab in report.abilities do
		for _, item in ab.items do
			if item.status ~= "OK" then
				out[ab.id] = out[ab.id] or {}
				table.insert(out[ab.id], item.path)
			end
		end
	end
	return out
end

-- Resolve the live Instance for a needed path (for "select / jump to it").
function Core.resolve(id: string, path: string): Instance?
	return AssetPaths.resolveLeaf(AssetPaths.idFolder(id), path)
end

-- ── public: text report (copy-paste back) ────────────────────────────────────

local MARK = { OK = "[ok]   ", MISSING = "[MISS] ", EMPTY = "[empty]" }

function Core.formatReport(report: Report): string
	local L: { string } = {}
	local function add(s: string) table.insert(L, s) end

	add("ABILITY ASSET REPORT")
	add("=====================")
	add(string.format(
		"%d abilities | ok %d | missing %d | empty-sound %d | skin-gaps %d | dynamic-calls %d",
		report.summary.abilities, report.summary.ok, report.summary.missing,
		report.summary.empty, report.summary.skinGaps, report.dynamicCalls))
	add("Legend: [ok] present  [MISS] not authored  [empty] Sound with no id")
	add("")

	for _, ab in report.abilities do
		local flag = if ab.hasFolder then "" else "   <-- NO ASSET FOLDER"
		add(ab.id .. flag)
		if #ab.items == 0 then
			add("  (no statically-resolved asset references)")
		end
		for _, item in ab.items do
			local detail = if item.detail ~= "" then "  (" .. item.detail .. ")" else ""
			local tag = if item.source == "manifest" then "  ~manifest" else ""
			add(string.format("  %s %s%s%s", MARK[item.status] or "[?]    ", item.path, detail, tag))
		end
		for _, extra in ab.extras do
			add(string.format("  [extra] %s  (present, not referenced in code)", extra))
		end
		add("")
	end

	if #report.skins > 0 then
		add("ABILITY SKINS")
		add("=============")
		add("A skin INHERITS anything it doesn't author, so a missing override is usually fine.")
		add("Only paths a skin declares in AbilitySkinConfig `Needs` are reported as gaps.")
		add("")
		for _, sk in report.skins do
			local flag = if sk.hasFolder then "" else "   <-- NO SKIN FOLDER"
			add(string.format("%s / %s (%s)%s", sk.abilityId, sk.skinId, sk.name, flag))
			for _, item in sk.needs do
				local detail = if item.detail ~= "" then "  (" .. item.detail .. ")" else ""
				add(string.format("  %s %s%s  ~needs own", MARK[item.status] or "[?]    ", item.path, detail))
			end
			if #sk.overrides == 0 then
				add("  (inherits everything from the base ability)")
			else
				add("  overrides: " .. table.concat(sk.overrides, ", "))
			end
			add("")
		end
	end

	if report.dynamicCalls > 0 then
		add(string.format(
			"NOTE: %d Assets call(s) used a dynamic name ('VFX/'..name) and couldn't be",
			report.dynamicCalls))
		add("resolved statically — check Magnetizer / Traps-based abilities by hand.")
	end

	return table.concat(L, "\n")
end

return Core
