--!nonstrict
-- Symbol: unique, named, comparable-by-reference tokens.
-- Used as sentinel values, dictionary keys that can't collide with strings, and
-- type-discriminators in tagged unions.

local Symbol = {}
Symbol.__index = Symbol

function Symbol.new(name: string?)
	local self = setmetatable({}, Symbol)
	self._name = name or "Symbol"
	return self
end

function Symbol:__tostring()
	return "Symbol(" .. self._name .. ")"
end

return Symbol
