extends SceneTree
## Headless check of the Morse alphabet used for navigation and callsigns:
##   godot --headless --path . --script tests/key_navigation.gd

var failures := 0

func check(cond: bool, what: String) -> void:
	if cond:
		print("ok   ", what)
	else:
		failures += 1
		printerr("FAIL ", what)

func _initialize() -> void:
	_run.call_deferred()

func _run() -> void:
	var morse := root.get_node("Morse")
	# Menu: ... START, .-. SCHOOL, .-.. LOG; letters also feed the easter egg.
	check(morse.decode("...") == "S", "menu ... = S")
	check(morse.decode(".-.") == "R", "menu .-. = R")
	check(morse.decode(".-..") == "L", "menu .-.. = L")
	check(morse.decode("---..") == "8", "egg 8")
	# Class select: -. N, -..- X, - T, -... B.
	check(morse.decode("-.") == "N", "class -. = N")
	check(morse.decode("-..-") == "X", "class -..- = X")
	check(morse.decode("-") == "T", "class - = T")
	check(morse.decode("-...") == "B", "class -... = B")
	# Callsign service codes match their patterns; letters/digits encode.
	check(morse.encode("A") == ".-", "callsign A encodes")
	check(morse.decode("-....-") == "-", "callsign hyphen decodes")
	# Station log: - next table, -... menu. Radio school: SK, BT, AR.
	check(morse.decode("-...-") == "", "BT is a service code")
	check(morse.decode("...-.-") == "", "SK is a service code")
	check(morse.decode("........") == "", "HH (delete) is a service code")
	check(morse.decode(".-.-.") == "", "AR is a service code, not a period")
	check(morse.decode(".-.-.-") == ".", "period remains decodable")
	# Everything the callsign screen accepts must be in the Morse table.
	const ALLOWED := "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-"
	var all_encode := true
	for i in ALLOWED.length():
		if morse.encode(ALLOWED[i]).is_empty():
			all_encode = false
	check(all_encode, "every allowed callsign character encodes")

	await _check_menu(morse)
	if current_scene != null:
		await _check_single_key(morse, false)
		await _check_single_key(morse, true)
	quit(1 if failures > 0 else 0)

func _check_menu(morse: Node) -> void:
	if change_scene_to_file("res://scenes/Main.tscn") != OK:
		check(false, "main scene loads")
		return
	await scene_changed
	await process_frame
	var main := current_scene.get_node("Crt/Screen/Main")
	var game := root.get_node("GameState")
	var key := root.get_node("TelegraphKey")
	for code in ["88", "OUTATIME"]:
		await _key_word(main, key, morse, code)
		check(main.easter_egg.is_playing() and main.easter_egg.trigger == code, "original hidden command still works: " + code)
		main.easter_egg.start_time -= main.easter_egg.MIN_SHOW + 0.1
		_key_marks(key, ".")
		check(not main.easter_egg.is_playing() and main.menu_sequence.is_empty(), "skipping gives control back without a leftover dot")
	await _key_word(main, key, morse, "CQ")
	check(game.current_state == game.State.MAIN_MENU and not main.easter_egg.is_playing(), "no new hidden command")
	await _pattern(main, key, ".-..", false)
	check(game.current_state == game.State.HIGH_SCORES, "keyed L opens log")
	_key_marks(key, ".")
	check(main.menu_sequence == ".", "pending marks are available before decoding")
	key.key_down.emit()
	_keyboard(main, KEY_ESCAPE, true)
	_keyboard(main, KEY_ESCAPE, false)
	key.key_up.emit(0.49)
	check(game.current_state == game.State.MAIN_MENU and main.menu_sequence.is_empty() and not main.key_is_down, "leaving a screen drops pending and held marks")
	var hotkey := InputEventKey.new()
	hotkey.keycode = KEY_S
	hotkey.unicode = "s".unicode_at(0)
	hotkey.pressed = true
	main.get_viewport().push_input(hotkey)
	check(game.current_state == game.State.DIFFICULTY_SELECT, "keyboard S still opens class select")
	_keyboard(main, KEY_ESCAPE, true)
	_keyboard(main, KEY_ESCAPE, false)

func _check_single_key(morse: Node, space: bool) -> void:
	var main := current_scene.get_node("Crt/Screen/Main")
	var game := root.get_node("GameState")
	var controller := root.get_node("Controller")
	var radio := root.get_node("Radio")
	var key := root.get_node("TelegraphKey")
	var records := root.get_node("HighScores")
	var scores: Dictionary = records.scores.duplicate(true)
	var archive: Dictionary = records.archive.duplicate(true)
	var ether: bool = radio.enable_ether
	_key_marks(key, ".")
	_key_marks(key, ".......")
	await _settle_letter(main)
	check(game.current_state == game.State.MAIN_MENU and main.menu_decoded.is_empty(), "HH clears pending menu input")
	await _pattern(main, key, ".-...", space)
	check(radio.enable_ether != ether, "AS toggles menu ether")
	await _pattern(main, key, "...", space)
	await process_frame
	await process_frame
	await _pattern(main, key, "...-.-", space)
	check(game.current_state == game.State.MAIN_MENU, "SK returns from class select")
	for class_key in ("T" if space else "NXT"):
		await _pattern(main, key, "...", space)
		await process_frame
		await process_frame
		check(game.current_state == game.State.DIFFICULTY_SELECT, "S enters class select")
		await _pattern(main, key, morse.encode(class_key), space)
		await create_timer(main.STAMP_SECONDS + 0.05).timeout
		check(game.current_state == game.State.NICKNAME_INPUT and game.difficulty == {"N": "easy", "X": "hard", "T": "telegram"}[class_key], "selected license reaches callsign")
		if class_key != "T":
			await _pattern(main, key, "...-.-", space)
			check(game.current_state == game.State.MAIN_MENU, "SK cancels callsign entry")
	await _pattern(main, key, ".-.-.", space)
	await _pattern(main, key, "........", space)
	check(game.current_state == game.State.NICKNAME_INPUT and game.nickname_input.is_empty(), "empty AR and HH are harmless")
	await _key_word(main, key, morse, "TEST-X", space)
	await _pattern(main, key, "........", space, not space)
	await _key_word(main, key, morse, "A", space)
	check(game.nickname_input == "TEST-A", "HH deletes exactly one callsign character")
	await _key_word(main, key, morse, "1234567890123", space)
	check(game.nickname_input == "TEST-A123456789", "keyed callsign stops at 15 characters")
	await _pattern(main, key, ".-.-.", space)
	await create_timer(main.SIGN_SECONDS + main.SIGN_HOLD + 0.05).timeout
	check(game.current_state == game.State.READY, "AR signs and opens key check")
	for duration in [0.12, 0.49, 0.12]:
		_mark(main, key, duration, space)
	check(game.current_state == game.State.PLAYING and controller.current_sequence.is_empty(), "tap starts shift without leaking a dot")
	game.current_word = "ME"
	game.letter_colors.assign(["white", "white"])
	await _pattern(main, key, "--", space)
	check(game.current_letter_index == 1, "ordinary M is received as a letter")
	await _pattern(main, key, "-", space)
	await _pattern(main, key, "........", space)
	check(game.current_letter_index == 1 and game.letter_colors[1] == "white" and game.total_errors == 1, "HH clears current error marker without rewinding")
	await _pattern(main, key, ".-...", space)
	check(radio.enable_ether == ether and game.total_errors == 1, "AS toggles shift ether without a scoring error")
	await _pattern(main, key, "...-.-", space, not space)
	check(game.current_state == game.State.PLAYING and main.abort_armed_until > Time.get_unix_time_from_system(), "first SK arms abort")
	main.abort_armed_until = 0.0
	await _pattern(main, key, "...-.-", space)
	check(game.current_state == game.State.PLAYING, "expired SK must be armed again")
	await _pattern(main, key, "...-.-", space)
	check(game.current_state == game.State.MAIN_MENU and records.scores == scores and records.archive == archive, "second SK aborts without changing records")
	await _key_word(main, key, morse, "R", space)
	for mode in ["free", "ear", "koch"]:
		await _pattern(main, key, "-...-", space)
		check(game.practice_mode == mode, "BT selects " + mode)
		if mode == "ear":
			await _pattern(main, key, ".-.-.", space)
			await _pattern(main, key, "........", space)
			check(game.practice_errors == 0 and game.practice_misses == 0, "AR and HH do not count as ear-mode misses")
	await _pattern(main, key, "...-.-", space)
	check(game.current_state == game.State.MAIN_MENU and radio.enable_ether == ether, "SK leaves school and restores ether")
	controller.start_new_game()
	for duration in [0.12, 0.49, 0.12]:
		_mark(main, key, duration, space)
	game.time_remaining = 0.0
	await process_frame
	await process_frame
	check(game.current_state == game.State.SHIFT_END, "shift time elapses into end screen")
	game.shift_end_time -= root.get_node("Config").SHIFT_END_SKIP_AFTER
	_mark(main, key, 0.49, space)
	check(game.current_state == game.State.GAME_OVER and not main.key_is_down, "skip press does not leak into QSL")
	_mark(main, key, 2.1, space)
	check(game.current_state == game.State.GAME_OVER, "QSL input waits for the card")
	game.qsl_shown_time -= main.QSL_KEY_DELAY
	_mark(main, key, 2.1, space)
	check(game.current_state == game.State.HIGH_SCORES, "QSL long hold opens log")
	var table: String = game.high_score_difficulty
	await _pattern(main, key, "-", space)
	check(game.high_score_difficulty != table, "dash cycles journal tables")
	await _pattern(main, key, "...-.-", space)
	check(game.current_state == game.State.MAIN_MENU and records.scores == scores and records.archive == archive, "one-key route returns from log without writing test scores")
	for phase in 3:
		controller.start_new_game()
		for i in phase:
			_mark(main, key, 0.12 if i == 0 else 0.49, space)
		check(game.connection_phase == phase, "key check reaches phase %d" % phase)
		_mark(main, key, 2.1, space)
		check(game.current_state == game.State.MAIN_MENU and not main.key_is_down and key.needle == 0.0, "long hold exits key check phase %d" % phase)
	for duration in [0.12, 0.49]:
		game.change_state(game.State.GAME_OVER)
		game.qsl_shown_time -= main.QSL_KEY_DELAY
		_mark(main, key, duration, space)
		check(game.current_state == (game.State.READY if duration < 0.3 else game.State.MAIN_MENU), "QSL dot retries and dash returns")
	if not space:
		controller.start_new_game()
		for duration in [0.12, 0.49, 0.12]:
			_mark(main, key, duration, false)
		key.key_down.emit()
		_keyboard(main, KEY_ESCAPE, true)
		_keyboard(main, KEY_ESCAPE, false)
		check(game.current_state == game.State.PLAYING, "one keyboard Escape only arms abort")
		_keyboard(main, KEY_ESCAPE, true)
		_keyboard(main, KEY_ESCAPE, false)
		key.key_up.emit(0.49)
		check(game.current_state == game.State.MAIN_MENU and main.menu_sequence.is_empty() and not main.key_is_down, "double Escape aborts and discards a held mark")

func _mark(main: Node, key: Node, duration: float, space: bool) -> void:
	if space:
		_space_mark(main, duration)
	else:
		key.key_down.emit()
		key.key_up.emit(duration)

func _pattern(main: Node, key: Node, pattern: String, space: bool, real_time := false) -> void:
	var controller := root.get_node("Controller")
	var game := root.get_node("GameState")
	if real_time:
		for symbol in pattern:
			var held := 0.16 if symbol == "." else 0.48
			key.key_down.emit()
			await create_timer(held).timeout
			key.key_up.emit(held)
			await create_timer(0.16).timeout
		await create_timer(root.get_node("Rhythm").letter_gap()).timeout
	else:
		for symbol in pattern:
			_mark(main, key, 0.12 if symbol == "." else 0.49, space)
		if game.current_state in [game.State.PLAYING, game.State.PRACTICE]:
			controller.last_element_time -= 2.0
		else:
			main.menu_last_element -= 2.0
	await process_frame
	await process_frame

func _key_word(main: Node, key: Node, morse: Node, word: String, use_space := false) -> void:
	for letter in word:
		var marks: String = morse.encode(letter)
		if use_space:
			for mark in marks:
				_space_mark(main, 0.12 if mark == "." else 0.49)
		else:
			_key_marks(key, marks)
		await _settle_letter(main)

func _keyboard(main: Node, code: Key, pressed: bool) -> void:
	var event := InputEventKey.new()
	event.keycode = code
	event.pressed = pressed
	main.get_viewport().push_input(event)

func _space_mark(main: Node, duration: float) -> void:
	_keyboard(main, KEY_SPACE, true)
	main.space_press_time -= duration
	_keyboard(main, KEY_SPACE, false)

func _key_marks(key: Node, marks: String) -> void:
	for mark in marks:
		key.key_down.emit()
		key.key_up.emit(0.12 if mark == "." else 0.49)

func _settle_letter(main: Node) -> void:
	main.menu_last_element -= 2.0
	await process_frame
	await process_frame
