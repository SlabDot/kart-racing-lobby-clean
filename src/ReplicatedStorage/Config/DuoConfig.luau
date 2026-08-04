--!strict
--@title: DuoConfig
--[[@description:
	Duo Gunner (/duo): a race where every team is a pair — one drives, the other rides the back seat
	with the RPG (GunnerService). Shared by DuoService (forming), DuoMode (per-match roles) and the
	client role picker, so remote names and the pick window can't drift apart.
]]

local DuoConfig = {
	ModeId = "duo",
	TeamSize = 2,
	DefaultTeams = 2,
	MaxTeams = 4,

	Driver = "Driver",
	Shooter = "Shooter",

	RoleAttr = "DuoRole", -- "Driver" | "Shooter" on the Player, replicated for the client
	PartnerAttr = "DuoPartnerId",

	OpenRemote = "DuoRoleOpen", -- S->C: { duration, partnerName, taken }
	PickRemote = "DuoRolePick", -- C->S: "Driver" | "Shooter"
	StateRemote = "DuoRoleState", -- S->C: { role, partnerName, selectionTime }

	-- The role pick runs INSIDE the Selection phase, ahead of the ability picker: the grid can't be
	-- built until we know who drives, and the shooter never sees the picker at all.
	RoleTime = 12,

	-- Opponents when the lobby can't fill a second pair. A duo match with one team in it is a solo
	-- lap around an empty track, which is exactly the case you hit while testing.
	FillBots = 2,

	-- The gunner is re-seated on this tick while the race runs. A driver respawn hands back a brand
	-- new kart and GunnerService drops the ride with the old one, so the seat has to be re-taken.
	RemountInterval = 1,
}

return DuoConfig
