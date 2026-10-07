--!strict
--@title: AdminVoltPlaces
--[[@description:
	WHERE the panel's Volt drops land. One selection shared by the Volts page (which cycles it) and
	the Global page (whose one switch arms it everywhere), so both surfaces always name the same
	place -- the global drop used to be hardcoded to "all" and there was no way to aim it.

	Client-side and per-session: the server re-resolves the place key it is sent.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local VoltDropConfig = require(ReplicatedStorage.Config.VoltDropConfig)

local AdminVoltPlaces = {}

type Option = { key: string, label: string }

local options: { Option } = VoltDropConfig.pickerPlaces()
local index = 1
-- Keyed by page, not appended: a page rebuilt (the panel is built per character) must replace its
-- listener rather than stack another copy onto a module that outlives it.
local listeners: { [string]: () -> () } = {}

function AdminVoltPlaces.current(): Option
	return options[index] or { key = "all", label = "Everywhere" }
end

function AdminVoltPlaces.count(): number
	return #options
end

function AdminVoltPlaces.step(by: number): Option
	if #options > 0 then
		index = (index - 1 + by) % #options + 1
	end
	for _, listener in listeners do
		listener()
	end
	return AdminVoltPlaces.current()
end

-- Minutes a global event is armed for, cycled by the same kind of card. The Global page reads its
-- own Duration box first; this is what the Volts page presses.
local MINUTES = { 15, 30, 60, 120, 360, 720 }
local minuteIndex = 1

function AdminVoltPlaces.minutes(): number
	return MINUTES[minuteIndex] or VoltDropConfig.Event.DefaultMinutes
end

function AdminVoltPlaces.stepMinutes(): number
	minuteIndex = minuteIndex % #MINUTES + 1
	for _, listener in listeners do
		listener()
	end
	return AdminVoltPlaces.minutes()
end

function AdminVoltPlaces.onChange(key: string, listener: () -> ())
	listeners[key] = listener
end

return AdminVoltPlaces
