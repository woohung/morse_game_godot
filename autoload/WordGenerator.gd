extends Node
## Ported from morse_game/src/core/word_generator.py — network/IT themed words.

var easy_words: Array[String] = [
	"WIFI", "LAN", "WAN", "VPN", "DNS", "FTP", "HTTP", "TCP",
	"UDP", "IP", "MAC", "PING", "PORT", "HOST", "NODE", "LINK",
	"DATA", "PACK", "BYTE", "BITS", "MODE", "SYNC", "AUTH",
	"KEY", "API", "WEB", "MAIL", "CHAT", "CALL", "SAFE", "LOCK",
	"PASS", "USER", "ROOT", "LOAD", "FAST", "SLOW", "HIGH",
	"LOW", "LOSS", "FAIL", "CACHE",
	"DISK", "SIZE", "FREE", "USED", "HELP", "INFO", "NOTE",
	"WARN", "OK", "YES", "NO", "NEW", "OLD", "HOT", "ON", "OFF",
	"HUB", "FIRE", "WALL", "GATE", "WIRE",
	"CHIP", "CARD", "SLOT", "RACK", "CASE", "FAN", "LED",
	"SSH", "TEL", "RDP", "VNC", "LIVE", "REAL", "TIME",
	"WORD", "SIGN", "OUT", "EXIT",
	"TEAM", "WORK",
	"AI", "ML", "AR", "VR", "UX", "UI", "QA", "CI",
	"CD", "DEV", "OPS", "IT", "HR", "CEO", "CTO", "CFO",
	"FAQ", "STOP", "RUN", "END", "QUIT",
]

var hard_words: Array[String] = [
	"HTTPS", "SMTP", "POP3", "IMAP", "SOAP", "JSON",
	"CODE", "TEST", "DEMO", "SWITCH", "BRIDGE", "MODEM",
	"RADIO", "FIBER", "COPPER", "MOUSE", "SCREEN", "TOUCH",
	"DOCKER", "KUBE", "NODE", "POD", "SCALE",
	"BALANCE", "HEALTH", "CHECK", "MONITOR", "TRACE",
	"DEBUG", "BUILD", "DEPLOY", "PUSH", "PULL", "MERGE",
	"BRANCH", "TAG", "RELEASE", "PATCH", "UPDATE",
	"UPGRADE", "MIGRATE",
	"SPEED", "LATENCY", "DELAY", "JITTER", "RETRY", "BACKUP",
	"RESTORE", "MEMORY", "SPACE", "TOTAL",
	"SIGNAL", "WAVE", "SATELLITE",
	"TOKEN", "HASH", "CERT", "CLOUD", "EDGE", "CORE", "BACK",
	"FRONT", "ACCESS", "REMOVE", "CREATE", "DELETE", "MODIFY",
	"SERVER", "CLIENT", "SYSTEM", "NETWORK",
	"SCRIPT", "CONFIG", "STATUS", "ACTIVE", "PASSIVE",
	"STATIC", "DYNAMIC", "PUBLIC", "PRIVATE", "VIRTUAL",
	"DIGITAL", "ANALOG", "BINARY", "DECIMAL",
	"FORMAT", "ENCRYPT", "DECRYPT", "COMPRESS",
	"EXPAND", "IMPORT", "EXPORT", "STREAM", "DOWNLOAD",
	"UPLOAD", "ONLINE", "OFFLINE", "REMOTE", "LOCAL",
	"GLOBAL", "REGION", "ZONE", "CLUSTER", "WORKER",
	"MASTER", "SLAVE", "PRIMARY", "SECOND",
]

var used_words: Array[String] = []
var difficulty := "easy"

## NOVICE moves up as it goes well: at level 1 about half the words have 5
## letters, at level 2 about half have 6 (GameController decides the level).
var novice_level := 0
var novice_longer: Array = [[], [], []]   # per level: the longer words it adds
const LONGER_CHANCE := 0.5

func _ready() -> void:
	var all_words := easy_words + hard_words
	novice_longer[1] = all_words.filter(func(w): return w.length() == 5)
	novice_longer[2] = all_words.filter(func(w): return w.length() == 6)
	easy_words = easy_words.filter(func(w): return w.length() <= 4)
	hard_words = hard_words.filter(func(w): return w.length() <= 6)
	var path := ProjectSettings.globalize_path(USER_TELEGRAM_PATH)
	if not FileAccess.file_exists(path) and not DirAccess.dir_exists_absolute(path):
		return
	var problem := load_custom_telegrams()
	if not problem.is_empty():
		var message := "Cannot start Morse BBS.\n%s\nFix telegrams.json and restart the game." % problem
		printerr(message)
		if DisplayServer.get_name() != "headless":
			OS.alert(message, "Morse BBS: Telegram configuration error")
		get_tree().quit(TELEGRAM_CONFIG_EXIT_CODE)

func set_difficulty(new_difficulty: String) -> void:
	if new_difficulty in ["easy", "hard"]:
		difficulty = new_difficulty
		used_words.clear()

func get_random_word() -> String:
	var word_list: Array = easy_words if difficulty == "easy" else hard_words
	if difficulty == "easy" and novice_level > 0 and randf() < LONGER_CHANCE:
		word_list = novice_longer[novice_level]
	var available := word_list.filter(func(w): return not used_words.has(w))

	if available.is_empty():
		used_words.clear()
		available = word_list.duplicate()

	var word: String = available[randi() % available.size()]
	used_words.append(word)

	if used_words.size() > 20:
		used_words = used_words.slice(used_words.size() - 10)

	return word

func reset() -> void:
	used_words.clear()
	novice_level = 0

# ---------------------------------------------------------------- TELEGRAMS mode
const USER_TELEGRAM_PATH := "user://telegrams.json"
const TELEGRAM_CONFIG_EXIT_CODE := 78  # Permanent config error; kiosk_pi.sh must not relaunch.
const FEATURED_CHANCE := 1.0 / 3.0
const UNCOLLECTED_CHANCE := 0.75

var _custom_telegrams: Array = []
var _featured_ids := {}
var telegram: Array = []                 # [year, source, text] being keyed
var telegram_words: PackedStringArray = []
var telegram_index := -1                  # word being keyed
var _telegrams_used: Array = []

func load_custom_telegrams(path := USER_TELEGRAM_PATH) -> String:
	_custom_telegrams.clear()
	_featured_ids.clear()
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return "Cannot open %s: %s." % [path, error_string(FileAccess.get_open_error())]
	var json := JSON.new()
	if json.parse(file.get_as_text()) != OK:
		return "%s, line %d: %s" % [path, json.get_error_line() + 1, json.get_error_message()]
	if not (json.data is Array):
		return "%s: expected an array of telegrams." % path
	var entries: Array = json.data
	var seen := {}
	for i in entries.size():
		var entry = entries[i]
		if not (entry is Dictionary):
			push_warning("%s entry %d: expected an object" % [path, i + 1])
			continue
		var number = entry.get("id")
		var text = entry.get("text")
		var featured = entry.get("featured", false)
		if not (number is String) or number.length() != 2 or not number.is_valid_int() \
				or number.begins_with("+") or number.begins_with("-") or seen.has(number):
			push_warning("%s entry %d: expected a unique two-digit id" % [path, i + 1])
			continue
		if not (text is String) or not _valid_telegram_text(text) or not (featured is bool):
			push_warning("%s entry %d: invalid text or featured flag" % [path, i + 1])
			continue
		seen[number] = true
		var msg := ["----", "CUSTOM / " + number, text]
		_custom_telegrams.append(msg)
		if featured:
			_featured_ids[HighScores.telegram_id(msg)] = true
	if _custom_telegrams.is_empty():
		return "%s: no valid telegrams." % path
	return ""

func _valid_telegram_text(text: String) -> bool:
	if text.is_empty() or text != text.to_upper() or text != text.strip_edges() or text.contains("  "):
		return false
	for c in text:
		if c != " " and Morse.encode(c).is_empty():
			return false
	return true

func telegram_count() -> int:
	return Radio.HISTORIC_TRAFFIC.size() + _custom_telegrams.size()

func collected_telegram_count(nickname: String) -> int:
	var have := HighScores.archive_of(nickname)
	var count := 0
	for msg in Radio.HISTORIC_TRAFFIC + _custom_telegrams:
		if have.has(HighScores.telegram_id(msg)):
			count += 1
	return count

func start_telegrams() -> void:
	_telegrams_used.clear()
	_pick_telegram()

func _pick_telegram() -> void:
	var all: Array = Radio.HISTORIC_TRAFFIC + _custom_telegrams
	var pool: Array = all.filter(func(m): return not _telegrams_used.has(m))
	if pool.is_empty():
		_telegrams_used.clear()
		pool = all
	var featured := pool.filter(func(m): return _featured_ids.has(HighScores.telegram_id(m)))
	if not featured.is_empty() and randf() < FEATURED_CHANCE:
		telegram = featured.pick_random()
	else:
		var have := HighScores.archive_of(GameState.nickname)
		var fresh := pool.filter(func(m): return not have.has(HighScores.telegram_id(m)))
		telegram = fresh.pick_random() if not fresh.is_empty() and randf() < UNCOLLECTED_CHANCE else pool.pick_random()
	_telegrams_used.append(telegram)
	telegram_words = String(telegram[2]).split(" ", false)
	telegram_index = -1

## True once the last word of the current telegram has been dealt with.
func telegram_finished() -> bool:
	return telegram_index >= telegram_words.size() - 1

## The next word, starting a new telegram after the last one's done.
func next_telegram_word() -> String:
	if telegram_finished():
		_pick_telegram()
	telegram_index += 1
	return telegram_words[telegram_index]
