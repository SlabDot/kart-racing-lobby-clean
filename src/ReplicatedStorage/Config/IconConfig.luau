--!strict
--@title: IconConfig
--[[@description:
	Uploaded UI art that isn't owned by any one product: the currency mark, and the glyphs shared by
	panels. Item / kart / skin icons stay on their own config rows — this is only for art that would
	otherwise be pasted as a raw id in two places and drift.
]]

local IconConfig = {}

IconConfig.LIGHTNING = "rbxassetid://137193378703612"
IconConfig.TROPHY = "rbxassetid://97432506055931"
IconConfig.GIFT = "rbxassetid://132570460183604"
IconConfig.HOURGLASS = "rbxassetid://133775724317614"
IconConfig.PREMIUM = "rbxassetid://105781535053055"

-- Volts. Named for the CURRENCY, not the art, so a re-skin is one line here rather than a hunt for
-- every place a bolt happens to be drawn. NOT the LIGHTNING glyph above: this is the bolt the stock
-- shop's price cards were authored with, and painting the other one over them was the drift.
IconConfig.VOLTS = "rbxassetid://117315004368121"

-- STAT MARKS — the garage's per-kart / per-ability stat sheet (ItemStatsConfig) and anything else that
-- has to name the same measurement. Named for the STAT, not the drawing, for the same reason VOLTS is:
-- a re-skin is one line here. All ten verified AssetTypeId 1 (Image) at upload, not Decal — a Decal id
-- renders blank in an ImageLabel and there is no error to find it by.
IconConfig.SPEED = "rbxassetid://105584183267372"
IconConfig.RACES = "rbxassetid://96541434047707"
IconConfig.PODIUM = "rbxassetid://127639936372244"
IconConfig.LEVEL = "rbxassetid://127040497766209"
IconConfig.DRIFT = "rbxassetid://77874890531103"
IconConfig.DISTANCE = "rbxassetid://85864623661058"
IconConfig.BUMP = "rbxassetid://120597958764098"
IconConfig.AIR_TIME = "rbxassetid://131273732398326"
-- Serves BOTH rate rows: a win rate and a hit rate are the same idea drawn once (see ItemStatsConfig).
IconConfig.RATE = "rbxassetid://80571295734408"
IconConfig.LAPS = "rbxassetid://84975258690904"
-- Borrowed from the Guardian shield skin's icon (AbilitySkinConfig.Shield) — a shield is already the
-- drawing "hits taken" wants, and it is the one stat mark we own art for without an upload.
IconConfig.SHIELD = "rbxassetid://114116425446203"

-- The glyph to fall back to when a slot can only render text (IconBadge.apply's third argument).
IconConfig.VOLTS_GLYPH = "⚡"

return IconConfig
