--!strict
--@title: Minigame
--[[@description:
	The contract every minigame implements + a small registry — the foundation for "add more game
	modes easily". A minigame is a SELF-CONTAINED mode (the kart race today; future modes later)
	that the MinigameManager runs on a set of players in an arena, using the shared Systems
	(Kart, Collision, …). It knows its OWN rules — never the lobby, economy, data, or UI (those
	are the Game layer and depend on minigames, not the other way round).

	Register a mode once (any server module), and the manager can run it:

		local Minigame = require(ReplicatedStorage.Scripts.Framework.Minigame)
		Minigame.register({
			id = "KartRace",
			minPlayers = 1, maxPlayers = 12,
			run = function(ctx) ... return results end,
		})

	`run(ctx)` owns the whole match lifecycle (spawn → play → results) and returns the results.
	It must use ctx.send (scoped to this match's players) — never FireAllClients — so several
	minigames can run concurrently in one server (instancing / layers).
]]

local Minigame = {}

-- What a running minigame is handed. `systems` is the injected shared systems table (Kart,
-- Collision, …) so a mode never `require`s them by hard path — keeps modes portable/testable.
export type Context = {
	id: string, -- unique layer id for this running match (drives instancing visuals/collision)
	players: { Player },
	arena: any, -- arena/map handle: spawns, lap line, bounds, fall-rescue (Systems-agnostic)
	send: (remoteName: string, payload: any) -> (), -- scoped network to THIS match's recipients
	systems: { [string]: any }, -- injected shared systems (e.g. systems.Kart, systems.Collision)
	config: { [string]: any }?, -- per-launch options (mode/teamSize/etc. from matchmaking)
}

export type ResultEntry = {
	userId: number,
	name: string,
	placement: number, -- 1-based final standing
	won: boolean,
	[string]: any, -- mode-specific extras (laps, score, coins…)
}

export type Definition = {
	id: string,
	minPlayers: number,
	maxPlayers: number,
	-- The full match lifecycle. Owns spawn → countdown → play → results → teardown, all scoped
	-- to ctx.players via ctx.send. Returns the ranked results for the Game layer to pay out.
	run: (ctx: Context) -> { ResultEntry },
}

local registry: { [string]: Definition } = {}

function Minigame.register(def: Definition)
	if registry[def.id] then
		warn(`[Minigame] '{def.id}' re-registered (replacing previous)`)
	end
	registry[def.id] = def
end

function Minigame.get(id: string): Definition?
	return registry[id]
end

function Minigame.all(): { [string]: Definition }
	return registry
end

return Minigame
