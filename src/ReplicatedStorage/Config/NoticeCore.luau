--!strict
--@title: NoticeCore
--[[@description:
	THE LINES A NORMAL PLAYER ACTUALLY SEES. Everything here answers something an ordinary session
	does: a cast, a buy, an equip, a gift, an invite, a lap. If a line only fires on a corner case it
	belongs in NoticeExtra instead -- see that file's header for the test.

	Same shape as NoticeConfig (Reason / Text / Say / Reward); NoticeConfig merges the two and is
	still what every caller requires. Moving a line between the two files is cut and paste -- no call
	site names either module.
]]

return {
	Reason = {
		Ability = {
			["not-racing"] = "Abilities only work while racing!",
			["race-over"] = "The race is over!",
			["parked"] = "Wait for the race to start!",
			["not-equipped"] = "That ability isn't equipped!",
		},

		Garage = {
			["not-on-shelf"] = "This is not in stock right now!",
			["need-kart"] = "You need to own the kart first!",
			["need-ability"] = "You need to unlock the ability first!",
			["not-enough"] = "You don't have enough Volts!",
			["not-enough-volts"] = "You don't have enough Volts!",
			["not-owned"] = "You don't own that yet!",
			["owned"] = "You already own that!",
			-- The admin Force event, from both ends of it: the kart gate refuses the swap and the
			-- ability gate refuses the slot it pinned. Says EVENT rather than "locked" on its own,
			-- because a lock with no cause reads as something broken.
			["forced"] = "An event picked your kart! Back to normal soon.",
			["slot-locked"] = "That slot is held by an event!",
		},

		Inventory = {
			["none-owned"] = "You have none of those!",
			["player-left"] = "They left the server!",
			["not-giftable"] = "That can't be gifted!",
			["not-yourself"] = "Pick someone else!",
		},

		Gift = {
			["not-giftable"] = "That can't be gifted!",
			["none-owned"] = "You have none to give!",
			["player-left"] = "They left the server!",
			["not-yourself"] = "Pick someone else!",
		},

		Shop = {
			["not-sold"] = "That isn't for sale!",
			["not-enough-volts"] = "Not enough Volts!",
			["none-owned"] = "You have none to sell!",
		},

		Hourly = {
			["not-for-volts"] = "Robux only!",
			["not-enough-volts"] = "Not enough Volts!",
			["owned"] = "You already own it!",
		},

		Stock = {
			["not-enough-volts"] = "Not enough Volts!",
			["already-owned"] = "You already own it!",
		},

		Teleport = {},

		-- Reads as the tail of "{who} is ___", so every line finishes that sentence.
		Busy = {
			match = "in a match!",
			spectate = "spectating!",
			training = "in training!",
			pad = "on a queue pad!",
			queue = "in the queue!",
			away = "not in this server!",
		},
	},

	Text = {
		-- garage
		DontOwnAbility = "You don't own this ability!",
		DontOwnKart = "You don't own this kart!",
		KartOutOfStock = "That kart is out of stock!",
		GarageRefused = "That didn't go through!",

		-- economy
		NotEnoughVolts = "Not enough Volts!",
		CantBuy = "Can't buy that!",
		CodeRedeemed = "Code redeemed!",
		CodeFailed = "Code didn't work!",

		-- gifting
		NothingToGift = "Nothing to gift!",
		NobodyHere = "Nobody else is here yet!",
		GiftFailed = "The gift didn't go through!",
		CantGiftThat = "Can't gift that!",

		-- the lobby's like/group board
		RewardClaimed = "Reward claimed!",
		JoinGroup = "You need to join the group first!",
		GroupRequestSent = "Join request sent!",
		GroupSyncing = "Try again in a few minutes!",
		LikeFirst = "Failed to verify! Are you sure you liked the game?",
		AlreadyClaimed = "You already claimed this!",

		-- queue, match and duel
		PadFull = "This pad is full, try another!",
		DuelFailed = "1v1 couldn't start!",
		MatchStartFailed = "Couldn't start the match!",

		-- racing
		LapMissed = "Lap missed a checkpoint!",
		DuoGunner = "You're the GUNNER!",
		DuoDriver = "You're DRIVING!",

		Unreachable = "Couldn't reach the server!",
	},

	Say = {
		Unlocked = "{name} unlocked!",
		RankedLevel = "You need level {level} to play ranked races!",
		-- The stock shelf reset while the ability it lent was still slotted. Names what stopped
		-- working, because the card gives no reason on its own once it greys out.
		StockExpired = "{ability} left the shop!",
		-- The shelf took a loan back and the rack was repaired from what the player really has, so
		-- this is news about a THING rather than a refusal: it is highlighted, not red.
		StockSwapped = "{lost} left the shop, now using {gained}!",
		CantBuyItem = "Can't buy {name}!",
		AlreadyOwn = "You already own {name}!",
		AlreadyYours = "{name} is already yours!",
		CodeRedeemedFor = "Code redeemed for {what}!",
		-- Said instead of the flat "Not enough Volts" when the price is known, because the pack prompt
		-- that follows is sized off exactly this number.
		NeedMoreVolts = "Need {amount} more Volts!",

		GiftSent = "{item} went to {who}!",
		GiftReceived = "{who} sent you {item}!",

		CantInvite = "Can't invite {who}!",
		RemovedYou = "{who} removed you!",
		OnlyThey = "Only {who} can do that!",
		PartyTooBig = "Party too big for {mode}!",
		PlayerBusy = "{who} is {why}!", -- {why} comes from Reason.Busy

		DuelSent = "1v1 sent to {who}!",
		DuelDeclined = "{who} declined the 1v1!",

		DuoGunnerWith = "You shoot, {who} drives!",
		DuoDriverWith = "You drive, {who} shoots!",

		-- the payout rides in the same sentence, so the reward is not lost to a second line
		QuestDone = "{name} complete!",
		QuestAchieved = "{name} achieved!",
		QuestWithReward = "{done}, {reward}!",

		KartsRestocked = "Karts shop has been restocked!!",
		AbilitiesRestocked = "Abilities shop has been restocked!",
		ShelvesRestocked = "Karts and abilities restocked!",
		-- An admin putting one thing on the shelf. Names WHO, because unlike the hourly rotation somebody
		-- did this on purpose and the shelf is going back afterwards. No clock in the line: the shop's
		-- own header already counts the pin down, and a toast that starts a countdown nobody can watch
		-- is asking to be re-read.
		Stocked = "{by} just stocked {name} {kind}!",
	},

	-- RewardNotice composes every purchase toast out of these, so they stay together: dropping one
	-- fragment does not remove a message, it leaves a hole in the middle of one.
	--
	-- The toast names WHAT the player got and stops. It used to append where it went ("→ Backpack",
	-- "→ Garage"), which spent a third of the line telling a player who just pressed the Backpack
	-- button that their item is in the Backpack. The card's badge says it in a glyph instead.
	Reward = {
		-- ── THE CARD ────────────────────────────────────────────────────────────
		--
		-- Two slots. The TITLE is a title and it names the thing -- "Bought Basic Skin Wheel ×3!",
		-- built from Line + the verb + the sentence below, which is rule 0's own ✓ shape. It used to
		-- be a bare "Bought!", which spends the one big line saying only what the player just did.
		-- A bare item name is the other failure: a label, not news.
		--
		-- The SUBTITLE says WHERE IT WENT. The title already names the thing and the tier was already on
		-- the card the player clicked; what a receipt can still add is the surface to go and find it
		-- on. RewardNotice.SURFACE pairs each of these with the badge glyph for the same place, so the
		-- icon and the words are one decision and cannot drift apart.
		InBackpack = "In your Backpack",
		InGarage = "In your Garage",
		Banked = "Added to your balance",

		-- ── THE TITLE, AND THE ONE-LINE FALLBACK ─────────────────────────────────
		--
		-- The same string serves both: the card's title, and the whole message on a client whose card
		-- art is missing. It has to stand alone either way, which is why it carries the verb.
		--
		-- Exactly one "!" in the finished line, and `Line` is the one that adds it. Every fragment
		-- below ends bare: they used to carry their own, so an ability read "Unlocked! BEWARE!!".
		Bought = "Bought",
		-- Nobody paid for a level-up or a ranked tier, so "Bought" over one is a lie about how the
		-- player got it -- and the ladder's whole promise is that racing pays.
		Received = "Received",
		Unlocked = "Unlocked",
		Volts = "{amount} Volts",
		-- `{count!}` here was outside the {placeholder} pattern, so every item toast printed a literal
		-- "{count!}" where the count belonged.
		Item = "{name}{count}",
		Unlock = "{name}",
		ForKart = "{name} for {kart}",
		AndMore = "{line} +{count} more",
		Line = "{verb} {what}!",
		-- A GIFT names the giver, because "you got a wheel" from nowhere reads as a bug. The Backpack is
		-- spelled out here and nowhere else: a player handed something they did not ask for has no
		-- surface open to find it in.
		Gift = "{by} gave you x{count} {name}! Check your Backpack",
		-- A kart or an ability is ONE thing, owned or not. "x1 ATV" counts something that has no count.
		GiftOne = "{by} gave you {name}!",
	},
}
