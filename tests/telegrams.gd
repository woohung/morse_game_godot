extends SceneTree
## Run with an isolated profile, without a user telegram file by default.

var failures := 0

func _initialize() -> void:
	_run.call_deferred()

func check(ok: bool, what: String) -> void:
	if ok:
		print("ok   ", what)
	else:
		failures += 1
		printerr("FAIL ", what)

func _run() -> void:
	var words := root.get_node("Words")
	var radio := root.get_node("Radio")
	var records := root.get_node("HighScores")
	var game := root.get_node("GameState")
	game.nickname = "TEST"
	var original: Array = radio.HISTORIC_TRAFFIC.duplicate(true)
	var custom_id := "---- CUSTOM / 01"
	var expected := 1 if "--expect-custom" in OS.get_cmdline_user_args() else 0
	check(words.telegram_count() == original.size() + expected, "startup loads the expected catalog")
	var initial := rotation(words, records)
	check(initial.size() == words.telegram_count(), "no telegram repeats before the pool is exhausted")
	check(initial.has(custom_id) == bool(expected), "only load custom messages when configured")
	for msg in original:
		check(initial.get(records.telegram_id(msg)) == msg[2], "original message unchanged: " + records.telegram_id(msg))

	var path := "user://catalog-test-%d.json" % OS.get_process_id()
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		check(false, "temporary catalog can be opened")
		quit(1)
		return
	file.store_string(JSON.stringify([
		{"id": "01", "text": "TEST MESSAGE", "featured": true},
		{"id": "01", "text": "DUPLICATE"},
		{"id": "02", "text": "lowercase"},
		{"id": "03", "text": "TWO  SPACES"},
		{"id": "04", "text": "UNSUPPORTED ☃"},
		{"id": "05", "text": "WRONG FLAG", "featured": 1},
		{"id": "+1", "text": "WRONG ID"},
	]))
	file.close()
	check(words.load_custom_telegrams(path).is_empty(), "valid entry survives invalid neighbors")
	var catalog := rotation(words, records)
	check(catalog.size() == original.size() + 1 and catalog.get(custom_id) == "TEST MESSAGE", "rotation includes the valid entry once")
	check(radio.HISTORIC_TRAFFIC == original, "background ether catalog is unchanged")
	seed(19)
	var picks := 0
	for i in 900:
		words.start_telegrams()
		if records.telegram_id(words.telegram) == custom_id:
			picks += 1
	check(picks > 230 and picks < 440, "featured telegram is picked about one time in three")
	var saved := [records.telegram_id(original[0]), custom_id, "retired id"]
	records.archive["test"] = saved
	check(words.collected_telegram_count("TEST") == 2, "archive counts only available messages")
	file = FileAccess.open(path, FileAccess.WRITE)
	file.store_string("[")
	file.close()
	var problem: String = words.load_custom_telegrams(path)
	check(problem.contains(path) and problem.contains("line 1"), "malformed JSON reports file and line")
	check(words.collected_telegram_count("TEST") == 1 and records.archive_of("TEST") == saved, "unavailable entries remain in the archive")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
	check(words.load_custom_telegrams(path).contains("Cannot open"), "unreadable file has an actionable error")
	quit(1 if failures else 0)

func rotation(words: Node, records: Node) -> Dictionary:
	var result := {}
	words.start_telegrams()
	for i in words.telegram_count():
		words.next_telegram_word()
		result[records.telegram_id(words.telegram)] = words.telegram[2]
		while not words.telegram_finished():
			words.next_telegram_word()
	return result
