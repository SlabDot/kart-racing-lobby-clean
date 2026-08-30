--!strict
--@title: DiscoPartyConfig
--[[@description:
	The Disco Party event: for N minutes every player on every server is handed Dance Party, the
	ability sits on the shop shelf whether or not the clock rolled it there, and a disco ball rises
	out of the lobby hole with the music. Shared by DiscoPartyService (who arms it) and
	DiscoPartyController (who draws it), so neither can drift from the other's idea of the attributes.
]]

local DiscoPartyConfig = {
	Ability = "DiscoFever", -- "Dance Party"; the thing everyone is given and the ball/music come from

	Topic = "DiscoParty", -- Broadcast: arm and call off, on every live server
	Store = "DiscoParty_v1", -- read ONCE at boot so a server starting mid-event catches up
	Key = "live",

	-- On Workspace, so a client reads the running event with no remote and no join handshake -- the
	-- same channel VoltDropConfig.Event and AdminForceLoadout use.
	Attr = "DiscoParty", -- who armed it, or nil
	EndsAttr = "DiscoPartyEnds", -- os.time() the party is over
	-- os.time() it was armed. Only the ARRIVAL needs it: a client that streams the lobby back in an
	-- hour into the party must find the ball already hanging, not lower it in again.
	StartAttr = "DiscoPartyBegan",

	DefaultMinutes = 10,
	MaxMinutes = 120,

	-- The ball is found by TAG, never by name: it hangs over whatever part in the lobby is tagged,
	-- so moving the hole is a Studio edit and not a code change (docs/lobby-props.md, same contract).
	-- Untagged is the honest empty case -- the party still runs, it just has no ball.
	AnchorTag = "DiscoBall",

	-- Where the ball SETTLES, in studs above the anchor's top -- NEGATIVE hangs it below, which is what
	-- brings it down off the ceiling and into the room. It is not where the ball starts: EntryStuds is
	-- measured back from here. This is the only number to touch to raise or drop the ball.
	RestStuds = -3,
	-- THE ARRIVAL. The ball is lowered in from EntryStuds above its resting height, and for the first
	-- part of that trip it is only a ball: no emitters, no music, no lights. LiveAt is the fraction of
	-- the descent it is down far enough for the party to start -- one thing appearing, and only then
	-- turning on, instead of a lobby that is suddenly loud.
	EntryStuds = 34,
	EntryTime = 4.5,
	LiveAt = 0.55,

	-- The lights are the lobby's half of the party: a ring of point lights under the ball, each a step
	-- further round the colour wheel, all sweeping together and pulsing on the beat. Ring, not the whole
	-- lobby: past a couple of ball-widths this is someone standing in a room with a strobe in it.
	LightCount = 6,
	LightRing = 16, -- studs out from the anchor
	-- Studs below the RESTING ball, so the ring washes down. Kept small now the ball hangs low: a ring
	-- pushed further down than the ball came is a ring of lights inside the floor, lighting nothing.
	LightDrop = 2,
	LightRange = 42,
	LightBrightness = 3.2,
	CycleTime = 9, -- seconds for a light to travel the whole colour wheel
	-- The ring is LIT for the whole party; the beat is a slow breath over the top of that, never a
	-- strobe. PulseDepth is how far the brightness dips at the bottom of one -- past ~0.3 it reads as
	-- flickering, and a lobby people stand in for whole sessions is the wrong room for that.
	BeatTime = 2.2,
	PulseDepth = 0.12,
	-- Half the ring on a phone. The colour sweep is what reads; the count is what costs.
	PerfLights = 3,

	-- The lobby DANCES: a standing player plays one of these and swaps to another every so often
	-- (DiscoDanceController). Only ever the LOCAL character -- Roblox replicates a client's own
	-- Animator, so animating the other characters here would double what their owner already sent.
	DanceAnims = {
		507771019, 507771955, 507772104,
		507776043, 507776720, 507776879,
		507777268, 507777451, 507777623,
	},
	DanceSwitch = { 9, 17 }, -- seconds one clip holds before the next is picked
	DanceFade = 0.35,

	-- What the lobby badge says when you hover it. Written from here rather than left on the authored
	-- label: the two facts ARE the event -- the ability grant and the shelf pin, both armed above --
	-- and a blurb authored in Studio drifts the first time either changes.
	Title = "DISCO PARTY",
	Blurb = "Everyone gets Dance Party while it runs, and it stays in the ability shop.",

	-- Past this the ball is out of sight and the music is someone else's problem; the whole rig is
	-- torn down and rebuilt on approach rather than spun for a lobby nobody is standing in.
	RenderRange = 260,
}

return DiscoPartyConfig
