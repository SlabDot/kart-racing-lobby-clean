--!strict
--@title: CosmeticNew
--[[@description:
	What counts as a NEW cosmetic, shared by the client badge and the server that persists it.

	"New" is DERIVED — owned minus seen — never a flag the grant paths set. There are a dozen ways a
	cosmetic arrives (buy, crate, gift inbox, redeem code, admin grant, innate unlock) and any one of
	them forgetting to raise a flag is a badge that silently never appears. Nothing has to know about
	this module to feed it; it only has to put the id in the owned list, which it already does.

	An entry is "<OwnedListKey>:<id>". The key is part of it because ids are only unique within their
	own list — a kart skin and an ability skin could share a name. `<id>` is whatever the owned list
	holds, so a kart-scoped paint ("Kart3:neon") is its own entry, distinct from the global unlock.
]]

local CosmeticNew = {}

-- The profile lists a garage tile can be built from. Order is display order in nothing; it is only a
-- set. A new cosmetic TYPE gets badged by adding its list here and nowhere else.
CosmeticNew.KEYS = {
	"OwnedKarts",
	"OwnedKartSkins",
	"OwnedKartModelSkins",
	"OwnedAbilities",
	"OwnedAbilitySkins",
} :: { string }

-- Where the seen set lives on the profile, named once so a rename can't half-land.
CosmeticNew.SEEN_KEY = "SeenCosmetics"
CosmeticNew.SEEDED_KEY = "CosmeticsSeeded"
CosmeticNew.REMOTE = "CosmeticSeen"

-- Cap on one mark-read call, so a spoofed client can't hand the server an unbounded list to union.
CosmeticNew.MAX_PER_CALL = 64

-- OwnedAbilitySkins still holds legacy "<abilityId>:<skinId>" rows alongside bare ids (see the `:id$`
-- match in GarageData.ownsAbilitySkin), and those skins are owned globally — so a prefixed row has to
-- collapse to the same entry or the item could never be matched, and would wear a dot that clicking it
-- never cleared.
--
-- OwnedKartSkins is deliberately NOT in here: a paint's "<kartId>:<skinId>" row is that kart alone, so
-- collapsing it made a spray bought on one kart read as unread on every kart in the garage.
local LEGACY_PREFIXED: { [string]: boolean } = {
	OwnedAbilitySkins = true,
}

function CosmeticNew.canonicalId(key: string, raw: string): string
	if not LEGACY_PREFIXED[key] then
		return raw
	end
	local tail = string.match(raw, "[^:]+$")
	return tail or raw
end

function CosmeticNew.entry(key: string, id: string): string
	return key .. ":" .. CosmeticNew.canonicalId(key, id)
end

local keySet: { [string]: boolean } = {}
for _, k in CosmeticNew.KEYS do
	keySet[k] = true
end

-- Is this a well-formed entry naming a list we actually badge? The server's only validation of what a
-- client sends — an entry that passes is inert either way (it can only ever hide a badge), but an
-- unbounded key would let a client write junk into the profile.
function CosmeticNew.isEntry(value: any): boolean
	if type(value) ~= "string" or #value > 128 then
		return false
	end
	local key, id = string.match(value, "^([^:]+):(.+)$")
	return key ~= nil and keySet[key] == true and id ~= nil
end

-- Every entry the player owns right now, as a set. The seed pass and the client's "is this new?" both
-- read ownership exactly this way, so neither can disagree about what an owned id is called.
function CosmeticNew.ownedEntries(read: (string) -> any): { [string]: boolean }
	local out: { [string]: boolean } = {}
	for _, key in CosmeticNew.KEYS do
		local list = read(key)
		if type(list) == "table" then
			for _, id in list do
				if type(id) == "string" then
					out[CosmeticNew.entry(key, id)] = true
				end
			end
		end
	end
	return out
end

return CosmeticNew
