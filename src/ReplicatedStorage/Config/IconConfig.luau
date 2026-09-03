--!strict
--@title: IconConfig
--[[@description:
	Uploaded UI art that isn't owned by any one product: the currency mark, and the glyphs shared by
	panels. Item / kart / skin icons stay on their own config rows — this is only for art that would
	otherwise be pasted as a raw id in two places and drift.
]]

local IconConfig = {}

IconConfig.LIGHTNING = "rbxassetid://137193378703612"
IconConfig.TROPHY = "rbxassetid://118492100264276"
IconConfig.GIFT = "rbxassetid://132570460183604"
IconConfig.HOURGLASS = "rbxassetid://133775724317614"
IconConfig.PREMIUM = "rbxassetid://105781535053055"
-- The one star. Wherever a slot was showing a star/sparkle EMOJI as its mark, it draws this instead.
IconConfig.STAR = "rbxassetid://71693857949848"
-- Marks a button whose press LEAVES for the shop, so a CTA reading "Shop" is a destination rather than
-- one more word on a plate that sells things.
IconConfig.SHOP = "rbxassetid://123848669136002"

-- SURFACE MARKS — the icon a toast wears when the news is ABOUT one of these places. Lifted off the
-- authored art that already stands for each (the hotbar buttons, the garage padlock, the toast
-- badges), so a notice and the button it sends you to are drawn the same. See Notice.ToastOpts.icon.
IconConfig.KART = "rbxassetid://131820692630514" -- the Garage hotbar mark; karts, skins, sprays, restocks
IconConfig.QUEST = "rbxassetid://78119679937664"
IconConfig.BACKPACK = "rbxassetid://90382881646258"
IconConfig.FLAG = "rbxassetid://110163931748146" -- a race: queue, match, results
IconConfig.CRATE = "rbxassetid://132449477716346" -- the wheel/pack art (ItemConfig.crate_basic)
IconConfig.GEAR = "rbxassetid://123740137636907" -- settings + admin
-- Abilities have no mark of their own, and the bolt is the closest thing the art owns. Same id as
-- LIGHTNING on purpose: named for the MEANING so an ability icon can be uploaded without a sweep.
IconConfig.ABILITY = "rbxassetid://137193378703612"

-- The tick and the padlock: "that worked" / "you can't". Toasts no longer draw a badge (Notice is one
-- text label), but both are still worn by panels, buttons and prompts, and the ~50 toast call sites
-- keep passing them against a template that may grow the slot back.
IconConfig.CHECK = "rbxassetid://94689538790836"
IconConfig.LOCK = "rbxassetid://90600435489947"
-- The crossed-out sign the ban vote stamps over an ability. Distinct from LOCK, which says "buy this
-- and it opens": a banned card is not for sale, it is out of THIS race for everyone.
IconConfig.DENY = "rbxassetid://70566721411778"

-- Volts. Named for the CURRENCY, not the art, so a re-skin is one line here rather than a hunt for
-- every place a bolt happens to be drawn. NOT the LIGHTNING glyph above: this is the bolt the stock
-- shop's price cards were authored with, and painting the other one over them was the drift.
IconConfig.VOLTS = "rbxassetid://100792133797855"

-- Robux, for price slots that draw their mark as an ImageLabel rather than riding the inline glyph
-- (Money.ROBUX_GLYPH, which is still the fallback wherever there is no image slot). Roblox's OWN
-- texture, shipped with the client -- not an upload -- so it is always the current mark and can never
-- be the stale one after a rebrand. Verified fetchable; the Shell/Icons path many snippets use is not.
IconConfig.ROBUX = "rbxasset://textures/ui/common/robux.png"

-- STAT MARKS — the garage's per-kart / per-ability stat sheet (ItemStatsConfig) and anything else that
-- has to name the same measurement. Named for the STAT, not the drawing, for the same reason VOLTS is:
-- a re-skin is one line here. All ten verified AssetTypeId 1 (Image) at upload, not Decal — a Decal id
-- renders blank in an ImageLabel and there is no error to find it by.
IconConfig.SPEED = "rbxassetid://105584183267372"
IconConfig.RACES = "rbxassetid://96541434047707"
IconConfig.PODIUM = "rbxassetid://127639936372244"
IconConfig.LEVEL = "rbxassetid://71693857949848"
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
