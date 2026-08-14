--!strict
--@title: RoleConfig
--[[@description:
	Staff role registry — one row per rank (Tester … Owner) holding its label, order, icon and
	colours. Roles are cosmetic: they paint the overhead plate and the chat tag. RoleService decides
	who holds which and replicates it as the player `Role` attribute.

	Staff is the permanent list (userId → role id); anything handed out at runtime by the tag
	manager lives on the profile and only applies while it outranks the row here.
]]

local RoleConfig = {}

export type Role = {
	order: number,
	label: string,
	short: string,
	icon: string,
	color: Color3, -- accent: stroke, glow, chat bracket
	color2: Color3, -- second gradient stop
	ink: Color3, -- text sitting on the filled chip
	shine: boolean?, -- animate the gradient sweep
}

RoleConfig.Roles = {
	-- The one role that is BOUGHT rather than granted: it comes with the VIP pass (or the VIP Bundle
	-- that replaces it) and RoleService reads ownership directly, so nothing has to remember to hand it
	-- out or take it back. Ordered below every staff rank on purpose -- effective role is the highest
	-- of them, so a Tester who buys VIP still reads TESTER rather than being demoted by a purchase.
	VIP = {
		order = 1,
		label = "VIP",
		short = "VIP",
		icon = "👑",
		color = Color3.fromRGB(253, 224, 71),
		color2 = Color3.fromRGB(245, 158, 11),
		ink = Color3.fromRGB(38, 24, 4),
		shine = true,
	},
	Tester = {
		order = 2,
		label = "Tester",
		short = "TESTER",
		icon = "🧪",
		color = Color3.fromRGB(74, 222, 128),
		color2 = Color3.fromRGB(45, 212, 191),
		ink = Color3.fromRGB(10, 26, 18),
	},
	Manager = {
		order = 3,
		label = "Manager",
		short = "MANAGER",
		icon = "📋",
		color = Color3.fromRGB(251, 191, 36),
		color2 = Color3.fromRGB(249, 115, 22),
		ink = Color3.fromRGB(32, 18, 4),
	},
	Developer = {
		order = 4,
		label = "Developer",
		short = "DEV",
		icon = "💻",
		color = Color3.fromRGB(56, 189, 248),
		color2 = Color3.fromRGB(59, 130, 246),
		ink = Color3.fromRGB(6, 20, 34),
	},
	LeadDeveloper = {
		order = 5,
		label = "Lead Developer",
		short = "LEAD DEV",
		icon = "🛠️",
		color = Color3.fromRGB(192, 132, 252),
		color2 = Color3.fromRGB(236, 72, 153),
		ink = Color3.fromRGB(26, 8, 34),
		shine = true,
	},
	Owner = {
		order = 6,
		label = "Owner",
		short = "OWNER",
		icon = "👑",
		color = Color3.fromRGB(253, 224, 71),
		color2 = Color3.fromRGB(244, 63, 94),
		ink = Color3.fromRGB(38, 14, 6),
		shine = true,
	},
} :: { [string]: Role }

-- ┌─ WHO IS WHO ────────────────────────────────────────────────────────────────────────────────┐
-- │ Add a line: [UserId] = "RoleId", -- name          Role ids: the keys of RoleConfig.Roles     │
-- │ above (Tester / Manager / Developer / LeadDeveloper / Owner). Nothing else to edit.          │
-- └─────────────────────────────────────────────────────────────────────────────────────────────┘
-- Permanent staff. Runtime grants (tag manager, /tag) never remove someone from here.
RoleConfig.Staff = {
	[4859807019] = "Owner", -- Armin
	[240209010] = "Owner", -- denis
	[5662903226] = "Owner", -- sunder
	[158174020] = "Developer", -- Catalinz9
	[593445707] = "Manager", -- Ghosti
	[7425117907] = "Developer", -- Slabz91
} :: { [number]: string }

-- Extra spellings the chat command / tag manager accept.
local ALIASES: { [string]: string } = {
	dev = "Developer",
	developer = "Developer",
	lead = "LeadDeveloper",
	leaddev = "LeadDeveloper",
	leaddeveloper = "LeadDeveloper",
	manager = "Manager",
	mod = "Manager",
	test = "Tester",
	tester = "Tester",
	owner = "Owner",
}

function RoleConfig.get(roleId: string?): Role?
	return if roleId then RoleConfig.Roles[roleId] else nil
end

function RoleConfig.rank(roleId: string?): number
	local role = RoleConfig.get(roleId)
	return if role then role.order else 0
end

-- Ascending by order — the tag manager's pill row and any roster listing.
function RoleConfig.ordered(): { string }
	local ids: { string } = {}
	for id in RoleConfig.Roles do
		table.insert(ids, id)
	end
	table.sort(ids, function(a, b)
		return RoleConfig.Roles[a].order < RoleConfig.Roles[b].order
	end)
	return ids
end

function RoleConfig.resolve(input: string?): string?
	if not input then return nil end
	local key = string.lower(string.gsub(input, "[%s_%-]", ""))
	if RoleConfig.Roles[input] then return input end
	if ALIASES[key] then return ALIASES[key] end
	for id, role in RoleConfig.Roles do
		if string.lower(id) == key or string.lower(string.gsub(role.label, "%s", "")) == key then
			return id
		end
	end
	return nil
end

function RoleConfig.staffRole(userId: number): string?
	return RoleConfig.Staff[userId]
end

-- Assigning is admin-gated already; this stops an admin from minting a rank above their own.
-- `assignerRole` nil means "no rank at all" — Studio / the allowlist still passes via `bypass`.
function RoleConfig.canAssign(assignerRole: string?, roleId: string?, bypass: boolean?): boolean
	if roleId ~= nil and RoleConfig.get(roleId) == nil then return false end
	if bypass then return true end
	return RoleConfig.rank(assignerRole) > RoleConfig.rank(roleId)
end

function RoleConfig.gradient(role: Role): ColorSequence
	return ColorSequence.new({
		ColorSequenceKeypoint.new(0, role.color),
		ColorSequenceKeypoint.new(0.5, role.color:Lerp(role.color2, 0.5):Lerp(Color3.new(1, 1, 1), 0.18)),
		ColorSequenceKeypoint.new(1, role.color2),
	})
end

local function hex(color: Color3): string
	return string.format("#%02X%02X%02X",
		math.round(color.R * 255), math.round(color.G * 255), math.round(color.B * 255))
end

-- Chat-window prefix markup. The bracket wears the accent; the chip text stays white so the icon
-- and the rank read at a glance against the dark chat.
function RoleConfig.chatPrefix(roleId: string?): string?
	local role = RoleConfig.get(roleId)
	if not role then return nil end
	return string.format(
		'<font color="%s"><b>[</b></font><font color="%s"><b>%s %s</b></font><font color="%s"><b>]</b></font>',
		hex(role.color2), hex(role.color), role.icon, role.short, hex(role.color2)
	)
end

RoleConfig.hex = hex

return RoleConfig
