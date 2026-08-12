--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: LiveAttr
--[[@description:
	Cached reads of the workspace tuning/debug attributes the sim and render paths poll.

	A GetAttribute is an engine round-trip plus a string hash, and the sim path takes ~30 of them
	per tick per kart on values that only move when a developer types in Studio. Cached off each
	attribute's own changed signal, so a live edit still lands on the next frame.
]]

local LiveAttr = {}

-- The RAW attribute is what's cached, never a defaulted value: the same attr is read with a
-- different per-kart fallback all over the sim (readSuspNum passes stats.*), and caching the
-- resolved number would hand the first caller's default to every kart after it.
local ABSENT = newproxy(false)
local cached: { [string]: any } = {}

local function raw(attr: string): any
	local hit = cached[attr]
	if hit ~= nil then
		return if hit == ABSENT then nil else hit
	end
	local function refresh()
		local v = workspace:GetAttribute(attr)
		cached[attr] = if v == nil then ABSENT else v
	end
	refresh()
	workspace:GetAttributeChangedSignal(attr):Connect(refresh)
	local v = cached[attr]
	return if v == ABSENT then nil else v
end

function LiveAttr.num(attr: string, default: number): number
	local v = raw(attr)
	return if typeof(v) == "number" then v else default
end

-- `default` is what an UNSET attribute means. The Kart_DownhillStick-style gates read as "not
-- explicitly false", which is this with default = true.
function LiveAttr.bool(attr: string, default: boolean): boolean
	local v = raw(attr)
	return if typeof(v) == "boolean" then v else default
end

return LiveAttr
