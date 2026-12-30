# Flutter baseline comparison

Same environment. Full suite on main `dd3cfed66c79d3fa961c708eca03e845f3b40336` and on the PR head before this client pass.

## Commands

```
git worktree add /tmp/one-main-dd3cfed dd3cfed66c79d3fa961c708eca03e845f3b40336
cd /tmp/one-main-dd3cfed && flutter test --reporter compact
cd /Users/lume/agent/repos/ONE-Fitness-Coaching-App && flutter test --reporter compact
```

## Counts

- main `dd3cfed`: 2598 passed, 69 failed
- PR head `96ff218`: 2630 passed, 69 failed
- The 69 failure names are identical. No new Flutter failure was introduced by the watch work through `96ff218`.

## Shared failures

- `test/add_ingredient_fields_shot_test.dart :: (setUpAll)`
- `test/barcode_scan_shot_test.dart :: (setUpAll)`
- `test/capture_mode_sheet_test.dart :: (setUpAll)`
- `test/chat_back_during_workout_test.dart :: backing out of a chat thread while a workout has unsaved sets returns to the chat list`
- `test/chat_formatting_test.dart :: coach and owner threads show the B I U composer`
- `test/chat_live_thread_test.dart :: a client text shows in the open coach thread`
- `test/client_back_test.dart :: back and menu are thumb-sized and not crowded together`
- `test/client_back_test.dart :: back still works after tapping near the edge of the button`
- `test/client_back_test.dart :: bottom tabs Access Hub: opens, then back returns to Dashboard`
- `test/client_back_test.dart :: bottom tabs Booking: opens, then back returns to Dashboard`
- `test/client_back_test.dart :: bottom tabs Chat: opens, then back returns to Dashboard`
- `test/client_back_test.dart :: bottom tabs Plans: opens, then back returns to Dashboard`
- `test/client_back_test.dart :: cold page with no history falls back to Dashboard`
- `test/client_back_test.dart :: hamburger menu pages Assessments: opens, then back returns to Dashboard`
- `test/client_back_test.dart :: hamburger menu pages Assessments: system back returns to Dashboard`
- `test/client_back_test.dart :: hamburger menu pages Challenges: opens, then back returns to Dashboard`
- `test/client_back_test.dart :: hamburger menu pages Challenges: system back returns to Dashboard`
- `test/client_back_test.dart :: hamburger menu pages Habit Tracker: opens, then back returns to Dashboard`
- `test/client_back_test.dart :: hamburger menu pages Habit Tracker: system back returns to Dashboard`
- `test/client_back_test.dart :: hamburger menu pages History: opens, then back returns to Dashboard`
- `test/client_back_test.dart :: hamburger menu pages History: system back returns to Dashboard`
- `test/client_back_test.dart :: hamburger menu pages Log Progress: opens, then back returns to Dashboard`
- `test/client_back_test.dart :: hamburger menu pages Log Progress: system back returns to Dashboard`
- `test/client_back_test.dart :: hamburger menu pages My Squad: opens, then back returns to Dashboard`
- `test/client_back_test.dart :: hamburger menu pages My Squad: system back returns to Dashboard`
- `test/client_back_test.dart :: hamburger menu pages Profile Settings: opens, then back returns to Dashboard`
- `test/client_back_test.dart :: hamburger menu pages Profile Settings: system back returns to Dashboard`
- `test/client_back_test.dart :: hamburger menu pages Rewards: opens, then back returns to Dashboard`
- `test/client_back_test.dart :: hamburger menu pages Rewards: system back returns to Dashboard`
- `test/client_back_test.dart :: hamburger menu pages Shop: opens, then back returns to Dashboard`
- `test/client_back_test.dart :: hamburger menu pages Shop: system back returns to Dashboard`
- `test/client_back_test.dart :: hamburger menu pages Signatures: opens, then back returns to Dashboard`
- `test/client_back_test.dart :: hamburger menu pages Signatures: system back returns to Dashboard`
- `test/client_back_test.dart :: hamburger menu pages Support: opens, then back returns to Dashboard`
- `test/client_back_test.dart :: hamburger menu pages Support: system back returns to Dashboard`
- `test/client_back_test.dart :: multi-step trail unwinds one page at a time`
- `test/client_back_tour_test.dart :: first-run: open a menu page, then back`
- `test/client_back_tour_test.dart :: returning to Dashboard re-shows the tour and blocks the UI`
- `test/client_back_tour_test.dart :: the dashboard tour does not re-arm on every return home`
- `test/client_view_layout_test.dart :: quick actions scroll away with the page`
- `test/client_view_layout_test.dart :: top tabs are Profile, Plans, Logged, Progress, and More`
- `test/day_title_wrap_test.dart :: session day titles wrap in full, with the check and button still showing`
- `test/exercise_slide_swap_test.dart :: a full right swipe fills only the next set from the previous one`
- `test/food_log_budget_test.dart :: (setUpAll)`
- `test/food_log_coach_shot_test.dart :: (setUpAll)`
- `test/food_log_tab_row_test.dart :: (setUpAll)`
- `test/food_mode_chips_shot_test.dart :: (setUpAll)`
- `test/health_wearables_test.dart :: readings sleep down 15% and a weight moving toward its goal`
- `test/intake_availability_test.dart :: availability editor a custom type shows time buttons once a discipline is chosen`
- `test/intake_availability_test.dart :: availability editor intake shows times with no discipline and saves a blank one`
- `test/keyboard_action_test.dart :: change-password Next then Go still rejects a mismatch`
- `test/large_text_real_font_shot_test.dart :: real-font large-text screenshots`
- `test/live_session_switch_test.dart :: a rebuilt live session opens on the same exercise with the typed value`
- `test/live_session_switch_test.dart :: switching live sessions keeps each workout on its last screen`
- `test/load_breakdown_single_dumbbell_shot_test.dart :: (setUpAll)`
- `test/meal_portion_shot_test.dart :: (setUpAll)`
- `test/nutrition_display_test.dart :: an old hide-calories choice becomes hidden blocks the client can show`
- `test/nutrition_sheet_shots_test.dart :: (setUpAll)`
- `test/plate_estimate_confirm_test.dart :: (setUpAll)`
- `test/plate_weight_shot_test.dart :: (setUpAll)`
- `test/program_tips_shot_test.dart :: coach and client tips, with sample text`
- `test/quick_add_bars_test.dart :: a quick-added ingredient moves the ring, the macro bars, and the meal budget`
- `test/restaurant_sheet_shot_test.dart :: (setUpAll)`
- `test/squad_chat_hearts_test.dart :: a frame of the chat with hearts mid-float`
- `test/suggested_days_test.dart :: the split cycle turns on committed days alone a half-finished cycle still reports what's done`
- `test/suggested_days_test.dart :: the split cycle turns on committed days alone a program with no suggested days behaves exactly as before`
- `test/suggested_days_test.dart :: the split cycle turns on committed days alone a suggested day alone doesn't close a cycle`
- `test/suggested_days_test.dart :: the split cycle turns on committed days alone a suggested day is not what's holding the cycle open`
- `test/trainer_back_test.dart :: bottom tabs coach — Chat tab: back returns to Dashboard`
