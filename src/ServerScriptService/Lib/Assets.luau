-- Server-only asset accessor. Maps the canonical ServerStorage layout:
--   ServerStorage/Assets/
--     Brainrots/    <- all rarity folders (Common, Rare, ..., LuckyBlocks, Exclusive *)
--     Drills/       <- DrillVehicle_* models
--     Animations/   <- CarryAnimation + other shared anim scripts
--     Particles/    <- ConfettiParticle and other VFX templates
--
-- Multiple legacy/transitional names are accepted so the game works while you
-- reorganize. Resolution order (first non-empty hit wins):
--   1. ServerStorage/Assets/Brainrots
--   2. ServerStorage/Assets/BrainrotTemplates  (user moved without renaming)
--   3. ServerStorage/BrainrotTemplates         (untouched legacy)

local ServerStorage = game:GetService("ServerStorage")

local Assets = {}

local ASSETS_FOLDER = "Assets"
local POLL_INTERVAL = 0.1

-- Each category has a canonical name (the first one) plus accepted aliases.
local SEARCH_PATHS = {
	Brainrots = {
		{ "Assets", "Brainrots" },
		{ "Assets", "BrainrotTemplates" },
		{ "BrainrotTemplates" },
	},
	Drills = {
		{ "Assets", "Drills" },
	},
	Animations = {
		{ "Assets", "Animations" },
	},
	Particles = {
		{ "Assets", "Particles" },
	},
}

-- ── Internal ─────────────────────────────────────────────────────────────

local function resolvePath(path)
	local node = ServerStorage
	for _, segment in ipairs(path) do
		node = node:FindFirstChild(segment)
		if not node then return nil end
	end
	return node
end

-- Sync search: first existing match wins. Empty folders count as a match.
local function findCategoryNow(category)
	local paths = SEARCH_PATHS[category]
	if not paths then return nil end
	for _, path in ipairs(paths) do
		local node = resolvePath(path)
		if node and node:IsA("Folder") then return node end
	end
	return nil
end

-- Async search: polls every POLL_INTERVAL until a match appears or timeout. Returns
-- the first non-empty match if any; if no non-empty match by timeout, returns the
-- first empty match; otherwise nil.
local function waitCategory(category, timeoutSeconds)
	local deadline = os.clock() + timeoutSeconds
	local firstEmpty = nil
	while true do
		local paths = SEARCH_PATHS[category]
		if paths then
			for _, path in ipairs(paths) do
				local node = resolvePath(path)
				if node and node:IsA("Folder") then
					if #node:GetChildren() > 0 then return node end
					if not firstEmpty then firstEmpty = node end
				end
			end
		end
		if os.clock() >= deadline then break end
		task.wait(POLL_INTERVAL)
	end
	return firstEmpty
end

-- Locate a child by name across the category's search paths.
local function findChildIn(category, name)
	local paths = SEARCH_PATHS[category]
	if not paths then return nil end
	for _, path in ipairs(paths) do
		local node = resolvePath(path)
		if node then
			local child = node:FindFirstChild(name)
			if child then return child end
		end
	end
	-- Legacy: also look at the ServerStorage root for animations/particles/drills
	-- whose templates may still live there.
	local rootChild = ServerStorage:FindFirstChild(name)
	if rootChild then return rootChild end
	return nil
end

-- ── Brainrot templates ──────────────────────────────────────────────────

function Assets.Brainrots()
	return findCategoryNow("Brainrots")
end

function Assets.WaitForBrainrots(timeoutSeconds)
	local f = waitCategory("Brainrots", timeoutSeconds or 10)
	if not f then
		warn("[Assets] No Brainrot templates found. Checked: " ..
			"Assets/Brainrots, Assets/BrainrotTemplates, BrainrotTemplates.")
	end
	return f
end

function Assets.GetBrainrotFolder(rarity)
	local root = Assets.Brainrots()
	return root and root:FindFirstChild(rarity)
end

function Assets.GetBrainrotTemplate(rarity, name)
	local folder = Assets.GetBrainrotFolder(rarity)
	return folder and folder:FindFirstChild(name)
end

-- ── Drill vehicles ──────────────────────────────────────────────────────

function Assets.GetDrillVehicle(name)
	return findChildIn("Drills", name)
end

-- ── Animations ──────────────────────────────────────────────────────────

function Assets.GetCarryAnimation()
	return findChildIn("Animations", "CarryAnimation")
end

-- ── Particle / VFX templates ────────────────────────────────────────────

function Assets.GetParticle(name)
	return findChildIn("Particles", name)
end

function Assets.GetConfettiParticle()
	return Assets.GetParticle("ConfettiParticle")
end

-- ── Diagnostics ─────────────────────────────────────────────────────────

function Assets.Init()
	local missing = {}
	for category, _ in pairs(SEARCH_PATHS) do
		if not findCategoryNow(category) then table.insert(missing, category) end
	end
	if #missing > 0 then
		warn(string.format(
			"[Assets] Missing categories: %s. Create them under ServerStorage/Assets/ in Studio.",
			table.concat(missing, ", ")
		))
	end
end

return Assets
