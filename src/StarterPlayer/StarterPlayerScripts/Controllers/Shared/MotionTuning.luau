--!strict
--@title: MotionTuning
--[[@description:
	Staff bisect for lobby frame rate (Settings > Karts). Three LADDERS rather than three switches:
	each rung switches off one more system than the rung above it, so the cost can be walked down a
	system at a time instead of guessed at in one blunt toggle.

	UI Motion     the gradient rails -> every spring and tween (UIAnim's reduced-motion path).
	Lobby Motion  the kart pedestals -> the spotlights -> the prize wheels -> the NPCs' heads.
	Lobby Karts   the showcase karts' trails -> their driving clips -> the karts themselves.

	Client-local, and every consumer restores what it owns when a rung is walked back, so a stage is
	somewhere you can sit and then leave. Nothing here is on by default: PerfMode is the shippable
	answer, this is how you find out what PerfMode should be dropping.
]]

local Players = game:GetService("Players")

local UIAnim = require(script.Parent.UIAnim)

local MotionTuning = {}

local player = Players.LocalPlayer

local UI_ATTR = "Setting_UiMotion"
local LOBBY_ATTR = "Setting_LobbyMotion"
local KARTS_ATTR = "Setting_LobbyKarts"

-- Rung 0 is "everything moves". A rung switches off its own system AND every system on a lower rung,
-- which is what makes walking the ladder a bisect rather than three unrelated readings.
local UI_RUNG: { [string]: number } = { all = 0, nogradient = 1, off = 2 }
local LOBBY_RUNG: { [string]: number } = { all = 0, nostands = 1, nolamps = 2, nowheels = 3, off = 4 }
local KART_RUNG: { [string]: number } = { all = 0, notrails = 1, still = 2, hidden = 3 }

local LOBBY_NEEDS: { [string]: number } = { stands = 1, lamps = 2, wheels = 3, npc = 4 }
local KART_NEEDS: { [string]: number } = { trails = 1, clips = 2, karts = 3 }

local uiRung, lobbyRung, kartRung = 0, 0, 0
local listeners: { () -> () } = {}

local function rungOf(attr: string, table_: { [string]: number }): number
	local v = player:GetAttribute(attr)
	return (type(v) == "string" and table_[v]) or 0
end

-- The UI rung is the only one pushed rather than pulled: UIAnim is a lifecycle-free helper every
-- screen already requires, and handing it a setting to watch would make it depend on this tab.
local function pushUi()
	UIAnim.setGradients(uiRung < UI_RUNG.nogradient)
	UIAnim.setReduced(uiRung >= UI_RUNG.off)
end

local function resolve()
	uiRung = rungOf(UI_ATTR, UI_RUNG)
	lobbyRung = rungOf(LOBBY_ATTR, LOBBY_RUNG)
	kartRung = rungOf(KARTS_ATTR, KART_RUNG)
end

local function refresh()
	local wasUi, wasLobby, wasKart = uiRung, lobbyRung, kartRung
	resolve()
	if wasUi ~= uiRung then
		pushUi()
	end
	if wasLobby == lobbyRung and wasKart == kartRung then
		return
	end
	for _, fn in listeners do
		task.spawn(fn)
	end
end

-- `system` is one of stands / lamps / wheels / npc.
function MotionTuning.lobbyStops(system: string): boolean
	local need = LOBBY_NEEDS[system]
	return need ~= nil and lobbyRung >= need
end

-- `what` is one of trails / clips / karts.
function MotionTuning.kartsStop(what: string): boolean
	local need = KART_NEEDS[what]
	return need ~= nil and kartRung >= need
end

function MotionTuning.onChanged(fn: () -> ())
	table.insert(listeners, fn)
end

-- Called by the settings panel's applyAll so the UI rung lands on a fresh join as well as on a change.
function MotionTuning.apply()
	resolve()
	pushUi()
end

resolve()
pushUi()
for _, attr in { UI_ATTR, LOBBY_ATTR, KARTS_ATTR } do
	player:GetAttributeChangedSignal(attr):Connect(refresh)
end

return MotionTuning
