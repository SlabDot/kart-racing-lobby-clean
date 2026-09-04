--!strict
--@title: CodeConfig
--[[@description:
	Redeemable codes: shape, the built-in set, and where the LIVE set is read from at runtime.

	A code hands over a ShopConfig.Grant -- the same vocabulary products, gamepasses and crate drops
	use -- so a code can pay Volts, items, paints, karts, abilities or skins with no new plumbing.

	TWO SOURCES, live wins:
	  1. The built-ins below. They ship with the place, so codes work with no setup at all.
	  2. An EXPERIENCE CONFIG (ConfigService), read under ConfigKey. This is the one you edit WITHOUT
	     shipping an update -- Creator Hub, Studio's File -> Open Configs widget, or the Open Cloud
	     Configs API -- and it takes effect in running servers with no restart. A live entry REPLACES
	     a built-in of the same name, which is also how a shipped code gets retired.

	The config value is a JSON object. Roblox does not document whether it comes back as a table or as
	a JSON string, so CodeService accepts either.

		{
		  "OVERTAKE": { "volts": 150, "note": "launch" },
		  "SPRAY":    { "paints": ["Crimson"], "expires": "2026-12-31", "maxUses": 500 },
		  "TRYIT":    { "rentals": [{ "rarity": "Epic", "minutes": 30 }] }
		}

	Codes are matched CASE-INSENSITIVELY and trimmed, so "  overtake " redeems OVERTAKE.

	HOW TO ADD ONE: docs/codes.md. Short version -- Studio File > Open Configs, key `codes`, add a line
	to the JSON object, Publish. One key holds every code; there is no key per code.
]]

local ShopConfig = require(script.Parent.ShopConfig)

local CodeConfig = {}

-- A code's payload. `grant` fields are inlined (a JSON author should not have to nest), plus:
--   expires  "YYYY-MM-DD" UTC, inclusive -- the last day it works. Absent = never expires.
--   maxUses  total redemptions across ALL players. Absent or 0 = unlimited.
--   note     free text for whoever is reading the table later; never shown to players.
export type Code = ShopConfig.Grant & {
	expires: string?,
	maxUses: number?,
	note: string?,
}

CodeConfig.ConfigKey = "codes" -- ConfigService key holding the JSON object above

-- FALSE UNTIL THE KEY EXISTS. Reading a config key that was never created is not an error the game
-- can catch -- the engine itself logs "ConfigService: Config value not found for key codes" on every
-- read, which pcall does nothing about. So the live source is opt-in: create `codes` on Creator Hub
-- (docs/codes.md), then flip this. The built-ins below work either way.
CodeConfig.UseLiveConfig = false

-- The global `maxUses` tally cannot live in a config: configs are READ-ONLY from a running server, and
-- this is a counter the game itself has to increment. A DataStore is the right home for it.
CodeConfig.UsesStore = "CodeUses"
CodeConfig.UsesKey = "counts" -- { [CODE] = totalRedemptions }

CodeConfig.Remote = "RedeemCode" -- RemoteFunction the shop's Codes section invokes

CodeConfig.MaxLength = 32 -- longer input is rejected before it costs anything to look up
CodeConfig.RateSeconds = 2 -- per player, between attempts

-- BUILT-INS. Deliberately modest: a race pays 5-10 Volts under the current Rewards table, so 150 is
-- already worth ~20 races. These are a nudge, not a shortcut past the economy -- nothing here grants a
-- kart, an ability or anything that changes how you race. The one cosmetic is the cheapest paint.
CodeConfig.BuiltIn = {
	OVERTAKE = { volts = 150, note = "launch code" },
	WELCOME = { volts = 100, note = "new player" },
	VOLTRUSH = { volts = 75, note = "volt day" },
	DRIFTKING = { volts = 50, note = "social" },
	THANKYOU = { volts = 100, note = "thanks for playing" },
	NITRO = { volts = 125, note = "social" },
	PITSTOP = { volts = 80, note = "social" },
	GRIDSTART = { volts = 70, note = "new player" },
	LAPONE = { volts = 60, note = "new player" },
	SUNNYDAY = { volts = 90, note = "seasonal filler" },
	-- Items rather than raw Volts so not every code reads the same in the toast. A volt_cache is 50
	-- Volts on use and scrap is 10, so these sit inside the same band as the currency codes above.
	RACEDAY = { volts = 60, items = { volt_cache = 1 }, note = "event" },
	TOOLBOX = { items = { scrap = 5 }, note = "material drop" },
	-- A spray rather than currency, so there is one code that leaves something you can see.
	FRESHPAINT = { paints = { "Crimson" }, note = "cosmetic" },
	CITRUSBURST = { paints = { "Citrus" }, note = "cosmetic" },
	-- The most generous built-in: one Basic wheel, i.e. one random spray. Capped rather than open so a
	-- code that leaks off-platform cannot hand the whole spray catalogue out for free.
	FREESPIN = { items = { crate_basic = 1 }, maxUses = 25000, note = "one basic wheel" },
} :: { [string]: Code }

-- Uppercased + trimmed. Returns "" for anything that is not a usable code string, so callers get one
-- shape to test rather than a nil/empty/whitespace triad.
function CodeConfig.normalise(input: any): string
	if type(input) ~= "string" then
		return ""
	end
	local trimmed = string.match(input, "^%s*(.-)%s*$") or ""
	if #trimmed == 0 or #trimmed > CodeConfig.MaxLength then
		return ""
	end
	return string.upper(trimmed)
end

-- True while `code` is still redeemable TODAY. Dates are compared as UTC "YYYY-MM-DD" strings rather
-- than parsed into timestamps: the format sorts correctly as text, and there is no timezone or
-- daylight-saving edge to get wrong.
function CodeConfig.isLive(code: Code): boolean
	local expires = code.expires
	if type(expires) ~= "string" or expires == "" then
		return true
	end
	return os.date("!%Y-%m-%d") <= expires
end

return CodeConfig
