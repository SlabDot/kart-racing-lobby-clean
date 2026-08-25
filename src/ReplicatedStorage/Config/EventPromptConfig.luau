--!strict
--@title: EventPromptConfig
--[[@description:
	Pacing for Roblox's RSVP prompt. The events themselves are created on the Creator Hub and read at
	runtime, so nothing here names one. See docs/event-prompts.md.
]]

local EventPromptConfig = {}

EventPromptConfig.Remote = "EventPromptAsked"
EventPromptConfig.ProfileField = "EventPrompts"

EventPromptConfig.Enabled = true
EventPromptConfig.PromptOnTouch = true

-- Earliest an ask may land in a session. Never on arrival: a player still reading the lobby is not
-- deciding about an event next week.
EventPromptConfig.MinSessionSeconds = 120

-- THE PACE IS IN RACES, not in hours, so it reads the same to a player who rejoins as to one who
-- stayed: the first ask is the end of the tutorial (which is itself a race), then every RacesBetween
-- finished races, then never again after MaxAsksPerEvent refusals.
EventPromptConfig.RacesBetween = 2
EventPromptConfig.MaxAsksPerEvent = 4

-- Delays measured from being back in the lobby, so the ask never lands on the win screen.
EventPromptConfig.AfterRaceDelay = 5
EventPromptConfig.AfterTutorialDelay = 4

-- The two doors that are not a race: a long stint in the training area, taken when they come back to
-- the lobby, and standing idle in the lobby itself. Both skip the race gap -- there is no race to
-- count -- so only the per-event and per-session ceilings hold them.
EventPromptConfig.TrainingSeconds = 5 * 60
EventPromptConfig.IdleSeconds = 4 * 60

-- Backstop for a marathon session, where the race pace alone would allow more.
EventPromptConfig.MaxPerSession = 2

EventPromptConfig.CacheSeconds = 600
EventPromptConfig.MaxRecords = 20

export type Record = { n: number, races: number, at: number }

-- `races` is the player's lifetime race count. `ignoreGap` is for the doors that are not a race
-- (training, idle). A record with no race stamp is treated as due rather than as blocked; the ask
-- count is the honest half.
function EventPromptConfig.canAsk(record: any, races: number, ignoreGap: boolean?): boolean
	if type(record) ~= "table" then
		return true
	end
	if (tonumber(record.n) or 0) >= EventPromptConfig.MaxAsksPerEvent then
		return false
	end
	local since = tonumber(record.races)
	return ignoreGap == true or since == nil or races - since >= EventPromptConfig.RacesBetween
end

return EventPromptConfig
