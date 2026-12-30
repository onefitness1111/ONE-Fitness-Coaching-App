# Flutter baseline comparison

Same environment. Full suite on main `dd3cfed66c79d3fa961c708eca03e845f3b40336` and on this client pass.

## Commands

```
git worktree add /tmp/one-main-dd3cfed dd3cfed66c79d3fa961c708eca03e845f3b40336
cd /tmp/one-main-dd3cfed && flutter test --reporter compact
cd /Users/lume/agent/repos/ONE-Fitness-Coaching-App && flutter test --reporter compact
```

Flutter 3.38.4 from `/Users/lume/flutter`.

## Counts

- main `dd3cfed`: 2633 passed, 59 failed
- this head: 2675 passed, 59 failed
- The 59 failure names are identical. No new Flutter failure was introduced.

The earlier note of 69 failures was from a different environment. This comparison was rerun here on both commits.

## Shared failures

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
- `test/food_log_tab_row_test.dart :: a wide phone shows all five food tabs and no arrow`
- `test/health_wearables_test.dart :: readings sleep down 15% and a weight moving toward its goal`
- `test/intake_availability_test.dart :: availability editor a custom type shows time buttons once a discipline is chosen`
- `test/intake_availability_test.dart :: availability editor intake shows times with no discipline and saves a blank one`
- `test/keyboard_action_test.dart :: change-password Next then Go still rejects a mismatch`
- `test/large_text_real_font_shot_test.dart :: real-font large-text screenshots`
- `test/live_session_switch_test.dart :: a rebuilt live session opens on the same exercise with the typed value`
- `test/live_session_switch_test.dart :: switching live sessions keeps each workout on its last screen`
- `test/meal_portion_shot_test.dart :: quick add tab explains adding each food`
- `test/nutrition_display_test.dart :: an old hide-calories choice becomes hidden blocks the client can show`
- `test/nutrition_sheet_shots_test.dart :: log food tabs at phone widths`
- `test/program_tips_shot_test.dart :: coach and client tips, with sample text`
- `test/quick_add_bars_test.dart :: a quick-added ingredient moves the ring, the macro bars, and the meal budget`
- `test/squad_chat_hearts_test.dart :: a frame of the chat with hearts mid-float`
- `test/suggested_days_test.dart :: the split cycle turns on committed days alone a half-finished cycle still reports what's done`
- `test/suggested_days_test.dart :: the split cycle turns on committed days alone a program with no suggested days behaves exactly as before`
- `test/suggested_days_test.dart :: the split cycle turns on committed days alone a suggested day alone doesn't close a cycle`
- `test/suggested_days_test.dart :: the split cycle turns on committed days alone a suggested day is not what's holding the cycle open`
- `test/trainer_back_test.dart :: bottom tabs coach — Chat tab: back returns to Dashboard`
