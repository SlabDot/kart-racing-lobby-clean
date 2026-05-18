--[[
	Studio Plugin — Organize Characters

	Reads every instance inside a source folder (or the current Explorer
	selection), fuzzy-matches each one's name against the Champions roster,
	renames the model to its canonical id, and moves it into

		ReplicatedStorage/Assets/Characters/Cost<N>/<championId>/

	Two buttons:
	  • Organize Characters — does the work on your current selection.
	  • List Champion IDs   — prints the full roster to Output.

	The matcher normalises names (lowercase, strip spaces/punct), then tries
	exact id / name / alias match, then substring fallback. Unmatched
	models are listed so you can rename them and re-run.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Selection         = game:GetService("Selection")
local ChangeHistory     = game:GetService("ChangeHistoryService")

local toolbar = plugin:CreateToolbar("Anime Roster")
local btnOrg  = toolbar:CreateButton("Organize Characters", "Sort selected models into Assets/Characters/Cost<N>/<id>/", "rbxasset://textures/AnimationEditor/button_control_pause.png")
local btnList = toolbar:CreateButton("List Champion IDs",   "Print every champion id/name/cost to the Output window",   "rbxasset://textures/AnimationEditor/button_control_play.png")

--------------------------------------------------------------------------
-- Champion roster. Keep in sync with
-- ReplicatedStorage/Scripts/Lists/Champions.lua
-- Each entry: id, displayName, cost, aliases[]
--------------------------------------------------------------------------
local ROSTER = {
	-- Cost 1
	{ id = "buggy",       name = "Emperor Buggy",             cost = 1, aliases = { "buggy", "emperorbuggy", "buggytheclown" } },
	{ id = "vaccineman",  name = "Vaccine Man",               cost = 1, aliases = { "vaccineman", "vaccine" } },
	{ id = "ginyu",       name = "Captain Ginyu",             cost = 1, aliases = { "ginyu", "captainginyu" } },
	{ id = "polnareff",   name = "Jean Pierre Polnareff",     cost = 1, aliases = { "polnareff", "jeanpolnareff", "silverchariot", "polneraff" } },
	{ id = "gaara",       name = "Gaara of the Sand",         cost = 1, aliases = { "gaara", "garaa", "sand" } },
	{ id = "kakashi",     name = "Kakashi Hatake",            cost = 1, aliases = { "kakashi", "kakashihatake", "hatake" } },
	{ id = "ace",         name = "Portgas D. Ace",            cost = 1, aliases = { "ace", "portgasdace", "portgas", "firefist" } },
	{ id = "boa",         name = "Boa Hancock",               cost = 1, aliases = { "boa", "hancock", "boahancock" } },
	-- Cost 2
	{ id = "tanjiro",     name = "Tanjiro Kamado",            cost = 2, aliases = { "tanjiro", "tanjirokamado", "kamado", "waterbreathing" } },
	{ id = "zenitsu",     name = "Zenitsu Agatsuma",          cost = 2, aliases = { "zenitsu", "agatsuma", "zenitsuagatsuma", "thunderbreathing" } },
	{ id = "inosuke",     name = "Inosuke Hashibira",         cost = 2, aliases = { "inosuke", "hashibira", "inosukehashibira", "beastbreathing" } },
	{ id = "nezuko",      name = "Nezuko Kamado",             cost = 2, aliases = { "nezuko", "nezukokamado" } },
	{ id = "yuji",        name = "Yuji Itadori",              cost = 2, aliases = { "yuji", "itadori", "yujiitadori", "uiji" } },
	{ id = "genos",       name = "Genos",                     cost = 2, aliases = { "genos", "demoncyborg" } },
	{ id = "doflamingo",  name = "Donquixote Doflamingo",     cost = 2, aliases = { "doflamingo", "doffy", "donquixote" } },
	{ id = "mahito",      name = "Mahito",                    cost = 2, aliases = { "mahito" } },
	{ id = "jotaro",      name = "Jotaro Kujo",               cost = 2, aliases = { "jotaro", "jotarokujo", "starplatinum" } },
	{ id = "obito",       name = "Obito Uchiha",              cost = 2, aliases = { "obito", "obitouchiha", "tobi" } },
	{ id = "yamato",      name = "Yamato",                    cost = 2, aliases = { "yamato", "oden" } },
	{ id = "giorno",      name = "Giorno Giovanna",           cost = 2, aliases = { "giorno", "giogio", "giornogiovanna", "goldexperience" } },
	{ id = "zoro",        name = "Roronoa Zoro",              cost = 2, aliases = { "zoro", "ronoa", "roronoazoro", "zorro" } },
	-- Cost 3
	{ id = "shinobu",     name = "Shinobu Kocho",             cost = 3, aliases = { "shinobu", "shinobukocho", "kocho", "insectbreathing", "butterflyhashira" } },
	{ id = "itachi",      name = "Itachi Uchiha",             cost = 3, aliases = { "itachi", "itachiuchiha" } },
	{ id = "naruto",      name = "Naruto Uzumaki",            cost = 3, aliases = { "naruto", "narutouzumaki", "uzumaki" } },
	{ id = "luffy",       name = "Monkey D. Luffy",           cost = 3, aliases = { "luffy", "monkeydluffy", "monkeyd", "strawhat" } },
	{ id = "sasuke",      name = "Sasuke Uchiha",             cost = 3, aliases = { "sasuke", "sasukeuchiha" } },
	{ id = "kaneki",      name = "Ken Kaneki",                cost = 3, aliases = { "kaneki", "kenkaneki", "centipede" } },
	{ id = "frieza",      name = "Lord Frieza",               cost = 3, aliases = { "frieza", "freeza", "lordfrieza", "freezer" } },
	{ id = "diavolo",     name = "Diavolo",                   cost = 3, aliases = { "diavolo", "kingcrimson", "doppio" } },
	{ id = "truemahito",  name = "True Mahito",               cost = 3, aliases = { "truemahito", "mahitotrue", "polymorphic", "isomer" } },
	{ id = "lelouch",     name = "Lelouch vi Britannia",      cost = 3, aliases = { "lelouch", "lelouchvi", "lelouchbritannia", "zero", "vibritannia" } },
	-- Cost 4
	{ id = "akaza",       name = "Akaza, Upper Moon Three",   cost = 4, aliases = { "akaza", "uppermoonthree", "uppermoon3" } },
	{ id = "madara",      name = "Madara Uchiha",             cost = 4, aliases = { "madara", "madarauchiha" } },
	{ id = "kaido",       name = "Kaido of the Beasts",       cost = 4, aliases = { "kaido", "kaidou", "beasts" } },
	{ id = "shanks",      name = "Red-Haired Shanks",         cost = 4, aliases = { "shanks", "redhairedshanks", "redhair" } },
	{ id = "boros",       name = "Lord Boros",                cost = 4, aliases = { "boros", "lordboros" } },
	{ id = "cosmicgarou", name = "Cosmic Fear Garou",         cost = 4, aliases = { "garou", "cosmicgarou", "cosmicfeargarou", "cosmicfear", "feargarou" } },
	{ id = "dio",         name = "DIO",                       cost = 4, aliases = { "dio", "diobrando", "theworld", "zawarudo" } },
	{ id = "perfectcell", name = "Perfect Cell",              cost = 4, aliases = { "cell", "perfectcell" } },
	-- Cost 5
	{ id = "escanor",     name = "Escanor, The One",          cost = 5, aliases = { "escanor", "theone", "thesun", "sun", "lionssin" } },
	{ id = "goku",        name = "Son Goku (Ultra Instinct)", cost = 5, aliases = { "goku", "songoku", "ultrainstinct", "ui", "uigoku" } },
	{ id = "saitama",     name = "Saitama",                   cost = 5, aliases = { "saitama", "onepunchman", "caped" } },
	{ id = "gojo",        name = "Satoru Gojo",               cost = 5, aliases = { "gojo", "satorugojo", "satoru" } },
	{ id = "beerus",      name = "Beerus, God of Destruction",cost = 5, aliases = { "beerus", "bills", "godofdestruction" } },
	{ id = "zeno",        name = "Grand Zeno",                cost = 5, aliases = { "zeno", "grandzeno", "zenosama", "zenochan" } },
}

--------------------------------------------------------------------------
-- Normalisation + matching
--------------------------------------------------------------------------
local function norm(s)
	if not s then return "" end
	s = string.lower(s)
	s = string.gsub(s, "[^%a%d]", "")
	return s
end

local INDEX = {}
for _, entry in ipairs(ROSTER) do
	INDEX[norm(entry.id)]   = entry
	INDEX[norm(entry.name)] = entry
	for _, alias in ipairs(entry.aliases or {}) do
		INDEX[norm(alias)] = entry
	end
end

-- Substring matching prefers the longest alias, so "truemahito" beats "mahito".
local SUBSTRING_KEYS = {}
for key in pairs(INDEX) do
	if #key >= 4 then table.insert(SUBSTRING_KEYS, key) end
end
table.sort(SUBSTRING_KEYS, function(a, b) return #a > #b end)

local function matchChampion(rawName)
	local n = norm(rawName)
	if n == "" then return nil end
	if INDEX[n] then return INDEX[n] end
	for _, key in ipairs(SUBSTRING_KEYS) do
		if string.find(n, key, 1, true) then return INDEX[key] end
	end
	return nil
end

--------------------------------------------------------------------------
-- Folder helpers
--------------------------------------------------------------------------
local function ensureFolder(parent, name)
	local existing = parent:FindFirstChild(name)
	if existing then return existing end
	local f = Instance.new("Folder")
	f.Name = name
	f.Parent = parent
	return f
end

local function destFor(entry)
	local assets     = ensureFolder(ReplicatedStorage, "Assets")
	local characters = ensureFolder(assets, "Characters")
	local costFolder = ensureFolder(characters, "Cost" .. tostring(entry.cost))
	local idFolder   = ensureFolder(costFolder, entry.id)
	return idFolder
end

--------------------------------------------------------------------------
-- Renaming
-- If the destination folder is empty, the model takes the canonical id.
-- Otherwise it gets a numeric suffix so siblings don't collide.
--------------------------------------------------------------------------
local function canonicalNameFor(entry, dest)
	local base = entry.id
	if not dest:FindFirstChild(base) then return base end
	local i = 2
	while dest:FindFirstChild(base .. "_" .. i) do i += 1 end
	return base .. "_" .. i
end

--------------------------------------------------------------------------
-- Main
--------------------------------------------------------------------------
local function gatherSources(sel)
	if #sel == 1 and sel[1]:IsA("Folder") then
		return sel[1]:GetChildren()
	end
	return sel
end

local function organize()
	local sel = Selection:Get()
	if #sel == 0 then
		warn("[Organize] Select the source folder (or the models) in Explorer first.")
		return
	end

	local sources = gatherSources(sel)
	if #sources == 0 then
		warn("[Organize] Nothing to organize.")
		return
	end

	ChangeHistory:SetWaypoint("Organize Characters — before")

	local moved, skipped = 0, {}
	local perCost = {}

	for _, inst in ipairs(sources) do
		local entry = matchChampion(inst.Name)
		if entry then
			local dest    = destFor(entry)
			local oldName = inst.Name
			local newName = canonicalNameFor(entry, dest)
			inst.Name   = newName
			inst.Parent = dest
			moved += 1
			perCost[entry.cost] = (perCost[entry.cost] or 0) + 1
			print(string.format("[Organize] %-32s → Cost%d/%s/%s",
				oldName, entry.cost, entry.id, newName))
		else
			table.insert(skipped, inst.Name)
		end
	end

	ChangeHistory:SetWaypoint("Organize Characters — after")

	print(string.rep("─", 60))
	local summary = {}
	for cost = 1, 5 do
		if perCost[cost] then
			table.insert(summary, string.format("Cost%d: %d", cost, perCost[cost]))
		end
	end
	print(string.format("[Organize] Moved %d total  (%s)", moved, table.concat(summary, ", ")))

	if #skipped > 0 then
		warn(string.format("[Organize] %d unmatched — rename these to match a champion id/alias and re-run:", #skipped))
		for _, name in ipairs(skipped) do
			warn("    • " .. name)
		end
	end
end

--------------------------------------------------------------------------
-- List roster
--------------------------------------------------------------------------
local function listIds()
	print(string.rep("─", 60))
	print("Champion roster (" .. #ROSTER .. " entries) — cost  id : Display Name")
	print(string.rep("─", 60))
	local sorted = table.clone(ROSTER)
	table.sort(sorted, function(a, b)
		if a.cost ~= b.cost then return a.cost < b.cost end
		return a.id < b.id
	end)
	for _, e in ipairs(sorted) do
		print(string.format("  [%d]  %-14s  %s", e.cost, e.id, e.name))
	end
end

btnOrg.Click:Connect(organize)
btnList.Click:Connect(listIds)
