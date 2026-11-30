extends Node
## Ported from morse_game/src/core/game_controller.py.
## Input arrives via Main.gd (keyboard + TelegraphKey); the megohmmeter needle
## is driven through TelegraphKey.set_needle().

## Every committed letter, for the paper tape: what was keyed ("?" if the
## pattern isn't a character) and whether it matched the target.
signal letter_decoded(letter: String, correct: bool)

## A prosign recognized as a command instead of a gameplay letter.
signal key_command(command: String)

var current_sequence := ""
var key_check_dot := 0.0   # the dot keyed on the key check, to judge the dash by
var last_element_time: float = -1.0
## Current word's first key press and latest release, for its keying speed.
var word_first_press: float = -1.0
var word_last_release: float = -1.0
var last_timeout_check: float = -1.0

func start_new_game() -> void:
	GameState.change_state(GameState.State.READY)

## Key check (READY): the operator keys a dot, then a dash, and sees on the
## tape and in words what they sent; after that the next press starts.
func on_ready_key_release(press_duration: float) -> void:
	TelegraphKey.set_needle(0.0)
	if GameState.current_state != GameState.State.READY or GameState.connection_phase >= 2:
		return
	var want_dot := GameState.connection_phase == 0
	# A fast hand's dash can be shorter than the starting threshold: on the
	# dash step, 1.8x the dot they just keyed is long enough.
	var dot := Rhythm.is_dot(press_duration) \
		and not (not want_dot and key_check_dot > 0.0 and press_duration >= 1.8 * key_check_dot)
	letter_decoded.emit("DOT" if dot else "DASH", dot == want_dot)
	if dot == want_dot:
		if dot:
			key_check_dot = press_duration
		Rhythm.seed(press_duration, dot)
		GameState.connection_phase += 1
		GameState.key_check_ok = true
		GameState.key_check_text = "OK - THAT WAS A %s (%.2fs)" % ["DOT" if dot else "DASH", press_duration]
	else:
		GameState.key_check_ok = false
		if want_dot:
			GameState.key_check_text = "THAT WAS A DASH (%.2fs) - TAP SHORTER" % press_duration
		else:
			GameState.key_check_text = "THAT WAS A DOT (%.2fs) - HOLD LONGER" % press_duration

func start_game_from_ready() -> void:
	var difficulty := GameState.difficulty
	Words.set_difficulty(difficulty)
	Words.reset()
	if GameState.mode == "telegram":
		Words.start_telegrams()

	GameState.reset_session()
	novice_clean_run = 0
	GameState.current_word = _next_word()
	GameState.letter_colors = []
	for i in GameState.current_word.length():
		GameState.letter_colors.append("white")
	GameState.time_remaining = GameState.get_difficulty_settings()["game_duration"]

	current_sequence = ""
	word_first_press = -1.0
	last_timeout_check = Time.get_unix_time_from_system()

	GameState.start_word_timer(GameState.current_word)
	GameState.change_state(GameState.State.PLAYING)
	Radio.tape_in()

func on_key_press() -> void:
	if GameState.current_state == GameState.State.PLAYING:
		Rhythm.on_press(not current_sequence.is_empty())
		last_element_time = -1.0  # no letter ends while the key is down
		if word_first_press < 0.0:
			word_first_press = Time.get_unix_time_from_system()
		GameState.cursor_visible = true
		GameState.cursor_timer = Time.get_unix_time_from_system()
		TelegraphKey.set_needle(Config.NEEDLE_DEFLECTION)
	elif GameState.current_state == GameState.State.READY:
		TelegraphKey.set_needle(Config.NEEDLE_DEFLECTION)

func on_key_release(press_duration: float) -> void:
	TelegraphKey.set_needle(0.0)
	if GameState.current_state != GameState.State.PLAYING:
		return
	if press_duration < Config.DEBOUNCE_TIME:
		return

	current_sequence += "." if Rhythm.on_release(press_duration) else "-"

	var now := Time.get_unix_time_from_system()
	last_element_time = now
	word_last_release = now
	GameState.cursor_visible = true
	GameState.cursor_timer = now

func check_morse_input() -> void:
	if current_sequence.is_empty() or GameState.current_state != GameState.State.PLAYING:
		return
	if _consume_key_command(false):
		return

	var word := GameState.current_word
	var index := GameState.current_letter_index
	if index >= word.length():
		return
	current_sequence = Rhythm.settle(current_sequence)
	var decoded := Morse.decode(current_sequence)
	if decoded.is_empty():
		Rhythm.on_misread(current_sequence, Morse.encode(word.substr(index, 1)))
		letter_decoded.emit("?", false)
		current_sequence = ""
		return

	var target := word.substr(index, 1)
	letter_decoded.emit(decoded, decoded == target)

	if decoded == target:
		GameState.letter_colors[index] = "green"
		GameState.current_letter_index += 1
		if GameState.current_letter_index >= word.length():
			_word_completed()
	else:
		var errors: int = GameState.letter_errors.get(index, 0) + 1
		GameState.letter_errors[index] = errors
		GameState.add_error()
		GameState.letter_colors[index] = "red"
		GameState.error_time = Time.get_unix_time_from_system()
		Rhythm.on_misread(current_sequence, Morse.encode(target))

	current_sequence = ""

func clear_current_input() -> void:
	if GameState.current_state != GameState.State.PLAYING:
		return
	current_sequence = ""
	var index := GameState.current_letter_index
	if index < GameState.letter_colors.size() and GameState.letter_colors[index] == "red":
		GameState.letter_colors[index] = "white"
		GameState.letter_errors.erase(index)

func check_timeouts(delta: float) -> void:
	# Needle rests outside play (the original's force_reset/_ensure_needle_at_zero),
	# e.g. after ESC or game over with the key still held. On the main menu
	# Main keys it along with the receiver.
	if GameState.current_state not in [GameState.State.PLAYING, GameState.State.PRACTICE, GameState.State.READY,
			GameState.State.MAIN_MENU]:
		TelegraphKey.set_needle(0.0)
	if GameState.current_state == GameState.State.SHIFT_END:
		if Time.get_unix_time_from_system() - GameState.shift_end_time >= Config.SHIFT_END_SECONDS:
			show_qsl()
		return
	if GameState.current_state == GameState.State.PRACTICE:
		check_practice_timeouts()
		return
	if GameState.current_state != GameState.State.PLAYING:
		return

	var now := Time.get_unix_time_from_system()

	if not current_sequence.is_empty() and last_element_time >= 0.0:
		if now - last_element_time >= Rhythm.letter_gap():
			check_morse_input()
			if GameState.current_state != GameState.State.PLAYING:
				return
			last_element_time = now

	if GameState.is_word_time_expired():
		_word_time_expired()

	if GameState.game_start_time >= 0.0:
		GameState.time_remaining = max(0.0, GameState.time_remaining - delta)
		if GameState.time_remaining <= 0.0:
			end_game()

## NOVICE: NOVICE_UP_AFTER clean words in a row move it up a level (longer
## words start to show up); a lost word or NOVICE_DOWN_ERRORS errors in one
## word move it down.
const NOVICE_UP_AFTER := 4
const NOVICE_DOWN_ERRORS := 2
const NOVICE_MAX_LEVEL := 2
var novice_clean_run := 0

func _novice_word_done(sent: bool, errors: int) -> void:
	if GameState.difficulty != "easy" or GameState.mode != "words":
		return
	if sent and errors == 0:
		novice_clean_run += 1
		if novice_clean_run >= NOVICE_UP_AFTER and Words.novice_level < NOVICE_MAX_LEVEL:
			Words.novice_level += 1
			novice_clean_run = 0
			GameState.level_change_time = Time.get_unix_time_from_system()
			GameState.level_up = true
	else:
		novice_clean_run = 0
		if (not sent or errors >= NOVICE_DOWN_ERRORS) and Words.novice_level > 0:
			Words.novice_level -= 1
			GameState.level_change_time = Time.get_unix_time_from_system()
			GameState.level_up = false

func _word_completed() -> void:
	var word_errors := 0
	for n in GameState.letter_errors.values():
		word_errors += n
	_novice_word_done(true, word_errors)
	var speed := Rhythm.wpm(GameState.current_word, word_last_release - word_first_press)
	if speed > 0.0:
		GameState.add_speed_sample(speed)
	GameState.words_completed += 1
	GameState.increment_streak()
	var bonus_given := 0

	var settings := GameState.get_difficulty_settings()
	var streak_every: int = settings.get("streak_bonus_every_words", 3)
	var bonus_amount: float = settings.get("streak_bonus_amount", 0.0)

	bonus_amount = minf(bonus_amount, settings.get("max_bonus_total", INF) - GameState.bonus_total)
	if bonus_amount > 0 and GameState.streak_count > 0 and GameState.streak_count % streak_every == 0:
		GameState.bonus_total += bonus_amount
		GameState.time_remaining += bonus_amount
		GameState.bonus_time_received = Time.get_unix_time_from_system()
		GameState.bonus_amount = int(bonus_amount)
		bonus_given = int(bonus_amount)

	GameState.log_word(true, bonus_given, speed)
	GameState.message_sent += 1
	GameState.message_errors += word_errors
	_get_next_word()

func _word_time_expired() -> void:
	_novice_word_done(false, 0)
	GameState.log_word(false, 0)
	GameState.reset_streak()
	_get_next_word()

func _next_word() -> String:
	if GameState.mode == "telegram":
		return Words.next_telegram_word()
	return Words.get_random_word()

## A telegram is delivered when every word of it was sent, with at most
## this many errors in all; only delivered ones count and go to the archive.
const TELEGRAM_MAX_ERRORS := 2

func _get_next_word() -> void:
	if GameState.mode == "telegram" and Words.telegram_finished():
		var whole := GameState.message_sent == Words.telegram_words.size()
		var delivered := whole and GameState.message_errors <= TELEGRAM_MAX_ERRORS
		var collected := delivered and HighScores.add_to_archive(GameState.nickname, Words.telegram)
		GameState.telegrams.append({"year": Words.telegram[0], "source": Words.telegram[1],
			"text": Words.telegram[2], "sent": GameState.message_sent, "total": Words.telegram_words.size(),
			"errors": GameState.message_errors, "delivered": delivered, "new": collected})
		if delivered:
			Radio.bell()
		GameState.telegram_banner_time = Time.get_unix_time_from_system()
		GameState.message_sent = 0
		GameState.message_errors = 0
	GameState.current_word = _next_word()
	GameState.letter_colors = []
	for i in GameState.current_word.length():
		GameState.letter_colors.append("white")
	GameState.current_letter_index = 0
	GameState.letter_errors.clear()
	current_sequence = ""
	word_first_press = -1.0

	GameState.start_new_word()
	GameState.start_word_timer(GameState.current_word)

## Time's up: the line closes ("END OF SHIFT" over the frozen game screen,
## QRT on the air) and the QSL card follows after Config.SHIFT_END_SECONDS.
## A session with no words sent isn't logged.
func end_game() -> void:
	GameState.score = GameState.words_completed
	var settings := GameState.get_difficulty_settings()
	var time_taken: float = settings["game_duration"] - GameState.time_remaining
	if GameState.words_completed > 0:
		HighScores.add_score(
			GameState.nickname,
			GameState.score,
			GameState.words_completed,
			time_taken,
			GameState.total_errors,
			GameState.difficulty,
			GameState.average_speed(),
			GameState.telegrams_delivered()
		)
	current_sequence = ""
	GameState.error_time = Time.get_unix_time_from_system()  # the line cuts out
	Radio.tape_tear()
	Radio.play_cw("QRT SK", 22.0)
	GameState.change_state(GameState.State.SHIFT_END)

func show_qsl() -> void:
	if GameState.current_state == GameState.State.SHIFT_END:
		GameState.change_state(GameState.State.GAME_OVER)
		Radio.qsl_out()

## Practice is a radio school on the Koch method: start with two characters,
## add the next in KOCH_ORDER once the recent ones are keyed reliably. Each
## new target is also sent as sound (listen, then key it back).
const KOCH_ORDER := "KMRSUAPTLOWINJEF0YVG5Q9ZH38B427C1D6X"
const KOCH_START := 2
const KOCH_WINDOW := 8          # recent attempts judged for promotion
const KOCH_PASS := 0.9          # share of them that must be right

func start_practice_mode() -> void:
	GameState.practice_completed = 0
	GameState.practice_errors = 0
	GameState.practice_level = KOCH_START
	GameState.practice_recent.clear()
	Rhythm.reset()
	GameState.practice_new_letter_time = -1.0
	GameState.practice_queue.clear()
	current_sequence = ""
	last_timeout_check = Time.get_unix_time_from_system()
	_ear_mute(GameState.practice_mode == "ear")
	_generate_practice_letter(true)  # its sound waits for the tape
	GameState.change_state(GameState.State.PRACTICE)
	Radio.tape_in()

## Next target: the newest character half the time (it needs the practice),
## otherwise any learned one, never the same twice in a row.
## Ear mode: send the current character again (ENTER, or after a miss).
func replay_practice_sound(delay := 0.0) -> void:
	if GameState.practice_mode == "ear" and not GameState.practice_letter.is_empty():
		Radio.play_cw(GameState.practice_letter, EAR_WPM, delay)

func _generate_practice_letter(after_tape := false) -> void:
	if GameState.practice_mode == "ear":
		GameState.practice_letter = _random_free_char(GameState.practice_letter)
		GameState.practice_letter_color = "white"
		GameState.practice_revealed = false
		GameState.practice_misses = 0
		replay_practice_sound(0.9 if after_tape else 0.3)
		return
	if GameState.practice_mode == "free":
		var q := GameState.practice_queue
		while q.size() < FREE_QUEUE + 1:
			q.append(_random_free_char(q[-1] if not q.is_empty() else GameState.practice_letter))
		GameState.practice_letter = q.pop_front()
		q.append(_random_free_char(q[-1]))
		GameState.practice_letter_color = "white"
		return
	var learned := KOCH_ORDER.substr(0, GameState.practice_level)
	var letter := GameState.practice_letter
	while letter == GameState.practice_letter:
		if randf() < 0.5:
			letter = learned[learned.length() - 1]
		else:
			letter = learned[randi() % learned.length()]
		if learned.length() < 2:
			break
	GameState.practice_letter = letter
	GameState.practice_letter_color = "white"
	Radio.play_cw(letter, 15.0, 0.9 if after_tape else 0.0)

## TAB in Radio School: Koch lessons <-> free practice (random characters
## from the whole code, no lessons, no sound first, the next few shown).
const FREE_CHARS := "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
const FREE_QUEUE := 4

const PRACTICE_MODES := ["koch", "free", "ear"]
const EAR_MISSES_TO_SHOW := 2
const EAR_WPM := 15.0

## By ear the ether is muted (the distant stations would drown the letter);
## whatever it was before comes back when leaving the mode or the school.
var _ether_before_ear := true
var _ear_muted := false

func _ear_mute(on: bool) -> void:
	if on and not _ear_muted:
		_ether_before_ear = Radio.enable_ether
		Radio.enable_ether = false
		_ear_muted = true
	elif not on and _ear_muted:
		Radio.enable_ether = _ether_before_ear
		_ear_muted = false

func leave_practice() -> void:
	_ear_mute(false)

func toggle_practice_mode() -> void:
	var i := PRACTICE_MODES.find(GameState.practice_mode)
	GameState.practice_mode = PRACTICE_MODES[(i + 1) % PRACTICE_MODES.size()]
	_ear_mute(GameState.practice_mode == "ear")
	current_sequence = ""
	GameState.practice_completed = 0
	GameState.practice_errors = 0
	GameState.practice_queue.clear()
	GameState.practice_next_letter_time = -1.0
	GameState.practice_new_letter_time = -1.0
	_generate_practice_letter()

func _random_free_char(not_this: String) -> String:
	var ch := not_this
	while ch == not_this:
		ch = FREE_CHARS[randi() % FREE_CHARS.length()]
	return ch

func _practice_result(correct: bool) -> void:
	if GameState.practice_mode == "ear":
		if correct:
			GameState.practice_revealed = true
		else:
			GameState.practice_misses += 1
			if GameState.practice_misses >= EAR_MISSES_TO_SHOW:
				GameState.practice_revealed = true
			replay_practice_sound(0.5)
		return
	if GameState.practice_mode == "free":
		return  # no lessons to advance
	GameState.practice_recent.append(correct)
	if GameState.practice_recent.size() > KOCH_WINDOW:
		GameState.practice_recent.pop_front()
	var right := GameState.practice_recent.count(true)
	if GameState.practice_recent.size() >= KOCH_WINDOW and right >= KOCH_WINDOW * KOCH_PASS \
			and GameState.practice_level < KOCH_ORDER.length():
		GameState.practice_level += 1
		GameState.practice_recent.clear()
		GameState.practice_new_letter_time = Time.get_unix_time_from_system()

func on_practice_key_press() -> void:
	if GameState.current_state == GameState.State.PRACTICE:
		Rhythm.on_press(not current_sequence.is_empty())
		last_element_time = -1.0  # no letter ends while the key is down
		GameState.cursor_visible = true
		GameState.cursor_timer = Time.get_unix_time_from_system()
		TelegraphKey.set_needle(Config.NEEDLE_DEFLECTION)

func on_practice_key_release(press_duration: float) -> void:
	TelegraphKey.set_needle(0.0)
	if GameState.current_state != GameState.State.PRACTICE:
		return
	if press_duration < Config.DEBOUNCE_TIME:
		return

	current_sequence += "." if Rhythm.on_release(press_duration) else "-"

	var now := Time.get_unix_time_from_system()
	last_element_time = now
	GameState.cursor_visible = true
	GameState.cursor_timer = now

func check_practice_morse_input() -> void:
	if current_sequence.is_empty() or GameState.current_state != GameState.State.PRACTICE:
		return

	if _consume_key_command(true):
		return

	current_sequence = Rhythm.settle(current_sequence, Morse.encode(GameState.practice_letter))
	var decoded := Morse.decode(current_sequence)
	if decoded.is_empty():
		Rhythm.on_misread(current_sequence, Morse.encode(GameState.practice_letter))
		letter_decoded.emit("?", false)
		current_sequence = ""
		if GameState.practice_mode == "ear":
			GameState.practice_errors += 1
			_practice_result(false)
		return

	letter_decoded.emit(decoded, decoded == GameState.practice_letter)
	if decoded == GameState.practice_letter:
		GameState.practice_letter_color = "green"
		GameState.practice_completed += 1
		GameState.practice_next_letter_time = Time.get_unix_time_from_system() + {"free": 0.3, "ear": 1.2}.get(GameState.practice_mode, 0.75)
		_practice_result(true)
	else:
		GameState.practice_letter_color = "red"
		GameState.practice_errors += 1
		GameState.error_time = Time.get_unix_time_from_system()
		Rhythm.on_misread(current_sequence, Morse.encode(GameState.practice_letter))
		_practice_result(false)

	current_sequence = ""

func _consume_key_command(practice: bool) -> bool:
	var command: String = {Morse.HH: "clear", Morse.SK: "back", Morse.AS: "ether"}.get(current_sequence, "")
	if practice and command.is_empty():
		command = {"-...-": "next", ".-.-.": "replay"}.get(current_sequence, "")
	if command.is_empty():
		return false
	current_sequence = ""
	key_command.emit(command)
	return true

func clear_practice_input() -> void:
	if GameState.current_state != GameState.State.PRACTICE:
		return
	current_sequence = ""
	if GameState.practice_letter_color == "red":
		GameState.practice_letter_color = "white"

func check_practice_timeouts() -> void:
	if GameState.current_state != GameState.State.PRACTICE:
		return

	var now := Time.get_unix_time_from_system()

	if not current_sequence.is_empty() and last_element_time >= 0.0:
		if now - last_element_time >= Rhythm.letter_gap():
			check_practice_morse_input()
			if GameState.current_state != GameState.State.PRACTICE:
				return
			last_element_time = now

	if GameState.practice_next_letter_time >= 0.0 and now >= GameState.practice_next_letter_time:
		_generate_practice_letter()
		GameState.practice_next_letter_time = -1.0
