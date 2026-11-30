extends Node
## Ported from morse_game/src/core/game_state.py — state machine + session data.

enum State {
	MAIN_MENU,
	DIFFICULTY_SELECT,
	NICKNAME_INPUT,
	READY,
	PLAYING,
	PRACTICE,
	GAME_OVER,
	HIGH_SCORES,
	SHIFT_END,
}

var current_state: State = State.MAIN_MENU
signal state_changed

# --- session data (was GameData) ---
var nickname := ""
var difficulty := "easy"
## "words" (random words, by class) or "telegram" (historic messages).
var mode := "words"
## The operator's best in this class before the session, in its points
## (HighScores.points: words, telegrams in TELEGRAPHER; -1 = first time),
## and whether they've played any class before.
var previous_best := -1
var returning := false
var shift_end_time := 0.0
var qsl_shown_time := 0.0
## TELEGRAMS mode: messages finished this session, {year, source, text,
## sent, total, errors, delivered, new}; the banner shows the last one for a
## while after telegram_banner_time. message_sent / message_errors: words
## sent and errors made in the telegram being keyed.
var telegrams: Array[Dictionary] = []
var telegram_banner_time: float = -1.0
var message_sent := 0
var message_errors := 0
## Keying speed (WPM, Rhythm.wpm) of every word sent this shift; speed_wpm is
## the smoothed current value on the instrument panel (0 = none yet).
var speed_samples: Array[float] = []
var speed_wpm := 0.0
var speed_change_time: float = -1.0
var speed_change_faster := true
## NOVICE level change (WordGenerator.novice_level), for the banner.
var level_change_time: float = -1.0
var level_up := true
var current_word := ""
var words_completed := 0
var score := 0
var time_remaining := 90.0
var game_start_time: float = -1.0
var letter_colors: Array[String] = []  # "white" | "green" | "red"
var current_letter_index := 0
var letter_errors: Dictionary = {}     # index -> count
var total_errors := 0
var word_start_time: float = -1.0
var word_time_limit := 10.0
var streak_count := 0
## Every word of the session in order: {word, sent, seconds, errors, bonus}
## (sent = false when its timer ran out). Drives the game screen's
## transmission log and the QSL card.
var transmission_log: Array[Dictionary] = []
var current_word_has_error := false

var practice_letter := ""
var practice_letter_color := "white"
var practice_completed := 0
var practice_errors := 0
var practice_next_letter_time: float = -1.0
## Koch method (GameController.KOCH_ORDER): how many characters are learned,
## the recent right/wrong results, and when the latest one was added.
var practice_level := 2
var practice_recent: Array[bool] = []
var practice_new_letter_time: float = -1.0
## Radio School has three modes: "koch" (lessons above), "free" (random
## characters from the whole code; practice_queue holds the next ones) and
## "ear" (the character is only sent as sound; shown once keyed right or
## after EAR_MISSES_TO_SHOW misses).
var practice_mode := "koch"
var practice_queue: Array[String] = []
var practice_revealed := true
var practice_misses := 0

var error_time: float = -1.0          # -1 = no active glitch
var bonus_time_received: float = -1.0
var bonus_amount := 0
var bonus_total := 0.0                # streak bonus seconds given this shift

## Key check before the shift (READY): 0 = asking for a dot, 1 = a dash,
## 2 = key OK, the next press starts. key_check_text is the feedback line,
## key_check_ok whether it's praise or a correction.
var connection_phase := 0
var key_check_text := ""
var key_check_ok := true

# --- menus / input widgets ---
var menu_options: Array[Dictionary] = []
var difficulty_options: Array[Dictionary] = []
var selected_menu_index := 0
var selected_difficulty_index := 0
var nickname_input := ""
var cursor_visible := true
var cursor_timer := 0.0
var high_score_difficulty := "easy"

func _ready() -> void:
	_init_main_menu()
	_init_difficulty_menu()

func _init_main_menu() -> void:
	Rhythm.reset(2.5 * Config.DIT)
	menu_options = [
		{"text": "START SHIFT", "key": "S", "action": "start", "note": "WORDS OR HISTORIC TELEGRAMS"},
		{"text": "RADIO SCHOOL", "key": "R", "action": "practice", "note": "LEARN THE CODE, LETTER BY LETTER"},
		{"text": "STATION LOG", "key": "L", "action": "high_scores", "note": "WHO WORKED THE LINE"},
	]
	selected_menu_index = 0

func _init_difficulty_menu() -> void:
	difficulty_options = [
		{"text": "NOVICE CLASS (EASY)", "key": "N", "action": "easy"},
		{"text": "EXTRA CLASS (HARD)", "key": "X", "action": "hard"},
		{"text": "TELEGRAPHER CLASS", "key": "T", "action": "telegram"},
	]
	selected_difficulty_index = 0

func change_state(new_state: State) -> void:
	var previous := current_state
	current_state = new_state
	match new_state:
		State.MAIN_MENU:
			_init_main_menu()
		State.DIFFICULTY_SELECT:
			_init_difficulty_menu()
		State.NICKNAME_INPUT:
			nickname_input = ""
		State.READY:
			Rhythm.reset()
			Controller.key_check_dot = 0.0
			connection_phase = 0
			key_check_text = ""
			key_check_ok = true
		State.SHIFT_END:
			shift_end_time = Time.get_unix_time_from_system()
		State.GAME_OVER:
			qsl_shown_time = Time.get_unix_time_from_system()
		State.PLAYING:
			game_start_time = Time.get_unix_time_from_system()
		State.PRACTICE:
			practice_completed = 0
			practice_errors = 0
	if new_state != previous:
		state_changed.emit()

func move_menu_selection(direction: int) -> void:
	if current_state == State.MAIN_MENU:
		selected_menu_index = wrapi(selected_menu_index + direction, 0, menu_options.size())
	elif current_state == State.DIFFICULTY_SELECT:
		selected_difficulty_index = wrapi(selected_difficulty_index + direction, 0, difficulty_options.size())

func get_selected_menu_action() -> String:
	if current_state == State.MAIN_MENU:
		return menu_options[selected_menu_index]["action"]
	elif current_state == State.DIFFICULTY_SELECT:
		return difficulty_options[selected_difficulty_index]["action"]
	return ""

func switch_high_score_difficulty() -> void:
	var order := ["easy", "hard", "telegram"]
	high_score_difficulty = order[(order.find(high_score_difficulty) + 1) % order.size()]

func class_name_of(diff: String) -> String:
	return Config.CLASS_NAMES.get(diff, diff.to_upper())

func update_cursor(now: float) -> void:
	if now - cursor_timer > 0.5:
		cursor_visible = not cursor_visible
		cursor_timer = now

func add_nickname_char(character: String) -> void:
	if nickname_input.length() < 15:
		nickname_input += character.to_upper()

func remove_nickname_char() -> void:
	if not nickname_input.is_empty():
		nickname_input = nickname_input.substr(0, nickname_input.length() - 1)

## Locks in the callsign (false if empty). A callsign that's been on the air
## before is a returning operator: their best in this class becomes the bar.
func confirm_nickname() -> bool:
	var trimmed := nickname_input.strip_edges().to_upper()
	if trimmed.is_empty():
		return false
	nickname = trimmed
	previous_best = HighScores.previous_best(nickname, difficulty)
	returning = HighScores.has_played(nickname)
	return true

func start_word_timer(word: String) -> void:
	word_start_time = Time.get_unix_time_from_system()
	if not word.is_empty():
		var settings: Dictionary = Config.DIFFICULTY_SETTINGS.get(difficulty, Config.DIFFICULTY_SETTINGS["easy"])
		var base_time: float = settings["word_time_limit"]
		# digits and punctuation (5-6 elements, "0" is five dashes) take
		# about twice as long to key as a letter, so they count double
		var letters := 0
		for ch in word:
			letters += 2 if Morse.encode(ch).length() >= 5 else 1
		word_time_limit = base_time + letters * float(settings["time_per_letter"])
	else:
		word_time_limit = Config.WORD_TIME_LIMIT

func is_word_time_expired() -> bool:
	if word_start_time < 0.0:
		return false
	return (Time.get_unix_time_from_system() - word_start_time) > word_time_limit

func get_word_time_remaining() -> float:
	if word_start_time < 0.0:
		return word_time_limit
	var elapsed := Time.get_unix_time_from_system() - word_start_time
	return max(0.0, word_time_limit - elapsed)

func add_error() -> void:
	total_errors += 1
	current_word_has_error = true

func reset_streak() -> void:
	streak_count = 0

func increment_streak() -> void:
	if not current_word_has_error:
		streak_count += 1
	else:
		streak_count = 0
	current_word_has_error = false

## `wpm`: its keying speed (Rhythm.wpm), 0 if lost or too short to time.
func log_word(sent: bool, bonus: int, wpm := 0.0) -> void:
	var errors := 0
	for n in letter_errors.values():
		errors += n
	transmission_log.append({
		"word": current_word,
		"sent": sent,
		"seconds": word_time_limit - get_word_time_remaining(),
		"errors": errors,
		"bonus": bonus,
		"wpm": wpm,
	})

## The shift's best word: the fastest one sent clean ({} if none).
func best_word() -> Dictionary:
	var best := {}
	for e in transmission_log:
		if e.sent and int(e.errors) == 0 and float(e.get("wpm", 0.0)) > float(best.get("wpm", 0.0)):
			best = e
	return best

func start_new_word() -> void:
	current_word_has_error = false
	letter_errors.clear()

func set_difficulty(new_difficulty: String) -> void:
	if Config.DIFFICULTY_SETTINGS.has(new_difficulty):
		difficulty = new_difficulty
		var settings: Dictionary = Config.DIFFICULTY_SETTINGS[new_difficulty]
		time_remaining = settings["game_duration"]

func get_difficulty_settings() -> Dictionary:
	return Config.DIFFICULTY_SETTINGS.get(difficulty, Config.DIFFICULTY_SETTINGS["easy"])

func add_speed_sample(wpm: float) -> void:
	speed_samples.append(wpm)
	speed_wpm = wpm if speed_wpm <= 0.0 else lerpf(speed_wpm, wpm, 0.5)

func average_speed() -> float:
	if speed_samples.is_empty():
		return 0.0
	var total := 0.0
	for s in speed_samples:
		total += s
	return total / speed_samples.size()

func best_speed() -> float:
	return speed_samples.max() if not speed_samples.is_empty() else 0.0

func telegrams_delivered() -> int:
	return telegrams.filter(func(tg): return tg.delivered).size()

## This shift as a session for HighScores (rank, verdict).
func session() -> Dictionary:
	return {"difficulty": difficulty, "words_completed": words_completed,
		"telegrams": telegrams_delivered(), "errors": total_errors}

func get_accuracy() -> float:
	var total_attempts := words_completed + total_errors
	if total_attempts == 0:
		return 0.0
	return snappedf((float(words_completed) / float(total_attempts)) * 100.0, 0.1)

func reset_session() -> void:
	current_word = ""
	words_completed = 0
	score = 0
	game_start_time = -1.0
	letter_colors = []
	current_letter_index = 0
	letter_errors.clear()
	total_errors = 0
	word_start_time = -1.0
	streak_count = 0
	current_word_has_error = false
	error_time = -1.0
	bonus_time_received = -1.0
	bonus_amount = 0
	bonus_total = 0.0
	transmission_log.clear()
	telegrams.clear()
	telegram_banner_time = -1.0
	message_sent = 0
	message_errors = 0
	speed_samples.clear()
	speed_wpm = 0.0
	speed_change_time = -1.0
	level_change_time = -1.0
