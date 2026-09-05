--!strict
--@title: NoticeExtra
--[[@description:
	THE RARE HALF. Same shape as NoticeCore, merged on top of it by NoticeConfig, and split out so the
	everyday lines can be read and reworded without wading through refusals most players never hit.

	The test for a line living here: it fires on a corner case (a race with the server's own state, an
	admin-only item, a shelf that rotated mid-click) or on a path that is off by default. If a normal
	session hits it, it belongs in NoticeCore.

	SAFE TO CUT, one line at a time. A missing Reason code prints the caller's fallback (which lives
	in Core's Text), so deleting a row here degrades to a vaguer message, never to a blank toast. A
	Text or Say key is NOT safe to cut -- something names it directly. Grep the key first.
]]

return {
	Reason = {
		Ability = {
			["not-owned"] = "You don't own that ability!",
			["admin-only"] = "That ability is admin-only!",
			["disabled"] = "That ability is currently disabled!",
		},

		Garage = {
			["not-for-sale"] = "This kart isn't for sale!",
			["admin-only"] = "This is not obtainable!",
			["unknown"] = "This item no longer exists!",
			["unknown-ability"] = "That ability no longer exist!",
			["no-profile"] = "Your data is loading. Please wait!",
		},

		Inventory = {
			["not-a-crate"] = "That isn't a pack",
			["recipient-full"] = "Their bag is full",
		},

		Gift = {
			["recipient-full"] = "Their bag is full",
		},

		Shop = {
			["no-profile"] = "Still loading",
			["cant-sell"] = "That can't be sold",
			["still-usable"] = "Use it first, or gift it",
		},

		Hourly = {
			["not-on-shelf"] = "It left the shelf",
			["not-for-sale"] = "Not for sale right now",
			["no-profile"] = "Still loading your data",
			["refused"] = "The shop refused it",
		},

		Stock = {
			["not-on-shelf"] = "The shelf just changed",
			["no-profile"] = "Still loading your data",
			["unavailable"] = "Not for sale",
			["inventory-full"] = "Your backpack is full",
		},

		-- A match that never got off the ground. Falls back to Text.MatchStartFailed.
		Teleport = {
			["reserve-failed"] = "Couldn't get a server",
			["teleport-failed"] = "The teleport didn't go through",
			["party-left"] = "Your party left before it started",
			["begin-failed"] = "No free arena right now",
		},

		Busy = {},
	},

	Text = {
		PolicyBlocked = "Your account blocks purchases",
		BundleNotOnSale = "Not on sale yet",
		-- A LIMITED item, and the one refusal with nowhere to send them: no shelf brings one back.
		LimitedGone = "Every copy is gone",
		CantRefresh = "Can't refresh that", -- fallback for Reason.Hourly
		PurchaseFailed = "That purchase failed", -- fallback for Reason.Stock
		GiftingOff = "Gifting is off right now",
		ClaimFailed = "Couldn't claim that reward",
		NoMatches = "No matches running",
		BootFailed = "Couldn't join, you're still in the lobby",
		TutorialFirst = "Finish the tutorial first",
		ShopAlwaysOpen = "The shop's always open",
		AlreadyHaveThat = "You already have that one",
		BackpackFull = "Your backpack is full",
	},

	Say = {
		Claimed = "Claimed {what}",
		RefundedDuplicate = "Already owned, refunded {volts} Volts",
		GiftCancelled = "Gift to {who} cancelled",
		GiftModeOff = "{who} left, gift mode is off",
		OwnsEverything = "{who} owns every ability",
		DuelBusy = "{who} can't 1v1 right now",
		DuelBlocked = "{who} has 1v1s turned off",
		SpareStored = "{item} went to your backpack, gift it or keep it",
		RentalStarted = "{name} is yours for {time}",
		RentalOver = "{name} ran out",
	},

	Reward = {},
}
