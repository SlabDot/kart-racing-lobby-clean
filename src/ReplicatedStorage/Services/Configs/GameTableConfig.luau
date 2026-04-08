local GameTableConfig = {
	QUICK_PLAY_COOL_DOWN = 3,                       -- Seconds cool down before quick play is available again
	
	BEGINNING_WAIT_TIME = 4,                        -- seconds before round starts
	
	-- Looping Prizes
	LOOPING_PRIZES_ANIMATION_TIME = 10,             -- seconds for looping prizes animation
	LOOPING_PRIZES_SPECIAL_ROLL_AVAILABLE_TIME = 7, -- seconds before luck button is disabled
	CAMERA_OFFSET = Vector3.new(0, 5, 10),          -- camera locked position (Y = up, Z = back)
	CAMERA_TILT_DEGREES = 5,                        -- degrees to tilt camera
	CAMERA_LOCK_ANIMATION_DURATION = 1,             -- seconds to tween camera to locked position
	
	-- Decision
	DECISION_WAIT_TIME = 25,                        -- seconds for decision phase
	CONFIRM_BUTTON_DISABLE_TIME = 3,                -- seconds before confirm button is enabled
	APPLY_CASH_MULTIPLIER_EFFECT_TIME = 0.5,          -- seconds to apply cash multiplier effect
	
	-- Results
	RESULTS_WAIT_TIME = 6,                          -- seconds for results phase
	CAMERA_ZOOM_IN_OFFSET = Vector3.new(0, 5, 5),   -- camera locked position (Y = up, Z = back)
	CAMERA_ZOOM_IN_DURATION = 4,                    -- Zoom in duration
	CAMERA_ZOOM_OUT_DURATION = 0.5,                 -- Zoom out duration
	FLASH_DURATION = 0.5,                           -- Result character flash duration
	
	MATCH_RESULT_MESSAGE_DURATION = 8,              -- How long to show Match Result Messages
	PLAYER_RESULT_FRIEND_DURATION = 8,              -- How long should "Friend" GUI be visible
	PLAYER_RESULT_REVENGE_DURATION = 8,             -- How long should "Revenge" GUIs be visible
}

return GameTableConfig