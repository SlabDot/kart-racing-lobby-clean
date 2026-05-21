--!nonstrict
-- Infra/FeatureFlag: deterministic kill-switches + A/B by stable UserId hash.
-- No network — flags are statically declared. Override at runtime if needed.
--
-- FeatureFlag.declare("new_shop_ui", { default = false, rolloutPct = 25 })
-- FeatureFlag.declare("hard_mode",   { default = false, allowList = {12345678} })
-- FeatureFlag.enabled("new_shop_ui", player) -> bool

local FeatureFlag = {}
local flags = {}

local function hash(userId, salt)
	-- FNV-1a-ish over the bytes of (userId .. salt). Stable, no math.random.
	local h = 2166136261
	local s = tostring(userId) .. ":" .. salt
	for i = 1, #s do
		h = bit32.bxor(h, string.byte(s, i))
		h = (h * 16777619) % 4294967296
	end
	return h
end

function FeatureFlag.declare(name: string, def)
	flags[name] = {
		default    = def.default or false,
		rolloutPct = def.rolloutPct,             -- 0..100; nil = no rollout gate
		allowList  = def.allowList or {},
		blockList  = def.blockList or {},
		override   = def.override,               -- nil | true | false
	}
end

function FeatureFlag.set(name, override)
	if flags[name] then flags[name].override = override end
end

function FeatureFlag.enabled(name: string, player: Player?): boolean
	local f = flags[name]
	if not f then return false end
	if f.override ~= nil then return f.override end
	if not player then return f.default end
	for _, id in ipairs(f.blockList) do if id == player.UserId then return false end end
	for _, id in ipairs(f.allowList) do if id == player.UserId then return true end end
	if f.rolloutPct then
		local bucket = hash(player.UserId, name) % 100
		return bucket < f.rolloutPct
	end
	return f.default
end

return FeatureFlag
