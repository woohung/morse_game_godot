extends Control
## Ported from morse_game/src/ui/renderer.py + src/input/event_handler.py.
## Draws the whole BBS terminal as a fixed character grid (draw_char per cell)
## so alignment is exact regardless of which font is loaded, then dispatches
## keyboard input the same way the original pygame event handler did.

## Grid cell size comes from the font (see _apply_font): font_size is picked
## so a cell is TARGET_CHAR_W wide, which keeps the grid at 80+ columns in the
## 1024x768 viewport whatever monospace font is in fonts/terminal.ttf.
const FONT_PATH := "res://fonts/terminal.ttf"
const TARGET_CHAR_W := 12
const LINE_GAP := 2
## Current word: letters drawn this many times larger than the grid font,
## each centered in a slot wide enough for the longest Morse hint under it.
const WORD_SCALE := 2
const WORD_SLOT_COLS := 7
const ALLOWED_NICK_CHARS := "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"

const Logo := preload("res://scripts/MorseBbsLogo.gd")
const PODCAST_WORDMARK: Texture2D = preload("res://assets/donasdoshlo-wordmark.png")
const PODCAST_QR: Texture2D = preload("res://assets/donasdoshlo-qr.svg")
const EasterEggScript := preload("res://scripts/EasterEgg.gd")
const PaperTapeScript := preload("res://scripts/PaperTape.gd")
## VGA palette the BBS art is drawn for (index 0 is left transparent).
const VGA := [
	Color8(0, 0, 0), Color8(170, 0, 0), Color8(0, 170, 0), Color8(170, 85, 0),
	Color8(0, 0, 170), Color8(170, 0, 170), Color8(0, 170, 170), Color8(170, 170, 170),
	Color8(85, 85, 85), Color8(255, 85, 85), Color8(85, 255, 85), Color8(255, 255, 85),
	Color8(85, 85, 255), Color8(255, 85, 255), Color8(85, 255, 255), Color8(255, 255, 255),
]

var font: Font
var font_size := 20
var CHAR_W := 12
var CHAR_H := 22
var cols := 80
var rows := 25
var offset_x := 0.0
var offset_y := 0.0

var space_pressed := false
var space_press_time := 0.0
var telegraph_pressed := false
const LONG_KEY_HOLD := 2.0
var easter_egg: Control
var tape: Control
var tape_state := -1
var quitting := false
## The key needs time to send a second complete prosign.
const ABORT_CONFIRM_SECONDS := 2.5
const KEY_ABORT_CONFIRM_SECONDS := 10.0
var abort_armed_until := 0.0
var abort_by_morse := false

## Canvas the drawing helpers draw into: Main itself for the static grid,
## `dynamic` for the parts of a screen that change while it's shown.
var _ci: CanvasItem = self
var dynamic: Control
var last_dynamic_key: Array = []
var grid_vp: SubViewport
var static_canvas: Control
var backdrop: TextureRect
var screen_renders_pending := 0

## Rendering is cached in three layers (all inside the game's SubViewport,
## see scenes/Main.tscn, which itself only re-renders when asked):
##  - static grid: frame, labels, logo. Drawn by _draw_static into its own
##    SubViewport (grid_vp), shown by `backdrop` as one texture. Rebuilt only
##    when _frame_key() changes (a rebuild costs ~25 ms of GDScript on the Pi,
##    so there's no periodic refresh: anything shown must be in the key).
##  - dynamic layer: timers, score, the word, the Morse being keyed.
##    Rebuilt when _dynamic_key() changes; a few rows, so it's cheap.
##  - tape / easter egg: animate every frame while shown.
## The Pi's GPU then mostly redraws one texture + a few hundred quads.
var last_frame_key: Array = []
var redraws := 0

## Morse keyed on the main menu is decoded into menu_decoded; ending it with
## one of EASTER_EGG_CODES (88 mph / the DeLorean's plate) starts EasterEgg.
const EASTER_EGG_CODES := ["88", "OUTATIME"]
const MENU_MORSE_IDLE_CLEAR := 4.0
var menu_sequence := ""
var menu_decoded := ""
var menu_last_element := -1.0
## The screen the unfinished sequence and the current press belong to; a
## screen change drops the sequence and ignores the press's release.
var key_command_state := -1
var key_press_state := -1

## Main menu layout (grid rows). Under the logo and a separator, the
## station's duty sheet (rows 17-23); the ether monitor fills the rows from
## ETHER_ROW down to the status bar.
const ORDERS_TOP_ROW := 17
const ORDERS_ROWS := 7
const ETHER_ROW := 25

## Ether monitor: what the receiver "copies" from Radio's distant stations,
## letter by letter in step with the audio, plus an S-meter on the ether bus.
const ETHER_LOG_SIZE := 8
const S_METER_HZ := 15.0
var receptions: Array[Dictionary] = []
var s_meter := 0.0
var s_meter_level := 0
var s_meter_next := 0.0
## The megohmmeter needle keys along with the stations the receiver hears,
## on the main menu only; everywhere else the game drives it.
var menu_needle := false
## Receiver dial: the pointer (0..1 across 7.000-7.040 MHz) stays where the
## receiver is tuned, now and then nudged a little as if the operator
## touched the knob. Stations heard show as marks inside the passband.
var dial_pos := 0.55
var dial_target := 0.55
var dial_next_retune := 0.0
## How lit the receiver is, 0..1: it fades out over RX_COOL_SECONDS when
## muted (tubes cooling down) and warms up over RX_WARM_SECONDS.
var rx_glow := 1.0
const RX_COOL_SECONDS := 1.5
const RX_WARM_SECONDS := 0.8
## Teleprinter: when the paper last fed up a line (for the scroll). Each
## reception remembers how much of it is printed ("printed").
var line_fed_at := -INF
const LINE_FEED_SECONDS := 0.25
const RETUNE_EVERY := Vector2(45.0, 90.0)
const PASSBAND := 0.34          # of the scale: what the receiver hears
## ENTER on the license: the examiner signs it (the pen stroke drawn over
## SIGN_SECONDS with a pen scratch in step), then the shift starts after
## SIGN_HOLD. sign_start < 0 when nobody is signing.
const SIGN_SECONDS := 1.8
const SIGN_HOLD := 0.6
var sign_start := -1.0
var sign_path := PackedVector3Array()   # x, y (signature units), pen down 1/0
var sign_origin := Vector2.ZERO          # where the signature line starts
var sign_size := Vector2.ZERO
## License class select: the chosen card lifts off the desk and the others
## settle and dim, eased over CARD_LIFT_SECONDS (card_lift 0..1 per card).
## ENTER stamps it APPROVED (stamp_start >= 0 meanwhile) and after
## STAMP_SECONDS the license goes in for the callsign.
const CARD_LIFT_SECONDS := 0.14
const CARD_LIFT_PX := 10.0
const STAMP_SECONDS := 0.8
const STAMP_DROP_SECONDS := 0.09
var card_lift := [1.0, 0.0, 0.0]
var stamp_start := -1.0
var stamp_class := ""
## The chosen card's sample word is sent in Morse (Radio.play_cw at
## SAMPLE_WPM), each letter and its code inked red while it sounds.
## sample_for: the card it was last sent for (-1: none yet).
const SAMPLE_WPM := 12.0
const SAMPLE_DELAY := 0.3
const SAMPLE_WORDS := {"easy": "MAIL", "hard": "SERVER", "telegram": "CQD"}
var sample_for := -1
var sample_start := -INF
## The telegraph key (or SPACE) is down right now: the key drawing on the
## key check and the TX lamp follow it.
var key_is_down := false
## Transmission log, a sheet in a teleprinter (_log_lines): a line per
## word, or per telegram in TELEGRAMS mode, where each word sent is typed
## onto the telegram's line and its status at the end. What changed on the
## newest line types out from log_typed_from, LOG_TYPE_CPS characters a
## second from log_typed_at; a new line first feeds the sheet up
## (LOG_FEED_SECONDS from log_fed_at). log_seen / log_text_seen: the lines
## and the newest line's text as last seen; log_struck: the column typed up
## to, for the typebar strikes.
const LOG_TYPE_CPS := 45.0
const LOG_FEED_SECONDS := 0.25
var log_seen := 0
var log_text_seen := ""
var log_typed_from := 0
var log_typed_at := -INF
var log_fed_at := -INF
var log_struck := 0
## END OF SHIFT: a typewriter clatters while the QSL card is written.
var qsl_typing_next := 0.0
## QSL card: slides out of the printer over QSL_SLIDE_SECONDS, and the
## rubber stamp comes down at QSL_STAMP_AT, in step with sounds/qsl_out.wav
## (printer for ~1 s, the stamp's thud at 1.22 s).
const QSL_SLIDE_SECONDS := 0.8
const QSL_STAMP_AT := 1.13
## The card is drawn once into its own SubViewport (card_vp) and slides as
## one texture (card_view): redrawing it every frame of the slide costs more
## than a frame on the Pi. CARD_MARGIN leaves room for the paper's shadow.
## The stamp comes down on the dynamic layer, once the card has stopped.
const CARD_MARGIN := 16.0
var card_vp: SubViewport
var card_canvas: Control
var card_view: TextureRect
var last_card_key: Array = []
var qsl_verdict_now: Array = []
## The stand is played by one visitor after another: a screen left alone
## (a QSL card, the log, a half-typed license, the radio school) goes back
## to the menu after IDLE_RETURN_SECONDS without a key or keyboard press.
## Not the menu itself, a shift (it ends by itself) or the easter egg.
const IDLE_RETURN_SECONDS := 90.0
var last_input_time := 0.0
## Modem lamps in the status bar (TX / RX / CD), drawn on the dynamic layer
## at the column the status bar leaves for them (-1: no room).
const STATUS_LEDS := "TX  RX  CD  "
var status_led_col := -1

func _ready() -> void:
	paper_grain = _make_paper_grain()
	grid_vp = SubViewport.new()
	grid_vp.disable_3d = true
	grid_vp.render_target_update_mode = SubViewport.UPDATE_ONCE
	static_canvas = Control.new()
	static_canvas.draw.connect(_draw_static)
	grid_vp.add_child(static_canvas)
	add_child(grid_vp)
	backdrop = TextureRect.new()
	backdrop.mouse_filter = Control.MOUSE_FILTER_IGNORE
	backdrop.texture = grid_vp.get_texture()
	add_child(backdrop)
	card_vp = SubViewport.new()
	card_vp.disable_3d = true
	card_vp.transparent_bg = true
	card_vp.render_target_update_mode = SubViewport.UPDATE_ONCE
	card_canvas = Control.new()
	card_canvas.draw.connect(_draw_card_layer)
	card_vp.add_child(card_canvas)
	add_child(card_vp)
	card_view = TextureRect.new()
	card_view.mouse_filter = Control.MOUSE_FILTER_IGNORE
	card_view.texture = card_vp.get_texture()
	card_view.visible = false
	add_child(card_view)
	_apply_font(_load_font())
	dynamic = _layer()
	dynamic.draw.connect(_draw_dynamic)
	tape = PaperTapeScript.new()
	tape.main = self
	tape.visible = false
	add_child(tape)
	easter_egg = EasterEggScript.new()
	easter_egg.main = self
	add_child(easter_egg)
	Controller.letter_decoded.connect(_on_letter_decoded)
	Controller.key_command.connect(_on_keyed_game_command)
	GameState.state_changed.connect(_on_input_state_changed)
	get_viewport().size_changed.connect(recompute_grid)
	TelegraphKey.key_down.connect(_on_telegraph_down)
	TelegraphKey.key_up.connect(_on_telegraph_up)
	Radio.transmission_started.connect(_on_transmission)
	Rhythm.speed_changed.connect(_on_speed_changed)
	# Fullscreen is the stand (kiosk_pi.sh): nothing here uses the mouse, so
	# keep the pointer off the screen.
	if DisplayServer.window_get_mode() == DisplayServer.WINDOW_MODE_FULLSCREEN:
		Input.mouse_mode = Input.MOUSE_MODE_HIDDEN
	GameState.change_state(GameState.State.MAIN_MENU)

func _layer() -> Control:
	var c := Control.new()
	c.mouse_filter = Control.MOUSE_FILTER_IGNORE
	c.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(c)
	return c

func _load_font() -> Font:
	if ResourceLoader.exists(FONT_PATH):
		return load(FONT_PATH)
	return ThemeDB.fallback_font

func _apply_font(f: Font) -> void:
	if f == null or f.get_char_size(ord("M"), 16).x <= 0.0:
		f = ThemeDB.fallback_font
	font = f
	var advance_at_16 := font.get_char_size(ord("M"), 16).x
	font_size = maxi(8, roundi(16.0 * TARGET_CHAR_W / advance_at_16))
	CHAR_W = ceili(font.get_char_size(ord("M"), font_size).x)
	CHAR_H = ceili(font.get_height(font_size)) + LINE_GAP
	recompute_grid()

func recompute_grid() -> void:
	var vp := get_viewport_rect().size
	cols = maxi(80, int(vp.x / CHAR_W))
	rows = maxi(25, int(vp.y / CHAR_H))
	offset_x = (vp.x - cols * CHAR_W) / 2.0
	offset_y = (vp.y - rows * CHAR_H) / 2.0
	grid_vp.size = Vector2i(vp)
	static_canvas.size = vp
	backdrop.size = vp

func _process(delta: float) -> void:
	_update_key_commands()
	var glow_target := 1.0 if Radio.enable_ether else 0.0
	rx_glow = move_toward(rx_glow, glow_target, delta / (RX_WARM_SECONDS if glow_target > rx_glow else RX_COOL_SECONDS))
	_update_s_meter()
	_update_menu_needle()
	_update_signing()
	_update_license_select(delta)
	_update_qsl_typing()
	_place_tape()
	var card_moving := _place_qsl_card()
	Controller.check_timeouts(delta)
	_return_when_idle()
	_update_log_typing()  # after check_timeouts, which logs most words
	GameState.update_cursor(Time.get_unix_time_from_system())
	if GameState.bonus_time_received >= 0.0 and Time.get_unix_time_from_system() - GameState.bonus_time_received > 2.0:
		GameState.bonus_time_received = -1.0
	var key := _frame_key()
	var dkey := _dynamic_key()
	var changed := false
	if key != last_frame_key:
		last_frame_key = key
		redraws += 1
		static_canvas.queue_redraw()
		grid_vp.render_target_update_mode = SubViewport.UPDATE_ONCE
		# The grid texture may land a frame after the screen samples it, so
		# render the screen for two frames after a grid change.
		screen_renders_pending = 2
	if dkey != last_dynamic_key or changed:
		last_dynamic_key = dkey
		dynamic.queue_redraw()
		changed = true
	if changed or card_moving or screen_renders_pending > 0 or tape.visible or easter_egg.is_playing():
		screen_renders_pending = maxi(screen_renders_pending - 1, 0)
		_render_frame()

func _return_when_idle() -> void:
	var now := Time.get_ticks_msec() / 1000.0
	var st := GameState.current_state
	if st in [GameState.State.MAIN_MENU, GameState.State.PLAYING, GameState.State.SHIFT_END] \
			or easter_egg.is_playing() or _signing() or key_is_down:
		last_input_time = now
		return
	if now - last_input_time < IDLE_RETURN_SECONDS:
		return
	if st == GameState.State.PRACTICE:
		Controller.leave_practice()
	GameState.change_state(GameState.State.MAIN_MENU)

## Re-render the game's SubViewport this frame (it's UPDATE_ONCE otherwise).
func _render_frame() -> void:
	var vp := get_viewport()
	if vp is SubViewport:
		vp.render_target_update_mode = SubViewport.UPDATE_ONCE

## What the static grid of the current screen shows that can change, at
## the precision it's shown with (e.g. the clock to the minute).
func _frame_key() -> Array:
	var gs := GameState
	var st := gs.current_state
	var key: Array = [st, cols, rows, font_size, easter_egg.is_playing(),
		Time.get_time_string_from_system().substr(0, 5), TelegraphKey.is_online()]
	match st:
		GameState.State.MAIN_MENU:
			key.append(gs.selected_menu_index)
		GameState.State.DIFFICULTY_SELECT:
			key.append(gs.selected_difficulty_index)
			for v in card_lift:
				key.append(roundi(v * 20.0))
			key.append(mini(int(_stamp_elapsed() * 60.0), 60) if stamp_start >= 0.0 else -1)
			key.append(_sample_letter())
		GameState.State.NICKNAME_INPUT:
			key.append_array([gs.nickname_input, gs.cursor_visible])
		GameState.State.READY:
			key.append_array([gs.connection_phase, gs.key_check_text, gs.key_check_ok, gs.nickname,
				int(Time.get_unix_time_from_system() * 2), key_is_down])
		GameState.State.PLAYING, GameState.State.SHIFT_END:
			key.append_array([gs.nickname, gs.difficulty, gs.mode])
		GameState.State.PRACTICE:
			key.append_array([gs.practice_level, gs.practice_mode])
		GameState.State.HIGH_SCORES:
			key.append(gs.high_score_difficulty)
	return key

## Same for the dynamic layer (_draw_dynamic): timers, score, the word,
## the Morse being keyed, the neon flicker slot.
func _dynamic_key() -> Array:
	var gs := GameState
	var st := gs.current_state
	var key: Array = [st, cols, rows, key_is_down, _rx_active(), status_led_col,
		st == GameState.State.GAME_OVER and _qsl_elapsed() < QSL_SLIDE_SECONDS]
	match st:
		GameState.State.GAME_OVER:
			var since_stamp := _qsl_elapsed() - QSL_STAMP_AT
			key.append(mini(int(since_stamp * 60.0), 6) if since_stamp >= 0.0 else -1)
		GameState.State.MAIN_MENU:
			key.append_array([menu_sequence, menu_decoded, _blink(), Radio.enable_ether,
				roundi(s_meter * 4.0), roundi(dial_pos * 200.0), _ether_lines(), _stations_on_dial(),
				_line_feed_step(), roundi(rx_glow * 30.0)])
		GameState.State.PLAYING:
			key.append_array([int(gs.time_remaining), snappedf(gs.get_word_time_remaining(), 0.1),
				gs.words_completed, gs.total_errors, gs.nickname, gs.current_word,
				gs.letter_colors.duplicate(), gs.current_letter_index,
				gs.bonus_time_received >= 0.0, gs.bonus_amount,
				gs.transmission_log.size(), gs.streak_count,
				Time.get_ticks_msec() / FLICKER_STEP_MS, _abort_armed(), _telegram_banner_on(),
				roundi(gs.speed_wpm), _speed_banner_on(), gs.bonus_total, _level_banner_on(),
				Words.telegram_index, Words.telegram, _log_feed_step(), log_text_seen,
				mini(_log_typed_chars(), log_text_seen.length())])
		GameState.State.SHIFT_END:
			var t := Time.get_unix_time_from_system() - gs.shift_end_time
			key.append_array([mini(int(t * 12), 30), int(t * 4), t >= Config.SHIFT_END_SKIP_AFTER])
		GameState.State.DIFFICULTY_SELECT, GameState.State.HIGH_SCORES:
			key.append(menu_sequence)
		GameState.State.NICKNAME_INPUT:
			key.append_array([_sign_revealed(), menu_sequence])
		GameState.State.PRACTICE:
			key.append_array([gs.practice_letter, gs.practice_letter_color, gs.practice_completed,
				gs.practice_errors, Time.get_ticks_msec() / FLICKER_STEP_MS, gs.practice_level,
				gs.practice_mode, gs.practice_queue.duplicate(), gs.practice_revealed,
				_new_letter_banner_on(), _speed_banner_on()])
	return key

func _draw_dynamic() -> void:
	if easter_egg.is_playing():
		return
	_ci = dynamic
	match GameState.current_state:
		GameState.State.MAIN_MENU:
			_draw_menu_dynamic()
		GameState.State.PLAYING:
			_draw_game_dynamic()
		GameState.State.SHIFT_END:
			_draw_game_dynamic()
			_draw_shift_end()
		GameState.State.PRACTICE:
			_draw_practice_dynamic()
		GameState.State.DIFFICULTY_SELECT, GameState.State.HIGH_SCORES:
			_draw_menu_morse(rows - 5)
		GameState.State.NICKNAME_INPUT:
			_draw_signature()
			if not _signing():
				draw_text_at(3, rows - 6, "MORSE INPUT:", Config.COLORS.hint)
				_draw_command_marks(17, rows - 6, menu_sequence, Config.COLORS.morse)
		GameState.State.GAME_OVER:
			_draw_qsl_stamp(_qsl_card_rect())
	_draw_status_leds()
	_ci = self

# ---------------------------------------------------------------- grid helpers

func draw_char_at(col: int, row: int, ch: String, color: Color) -> void:
	if ch == "" or ch == " ":
		return
	var cell := Vector2(offset_x + col * CHAR_W, offset_y + row * CHAR_H)
	if _draw_box_char(cell, ch, color):
		return
	_draw_glyph_centered(cell + Vector2(CHAR_W, CHAR_H) / 2.0, ch, font_size, color)

## Draws ch with its advance box centered on `center` (snapped to whole pixels
## so pixel fonts stay crisp). Centering per glyph means even a proportional
## fallback font sits evenly in the grid instead of hugging the left edge.
## `ci` lets EasterEgg draw through the same helpers onto its own canvas.
func _draw_glyph_centered(center: Vector2, ch: String, size: int, color: Color, ci: CanvasItem = null) -> void:
	var w := font.get_char_size(ord(ch), size).x
	var pos := Vector2(
		roundf(center.x - w / 2.0),
		roundf(center.y - font.get_height(size) / 2.0 + font.get_ascent(size))
	)
	(ci if ci else _ci).draw_char(font, pos, ch, size, color)

## Box-drawing characters and the block cursor are drawn as geometry, so the
## frame joins seamlessly cell to cell whatever font is loaded.
## Each entry: [left, right, up, down] arms, 2 = double line, 1 = single.
const BOX_ARMS := {
	"═": [2, 2, 0, 0], "║": [0, 0, 2, 2], "─": [1, 1, 0, 0],
	"╔": [0, 2, 0, 2], "╗": [2, 0, 0, 2], "╚": [0, 2, 2, 0], "╝": [2, 0, 2, 0],
	"╠": [0, 2, 2, 2], "╣": [2, 0, 2, 2],
}
const LINE_W := 2.0
const DOUBLE_GAP := 3.0

func _draw_box_char(cell: Vector2, ch: String, color: Color) -> bool:
	if ch == "█":
		_ci.draw_rect(Rect2(cell + Vector2(1, 2), Vector2(CHAR_W - 2, CHAR_H - 4)), color)
		return true
	if not BOX_ARMS.has(ch):
		return false
	var a: Array = BOX_ARMS[ch]
	var left: int = a[0]
	var right: int = a[1]
	var up: int = a[2]
	var down: int = a[3]
	var c := (cell + Vector2(CHAR_W, CHAR_H) / 2.0).floor()
	var x0 := cell.x
	var x1 := cell.x + CHAR_W
	var y0 := cell.y
	var y1 := cell.y + CHAR_H
	var d := DOUBLE_GAP
	if left == 1 or right == 1:
		_hline(x0 if left else c.x, x1 if right else c.x, c.y, color)
	if up == 0 and down == 0:
		if left == 2 or right == 2:
			_hline(x0, x1, c.y - d, color)
			_hline(x0, x1, c.y + d, color)
		return true
	if left == 0 and right == 0:
		_vline(c.x - d, y0, y1, color)
		_vline(c.x + d, y0, y1, color)
		return true
	# Corners and tees: double lines meeting at a junction. The side with no
	# horizontal arm gets an unbroken outer vertical; the other vertical and
	# the horizontals stop at the inner corner, as in CP437.
	var h := 1.0 if right else -1.0
	if up and down:
		_vline(c.x - h * d, y0, y1, color)
		_vline(c.x + h * d, y0, c.y - d, color)
		_vline(c.x + h * d, c.y + d, y1, color)
		var hx_end := x1 if right else x0
		_hline(c.x + h * d, hx_end, c.y - d, color)
		_hline(c.x + h * d, hx_end, c.y + d, color)
		return true
	var v := 1.0 if down else -1.0
	var hx := x1 if right else x0
	var vy := y1 if down else y0
	_hline(c.x - h * d, hx, c.y - v * d, color)
	_hline(c.x + h * d, hx, c.y + v * d, color)
	_vline(c.x - h * d, c.y - v * d, vy, color)
	_vline(c.x + h * d, c.y + v * d, vy, color)
	return true

func _hline(xa: float, xb: float, y: float, color: Color) -> void:
	var x := minf(xa, xb) - LINE_W / 2.0
	_ci.draw_rect(Rect2(x, y - LINE_W / 2.0, absf(xb - xa) + LINE_W, LINE_W), color)

func _vline(x: float, ya: float, yb: float, color: Color) -> void:
	var y := minf(ya, yb) - LINE_W / 2.0
	_ci.draw_rect(Rect2(x - LINE_W / 2.0, y, LINE_W, absf(yb - ya) + LINE_W), color)

func draw_row(row: int, text: String, color: Color) -> void:
	for i in text.length():
		draw_char_at(i, row, text[i], color)

## Left-aligned row with a one-column gap after the border.
func fmt(content: String) -> String:
	var w := cols - 3
	var c := content
	if c.length() > w:
		c = c.substr(0, w)
	else:
		c += " ".repeat(w - c.length())
	return "║ " + c + "║"

func center_row(content: String) -> String:
	var w := cols - 2
	var c := content
	if c.length() > w:
		c = c.substr(0, w)
	var pad_total := w - c.length()
	var pad_left := pad_total / 2
	var pad_right_n := pad_total - pad_left
	return "║" + " ".repeat(pad_left) + c + " ".repeat(pad_right_n) + "║"

func pad_right(s: String, width: int) -> String:
	if s.length() >= width:
		return s.substr(0, width)
	return s + " ".repeat(width - s.length())

func border_top() -> String:
	return "╔" + "═".repeat(cols - 2) + "╗"

func border_bottom() -> String:
	return "╚" + "═".repeat(cols - 2) + "╝"

func sep_heavy() -> String:
	return "╠" + "═".repeat(cols - 2) + "╣"

func sep_light() -> String:
	return "╠" + "─".repeat(cols - 2) + "╣"

func empty_row_str() -> String:
	return fmt("")

func _fill_blank(from_row: int) -> void:
	var r := from_row
	while r <= rows - 3:
		draw_row(r, empty_row_str(), Config.COLORS.border)
		r += 1

func draw_status_bar(footer := "") -> void:
	var status_row := rows - 2
	var time_str := Time.get_time_string_from_system().substr(0, 5)
	var key_str := "KEY ONLINE" if TelegraphKey.is_online() else "KEY OFFLINE"
	var prefix := "MORSE BBS | CONNECTED | ANSI-BBS | 9600 BAUD | %s |" % key_str
	var avail := cols - 4 - prefix.length() - time_str.length()
	var content := prefix + " ".repeat(maxi(0, avail)) + time_str
	var pad := avail - STATUS_LEDS.length() - 2
	status_led_col = -1
	if pad >= 1:
		content = prefix + " ".repeat(pad) + STATUS_LEDS + "  " + time_str
		status_led_col = 2 + prefix.length() + pad
	if footer.is_empty():
		draw_row(status_row - 1, sep_heavy(), Config.COLORS.border)
	else:
		draw_row(status_row - 1, fmt(footer), Config.COLORS.hint)
	_ci.draw_rect(Rect2(offset_x, offset_y + status_row * CHAR_H, cols * CHAR_W, CHAR_H), Config.COLORS.status_bg)
	draw_row(status_row, fmt(content), Config.COLORS.status_text)
	draw_row(status_row + 1, border_bottom(), Config.COLORS.border)

## Morse is drawn as geometry, not font glyphs: in CP437-style fonts '-' sits
## high and '.' sits on the baseline, so ".-" reads like ".‾". Here a dot is a
## u x u square and a dash 3u x u, both on the row's centerline, gaps of u.
func _morse_width(seq: String, u: float) -> float:
	if seq.is_empty():
		return 0.0
	var w := u * (seq.length() - 1)
	for ch in seq:
		w += u * 3.0 if ch == "-" else u
	return w

func _draw_morse(left_x: float, center_y: float, seq: String, u: float, color: Color) -> void:
	var x := roundf(left_x)
	var y := roundf(center_y - u / 2.0)
	for ch in seq:
		var w := u * 3.0 if ch == "-" else u
		_ci.draw_rect(Rect2(x, y, w, u), color)
		x += w + u

const HINT_MORSE_UNIT := 5.0
const CHART_MORSE_UNIT := 4.0

# ---------------------------------------------------------------- dispatch

func _draw_static() -> void:
	_ci = static_canvas
	_draw_static_screen()
	_ci = self

func _draw_static_screen() -> void:
	_ci.draw_rect(Rect2(Vector2.ZERO, size), Config.COLORS.background)
	if easter_egg.is_playing():
		return  # it covers the whole screen; skip the menu underneath
	for r in range(1, rows - 1):
		draw_row(r, empty_row_str(), Config.COLORS.border)
	var state := GameState.current_state
	if state == GameState.State.MAIN_MENU:
		_draw_main_menu()
	elif state == GameState.State.DIFFICULTY_SELECT:
		_draw_difficulty_select()
	elif state == GameState.State.NICKNAME_INPUT:
		_draw_nickname_input()
	elif state == GameState.State.READY:
		_draw_ready_screen()
	elif state == GameState.State.PLAYING or state == GameState.State.SHIFT_END:
		_draw_game_screen()
	elif state == GameState.State.PRACTICE:
		_draw_practice_screen()
	elif state == GameState.State.GAME_OVER:
		_draw_game_over()
	elif state == GameState.State.HIGH_SCORES:
		_draw_high_scores()

# ---------------------------------------------------------------- screens

## Fit the ANSI key and title as one artwork, without stretching the cells.
func _draw_logo(area: Rect2) -> void:
	var art_size := Vector2(Logo.ROWS[0][0].length() * CHAR_W, Logo.ROWS.size() * CHAR_H)
	var art_scale := minf(1.0, minf(area.size.x / art_size.x, area.size.y / art_size.y))
	var origin := (area.get_center() - art_size * art_scale / 2.0).round()
	_ci.draw_set_transform(origin, 0.0, Vector2.ONE * art_scale)
	for r in Logo.ROWS.size():
		var glyphs: String = Logo.ROWS[r][0]
		var fg: String = Logo.ROWS[r][1]
		var bg: String = Logo.ROWS[r][2]
		for i in glyphs.length():
			var cell := Vector2(i * CHAR_W, r * CHAR_H)
			var b := int(bg[i])
			if b != 0:
				_ci.draw_rect(Rect2(cell, Vector2(CHAR_W, CHAR_H)), VGA[b])
			var ch := glyphs[i]
			var f := ("0x" + fg[i]).hex_to_int()
			var color: Color = Config.COLORS.background if f == 0 else VGA[f]
			if ch == "█":
				_ci.draw_rect(Rect2(cell, Vector2(CHAR_W, CHAR_H)), color)
			elif ch == "▀":
				_ci.draw_rect(Rect2(cell, Vector2(CHAR_W, CHAR_H / 2)), color)
			elif ch == "▄":
				_ci.draw_rect(Rect2(cell + Vector2(0, CHAR_H / 2), Vector2(CHAR_W, CHAR_H - CHAR_H / 2)), color)
	_ci.draw_set_transform(Vector2.ZERO)


func _draw_podcast_card(left: float, center_y: float) -> float:
	const PADDING := 16.0
	const GAP := 8.0
	var qr_size := PODCAST_QR.get_size()
	var title_height := roundf(qr_size.x * PODCAST_WORDMARK.get_height() / PODCAST_WORDMARK.get_width())
	var card_size := Vector2(qr_size.x, title_height + GAP + qr_size.y) + Vector2.ONE * 2.0 * PADDING
	var card := Rect2(Vector2(left, roundf(center_y - card_size.y / 2.0)), card_size)
	_draw_paper(card)
	var content := card.position + Vector2.ONE * PADDING
	_ci.draw_texture_rect(PODCAST_WORDMARK, Rect2(content, Vector2(qr_size.x, title_height)), false)
	_ci.draw_texture_rect(PODCAST_QR, Rect2(content + Vector2(0, title_height + GAP), qr_size), false)
	return card.end.x

func _draw_main_menu() -> void:
	draw_row(0, border_top(), Config.COLORS.border)
	draw_row(1, fmt("MORSE CODE TERMINAL V1.0 - ESTABLISHED CONNECTION"), Config.COLORS.title)
	var node := "NODE 1 - CP/M 2.2 - 64KB"
	draw_text_at(cols - 2 - node.length(), 1, node, Config.COLORS.hint)
	draw_row(2, sep_heavy(), Config.COLORS.border)
	const ART_TOP_ROW := 3
	var art_top := offset_y + ART_TOP_ROW * CHAR_H
	var art_height := (ORDERS_TOP_ROW - 1 - ART_TOP_ROW) * CHAR_H
	var art_left := _draw_podcast_card(offset_x + 2 * CHAR_W + 4, art_top + art_height / 2.0) + 2 * CHAR_W
	var art_right := offset_x + (cols - 2) * CHAR_W
	_draw_logo(Rect2(art_left, art_top, art_right - art_left, art_height))
	draw_row(ORDERS_TOP_ROW - 1, sep_light(), Config.COLORS.border)
	draw_row(ETHER_ROW - 1, fmt(""), Config.COLORS.border)
	draw_status_bar("HH ........ CLEAR INPUT   AS .-... ETHER")
	_draw_duty_sheet()

## The menu as the station's duty sheet: one typed form across the screen.
## Header, then two columns under a rule - ORDERS (the choices,
## "[X] START SHIFT ...... S", the selected one ticked in red) and RECORDS
## (the best operator of each class, "- OPEN -" if nobody played it) - and a
## footer line explaining the selected order.
func _draw_duty_sheet() -> void:
	var top := offset_y + ORDERS_TOP_ROW * CHAR_H + 2
	var r := Rect2(offset_x + 2 * CHAR_W + 4, top, (cols - 4) * CHAR_W - 8, ORDERS_ROWS * CHAR_H - 4)
	_draw_paper(r)
	var small := font_size
	var adv := font.get_char_size(ord("M"), small).x
	var left := r.position.x + 18
	var right := r.end.x - 18
	var mid := r.position.x + 42 * adv
	var row_y := func(i: int) -> float: return top + (i + 0.5) * CHAR_H - 1
	# header
	var y: float = row_y.call(0)
	var hx := _ink_text(left, y, "LINKMEETUP#9", small, INK_RED)
	_ink_text(hx + adv, y, "TELEGRAPH STATION - DUTY SHEET", small, INK)
	var date := Time.get_date_dict_from_system()
	var d := "%02d.%02d.%d" % [date.day, date.month, date.year]
	_ink_text(right - d.length() * adv, y, d, small, Color(INK, 0.6))
	_ci.draw_rect(Rect2(left, y + 11, right - left, 1), Color(INK, 0.45))
	# column heads and the rule between the columns
	y = row_y.call(1)
	_ink_text(left, y, "ORDERS", small, Color(INK, 0.55))
	_ink_text(mid + adv, y, "RECORDS", small, Color(INK, 0.55))
	_ci.draw_rect(Rect2(mid - adv / 2.0, y - CHAR_H / 2.0 + 2, 1, 5 * CHAR_H - 4), Color(INK, 0.35))
	# orders
	for i in GameState.menu_options.size():
		var o: Dictionary = GameState.menu_options[i]
		var ly: float = row_y.call(i + 2)
		var selected := i == GameState.selected_menu_index
		var ink := INK if selected else Color(INK, 0.6)
		var x := _ink_text(left, ly, "[", small, ink)
		x = _ink_text(x, ly, "X" if selected else " ", small, INK_RED)
		x = _ink_text(x, ly, "] ", small, ink)
		var label_end := _ink_text(x, ly, String(o["text"]), small, ink)
		var key_x := mid - 3 * adv
		var dots := int((key_x - label_end - adv) / adv)
		_ink_text(label_end + adv / 2.0, ly, ".".repeat(maxi(0, dots)), small, Color(INK, 0.3))
		var code := Morse.encode(String(o["key"]))
		_ink_text(key_x - code.length() * adv - adv, ly, code, small, Color(INK, 0.5))
		_ink_text(key_x, ly, String(o["key"]), small, INK_RED)
	# records
	for i in HighScores.TABLES.size():
		var cls: String = HighScores.TABLES[i]
		var ly: float = row_y.call(i + 2)
		var cx := mid + adv
		_ink_text(cx, ly, GameState.class_name_of(cls), small, Color(INK, 0.6))
		var best := HighScores.best_per_operator(cls, 1)
		if best.is_empty():
			_ink_text(cx + 13 * adv, ly, "- OPEN -", small, Color(INK, 0.4))
			continue
		var b: Dictionary = best[0]
		_ink_text(cx + 13 * adv, ly, String(b["nickname"]).to_upper().substr(0, 10), small, INK_BLUE)
		var w := ("%d TELEGR." if cls == "telegram" else "%d WORDS") % HighScores.points(b)
		_ink_text(right - w.length() * adv, ly, w, small, INK)
	# footer: what the selected order does
	y = row_y.call(6)
	_ci.draw_rect(Rect2(left, y - 12, right - left, 1), Color(INK, 0.45))
	var o_sel: Dictionary = GameState.menu_options[GameState.selected_menu_index]
	_ink_text(left, y, "> " + String(o_sel["note"]), small, Color(INK, 0.65))
	var key_hint := "KEY: ... START  .-. SCHOOL  .-.. LOG"
	_ink_text(right - key_hint.length() * adv, y, key_hint, small, Color(INK, 0.5))


func _draw_difficulty_select() -> void:
	draw_row(0, border_top(), Config.COLORS.border)
	draw_row(1, fmt("START SHIFT - CHOOSE YOUR LICENSE CLASS"), Config.COLORS.title)
	draw_row(2, sep_heavy(), Config.COLORS.border)
	var action := GameState.get_selected_menu_action()
	draw_row(rows - 4, fmt("KEY: -. NOVICE  -..- EXTRA  - TELEGRAPHER  ...-.- / -... MENU"), Config.COLORS.hint)
	draw_status_bar()
	var card_cols := (cols - 10) / 3
	for i in 3:
		var cls: String = ["easy", "hard", "telegram"][i]
		var selected := action == cls
		var lift: float = smoothstep(0.0, 1.0, card_lift[i])
		var r := Rect2(offset_x + (3 + i * (card_cols + 2)) * CHAR_W, offset_y + 4 * CHAR_H, card_cols * CHAR_W, 18 * CHAR_H)
		r.position.y -= CARD_LIFT_PX * lift
		_draw_license_card(r, cls, selected)
		if lift < 1.0:
			_ci.draw_rect(r, Color(Config.COLORS.background, 0.45 * (1.0 - lift)))
		if selected and stamp_start >= 0.0:
			_draw_stamp(Vector2(r.get_center().x, r.position.y + r.size.y * 0.8), "APPROVED")

func _draw_license_card(r: Rect2, cls: String, selected: bool) -> void:
	var st: Dictionary = Config.DIFFICULTY_SETTINGS[cls]
	var small := font_size
	var adv := font.get_char_size(ord("M"), small).x
	_draw_paper(r)
	if selected:
		_ci.draw_rect(r.grow(3), Config.COLORS.border, false, 2.0)
	var left := r.position.x + 18
	var cx := r.get_center().x
	var y := r.position.y + 30
	_ink_text(left, y, GameState.class_name_of(cls), roundi(small * 1.5), INK_RED)
	var hk := "[%s]" % {"easy": "N", "hard": "X", "telegram": "T"}[cls]
	_ink_text(r.end.x - 18 - hk.length() * adv, y, hk, small, INK_RED)
	y += 28
	# who it's for, as a question the visitor answers for themselves
	var sub: String = {"easy": "NEVER TRIED MORSE?", "hard": "KNOW THE CODE?", "telegram": "LOVE HISTORY?"}[cls]
	_ink_text(left, y, sub, small, Color(INK, 0.75))
	var class_code := Morse.encode({"easy": "N", "hard": "X", "telegram": "T"}[cls])
	_ink_text(r.end.x - 18 - class_code.length() * adv, y, class_code, small, Color(INK, 0.55))
	_ci.draw_rect(Rect2(left, y + 14, r.size.x - 36, 1), Color(INK, 0.4))
	# a sample, the way this class sees it; the chosen card sends it
	var wy := y + 52
	if cls == "telegram":
		_ink_text_centered(cx, wy - 22, "1912  TITANIC", small, INK_RED)
		wy += 6
	var word: String = SAMPLE_WORDS[cls]
	var playing := _sample_letter() if selected else -1
	var slot := 40.0  # with codes shown, wide enough that long ones (C, Q) don't touch
	if cls != "hard":
		for k in word.length():
			slot = maxf(slot, _morse_width(Morse.encode(word[k]), 4.0) + 14.0)
		slot = minf(slot, (r.size.x - 36.0) / word.length())
	var start := cx - word.length() * slot / 2.0
	for k in word.length():
		var lx := start + (k + 0.5) * slot
		var ink := INK_RED if k == playing else INK
		_draw_glyph_centered(Vector2(lx, wy), word[k], small * 2, ink)
		if cls != "hard":
			var code := Morse.encode(word[k])
			_draw_morse(lx - _morse_width(code, 4.0) / 2.0, wy + 26, code, 4.0, INK_RED if k == playing else INK_BLUE)
	# the rules: the same rows on every card, to compare across
	y = wy + 64
	var label_w := 8 * adv
	var rules: Array = [
		["HINTS", "AFTER A MISS" if cls == "hard" else "ALWAYS", INK_AMBER if cls == "hard" else INK_GREEN],
		["YOU KEY", {"easy": "SHORT WORDS", "hard": "WORDS UP TO 6", "telegram": "WHOLE MESSAGES"}[cls], INK],
		["SHIFT", "%ds" % int(st["game_duration"]), INK],
		["BONUS", "%d CLEAN +%ds" % [int(st["streak_bonus_every_words"]), int(st["streak_bonus_amount"])], INK],
		["SCORE", "TELEGRAMS" if cls == "telegram" else "WORDS", INK],
	]
	for rule: Array in rules:
		_ink_text(left, y, rule[0], small, Color(INK, 0.5))
		_ink_text(left + label_w, y, rule[1], small, rule[2])
		y += CHAR_H
	if cls == "telegram":
		_ink_text(left + label_w, y - 4, "%d ERRORS MAX EACH" % Controller.TELEGRAM_MAX_ERRORS, small - 3, Color(INK, 0.55))
	if selected and stamp_start < 0.0:
		_ink_text_centered(cx, r.end.y - 30, "ENTER TO SIGN IN", small, INK_GREEN)

## The letter of the chosen card's sample sounding now (-1: none yet or
## done), in
## Radio._render_cw's timing: a dot 1 unit, a dash 3, 1 between elements,
## 3 between letters.
func _sample_letter() -> int:
	var cls := GameState.get_selected_menu_action()
	if not SAMPLE_WORDS.has(cls):
		return -1
	var t := Time.get_ticks_msec() / 1000.0 - sample_start
	if t < 0.0:
		return -1
	var unit := 1.2 / SAMPLE_WPM
	var word: String = SAMPLE_WORDS[cls]
	for k in word.length():
		var code := Morse.encode(word[k])
		var length := (code.count("-") * 3 + code.count(".") + code.length() - 1) * unit
		var gap := 3 * unit if k < word.length() - 1 else 0.0
		if t < length + gap:
			return k  # held through the gap, so it doesn't blink between letters
		t -= length + gap
	return -1

func _update_license_select(delta: float) -> void:
	if GameState.current_state != GameState.State.DIFFICULTY_SELECT:
		card_lift = [1.0, 0.0, 0.0]  # the select opens on the first card
		stamp_start = -1.0
		if sample_for >= 0:
			Radio.stop_cw()  # left mid-sample (ESC): it doesn't follow to the menu
			sample_for = -1
		return
	for i in card_lift.size():
		var target := 1.0 if i == GameState.selected_difficulty_index else 0.0
		card_lift[i] = move_toward(card_lift[i], target, delta / CARD_LIFT_SECONDS)
	if sample_for != GameState.selected_difficulty_index and stamp_start < 0.0:
		sample_for = GameState.selected_difficulty_index
		sample_start = Time.get_ticks_msec() / 1000.0 + SAMPLE_DELAY
		Radio.play_cw(SAMPLE_WORDS[GameState.get_selected_menu_action()], SAMPLE_WPM, SAMPLE_DELAY)
	if stamp_start >= 0.0 and _stamp_elapsed() >= STAMP_SECONDS:
		stamp_start = -1.0
		Radio.paper_in()
		GameState.mode = "telegram" if stamp_class == "telegram" else "words"
		GameState.set_difficulty(stamp_class)
		GameState.change_state(GameState.State.NICKNAME_INPUT)

func _stamp_elapsed() -> float:
	return Time.get_ticks_msec() / 1000.0 - stamp_start

## A rubber stamp coming down on the card: big and faint as it drops, then
## pressed in red at a slant, with a double frame, like a clerk's stamp.
func _draw_stamp(center: Vector2, text: String) -> void:
	var t := clampf(_stamp_elapsed() / STAMP_DROP_SECONDS, 0.0, 1.0)
	var k := lerpf(1.8, 1.0, t * t)
	var ink := Color(INK_RED, 0.25 + 0.6 * t)
	var big := roundi(font_size * 1.6)
	var w := text.length() * font.get_char_size(ord("M"), big).x
	var box := Rect2(-w / 2.0 - 12, -big * 0.8, w + 24, big * 1.6)
	_ci.draw_set_transform(center, deg_to_rad(-12.0), Vector2(k, k))
	_ci.draw_rect(box, ink, false, 3.0)
	_ci.draw_rect(box.grow(-5), ink, false, 1.0)
	_ink_text_centered(0.0, 0.0, text, big, ink)
	_ci.draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)

## Callsign entry as an operator license being filled in: a paper card with
## the station, class and date printed, the callsign typed into its field.
## A callsign that's played before renews the license (their best shown).
func _draw_nickname_input() -> void:
	draw_row(0, border_top(), Config.COLORS.border)
	draw_row(1, fmt("OPERATOR LICENSE - ENTER YOUR CALLSIGN"), Config.COLORS.title)
	draw_row(2, sep_heavy(), Config.COLORS.border)
	draw_row(rows - 5, fmt("KEY OR TYPE YOUR CALLSIGN - UP TO 15 CHARACTERS"), Config.COLORS.hint)
	draw_row(rows - 4, fmt("AR .-.-. CONFIRM   HH ........ DELETE LAST   SK ...-.- MENU"), Config.COLORS.hint)
	draw_status_bar()
	var r := Rect2(offset_x + 10 * CHAR_W, offset_y + 4 * CHAR_H, (cols - 20) * CHAR_W, 15 * CHAR_H)
	_draw_paper(r)
	var small := font_size
	var left := r.position.x + 36
	var y := r.position.y + 36
	_ink_text_centered(r.get_center().x, y, "AMATEUR RADIO OPERATOR LICENSE", roundi(small * 1.5), INK_RED)
	y += 30
	_ink_text_centered(r.get_center().x, y, "ISSUED BY LINKMEETUP#9 BBS - TELEGRAPH LINE 1", small, Color(INK, 0.7))
	y += 26
	_ci.draw_rect(Rect2(left, y, r.size.x - 72, 2), Color(INK, 0.4))
	var date := Time.get_date_dict_from_system()
	y += 30
	_ink_text(left, y, "CLASS: %s" % GameState.class_name_of(GameState.difficulty), small, INK)
	_ink_text(r.end.x - 36 - 18 * font.get_char_size(ord("M"), small).x, y, "DATE: %02d.%02d.%d" % [date.day, date.month, date.year], small, INK)
	y += 54
	var after := _ink_text(left, y, "CALLSIGN: ", small, INK)
	var field_w := r.end.x - 36 - after
	_ci.draw_rect(Rect2(after, y + 22, field_w, 2), Color(INK, 0.6))
	var typed := GameState.nickname_input
	var end_x := _ink_text(after + 8, y, typed, small * 2, INK_BLUE)
	if GameState.cursor_visible:
		_ci.draw_rect(Rect2(end_x + 4, y - 16, font.get_char_size(ord("M"), small * 2).x * 0.6, 32), Color(INK_BLUE, 0.8))
	y += 35
	# the key's alphabet: every letter, digit and the hyphen with its code
	_draw_callsign_table(left, y + 4, r.size.x - 72)
	y += 4 * (small - 2)
	var call := typed.strip_edges()
	var best := HighScores.best_for(call, GameState.difficulty) if not call.is_empty() else {}
	if not call.is_empty() and HighScores.has_played(call):
		_ink_text(left, y, "RENEWAL - WELCOME BACK, %s" % call, small - 4, INK_GREEN)
		if best.is_empty():
			_ink_text(left, y + 19, "FIRST SHIFT IN %s CLASS - GOOD LUCK!" % GameState.class_name_of(GameState.difficulty), small - 4, INK_GREEN)
		else:
			_ink_text(left, y + 19, "YOUR BEST IN THIS CLASS: %d %s. BEAT IT!" % [HighScores.points(best),
				"TELEGRAMS" if GameState.mode == "telegram" else "WORDS"], small - 4, INK_GREEN)
		if GameState.mode == "telegram":
			_ink_text(left, y + 38, "TELEGRAM ARCHIVE: %d OF %d COLLECTED" % [Words.collected_telegram_count(call), Words.telegram_count()], small - 4, INK_BLUE)
	var sig_x := _ink_text(left, r.end.y - 12, "SIGNATURE OF EXAMINER:  ", small, Color(INK, 0.5))
	_ink_text(sig_x, r.end.y - 12, "____________________", small, Color(INK, 0.5))
	var adv := font.get_char_size(ord("M"), small).x
	sign_origin = Vector2(sig_x, r.end.y - 12 + small * 0.35)
	sign_size = Vector2(21.0 * adv, small * 0.75)

## A compact A-Z, 0-9 and hyphen table with the code for each, so the callsign
## can be keyed without knowing Morse by heart.
func _draw_callsign_table(x: float, y: float, width: float) -> void:
	var small := font_size - 4
	var adv := font.get_char_size(ord("M"), small).x
	var letters := "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-"
	var per_row := [10, 10, 10, 7]
	var i := 0
	for row in per_row.size():
		var count: int = per_row[row]
		var col_w := width / count
		for col in count:
			var c := letters[i]
			i += 1
			var ex := x + col * col_w
			var ey := y + row * (small + 2)
			_ink_text(ex, ey, c, small, INK)
			_ink_text(ex + adv * 1.6, ey, Morse.encode(c), small, Color(INK, 0.65))

# ---------------------------------------------------------------- signature

## The examiner's signature, "S. Morse", the same every time: the capital S,
## a dot, then "Morse" in one stroke, each letter its own shape (the M's
## peaks, o, the r's shoulder, s, the e's loop), and a flourish underneath.
## Key points smoothed with a Catmull-Rom spline; each span gets the same
## time, so long spans are fast (and scratch louder). Units: the x-height,
## baseline at 0, up < 0; SIGN_WIDTH across.
const SIGN_WIDTH := 4.5
const SIGN_SPAN_SAMPLES := 6
const SIGN_LIFT_SAMPLES := 10
const SIGN_STROKES := [
	[Vector2(0.6, -1.8), Vector2(0.35, -2.05), Vector2(0.08, -1.8), Vector2(0.15, -1.3), Vector2(0.45, -0.95),
		Vector2(0.62, -0.45), Vector2(0.42, 0.0), Vector2(0.12, -0.05), Vector2(0.0, -0.3)],  # S
	[Vector2(0.78, -0.06), Vector2(0.8, -0.02)],  # dot
	[Vector2(1.05, 0.0), Vector2(1.15, -1.0), Vector2(1.27, -2.0), Vector2(1.37, -1.2), Vector2(1.5, -0.45),
		Vector2(1.65, -1.2), Vector2(1.82, -2.0), Vector2(1.87, -1.0), Vector2(1.92, 0.0), Vector2(2.05, -0.45),
		Vector2(2.25, -0.92), Vector2(2.42, -0.8), Vector2(2.4, -0.2), Vector2(2.25, 0.0), Vector2(2.12, -0.35),
		Vector2(2.25, -0.85), Vector2(2.52, -0.85), Vector2(2.62, -1.02), Vector2(2.78, -0.85), Vector2(2.84, -0.4),
		Vector2(2.88, 0.0), Vector2(3.0, -0.35), Vector2(3.15, -1.0), Vector2(3.3, -0.5), Vector2(3.2, -0.02),
		Vector2(3.05, -0.12), Vector2(3.32, -0.15), Vector2(3.5, -0.35), Vector2(3.78, -0.6), Vector2(3.68, -0.95),
		Vector2(3.48, -0.8), Vector2(3.45, -0.3), Vector2(3.62, 0.0), Vector2(3.88, -0.12), Vector2(4.15, -0.55)],  # Morse
	[Vector2(1.0, 0.55), Vector2(2.2, 0.82), Vector2(3.3, 0.72), Vector2(4.4, 0.3)],  # flourish
]

func _examiner_signature() -> PackedVector3Array:
	var out := PackedVector3Array()
	for stroke in SIGN_STROKES:
		var p: Array = stroke
		for i in p.size() - 1:
			var a: Vector2 = p[maxi(i - 1, 0)]
			var b: Vector2 = p[i]
			var c: Vector2 = p[i + 1]
			var d: Vector2 = p[mini(i + 2, p.size() - 1)]
			for j in SIGN_SPAN_SAMPLES:
				var q := b.cubic_interpolate(c, a, d, float(j) / SIGN_SPAN_SAMPLES)
				out.append(Vector3(q.x / SIGN_WIDTH, q.y, 1.0))
		var last: Vector2 = p[-1]
		out.append(Vector3(last.x / SIGN_WIDTH, last.y, 1.0))
		for j in SIGN_LIFT_SAMPLES:
			out.append(Vector3.ZERO)  # pen lifted
	return out

## How fast the pen moves at each sample (0 while lifted), for the scratch.
func _sign_speeds() -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(sign_path.size())
	for i in range(1, sign_path.size()):
		var a := sign_path[i - 1]
		var b := sign_path[i]
		if a.z > 0.0 and b.z > 0.0:
			out[i] = Vector2((b.x - a.x) * SIGN_WIDTH, b.y - a.y).length()
	return out

func _start_signing() -> void:
	if sign_path.is_empty():
		sign_path = _examiner_signature()
	sign_start = Time.get_ticks_msec() / 1000.0
	Radio.pen_sign(_sign_speeds(), SIGN_SECONDS)

func _signing() -> bool:
	return sign_start >= 0.0

func _sign_revealed() -> int:
	if not _signing():
		return 0
	var t := (Time.get_ticks_msec() / 1000.0 - sign_start) / SIGN_SECONDS
	return clampi(int(t * sign_path.size()), 0, sign_path.size())

func _update_signing() -> void:
	if not _signing():
		return
	if GameState.current_state != GameState.State.NICKNAME_INPUT:
		sign_start = -1.0
	elif Time.get_ticks_msec() / 1000.0 - sign_start >= SIGN_SECONDS + SIGN_HOLD:
		sign_start = -1.0
		Controller.start_new_game()

func _draw_signature() -> void:
	var n := _sign_revealed()
	for i in range(1, n):
		var a := sign_path[i - 1]
		var b := sign_path[i]
		if a.z > 0.0 and b.z > 0.0:
			_ci.draw_line(sign_origin + Vector2(a.x, a.y) * sign_size,
				sign_origin + Vector2(b.x, b.y) * sign_size, Color(INK_BLUE, 0.9), 2.0, true)

## A sheet of paper lying on the desk (license, QSL card, log page, duty
## sheet): a soft shadow (stacked, growing, fading rects), the paper with its
## grain (paper_grain, tiled), light falling from the top left, and edges a
## shade darker, as paper gets where it's handled and aged.
const SHADOW_OFFSET := Vector2(5, 7)
const SHADOW_STEPS := 7
const EDGE_SHADE := 14.0

func _draw_paper(r: Rect2) -> void:
	for i in SHADOW_STEPS:
		var grow := float(SHADOW_STEPS - i)
		_ci.draw_rect(Rect2(r.position + SHADOW_OFFSET, r.size).grow(grow), Color(0, 0, 0, 0.07))
	_ci.draw_rect(Rect2(r.position + Vector2(1, 2), r.size), Color(0, 0, 0, 0.35))  # contact shadow
	_ci.draw_rect(r, CARD_PAPER)
	_ci.draw_texture_rect(paper_grain, r, true)
	# light: brighter top left, dimmer bottom right
	var light := Color(1, 1, 1, 0.07)
	var dark := Color(0, 0, 0, 0.09)
	var clear := Color(0.5, 0.5, 0.5, 0.0)
	_ci.draw_polygon(PackedVector2Array([r.position, Vector2(r.end.x, r.position.y), r.end, Vector2(r.position.x, r.end.y)]),
		PackedColorArray([light, clear, dark, clear]))
	# edges a shade darker
	var e := minf(EDGE_SHADE, minf(r.size.x, r.size.y) / 4.0)
	var edge := Color(0.35, 0.25, 0.1, 0.16)
	var fade := Color(0.35, 0.25, 0.1, 0.0)
	var tl := r.position
	var br := r.end
	for strip in [
		[tl, Vector2(br.x, tl.y), Vector2(br.x - e, tl.y + e), tl + Vector2(e, e)],
		[Vector2(br.x, tl.y), br, br - Vector2(e, e), Vector2(br.x - e, tl.y + e)],
		[br, Vector2(tl.x, br.y), Vector2(tl.x + e, br.y - e), br - Vector2(e, e)],
		[Vector2(tl.x, br.y), tl, tl + Vector2(e, e), Vector2(tl.x + e, br.y - e)],
	]:
		_ci.draw_polygon(PackedVector2Array(strip), PackedColorArray([edge, edge, fade, fade]))

## Paper grain, made once: faint light/dark specks and a scatter of short
## fibers, on a transparent 256 px tile that wraps seamlessly.
var paper_grain: ImageTexture

func _make_paper_grain() -> ImageTexture:
	var n := 256
	var img := Image.create(n, n, false, Image.FORMAT_RGBA8)
	var rng := RandomNumberGenerator.new()
	rng.seed = 1912
	for y in n:
		for x in n:
			var v := rng.randf()
			if v < 0.5:
				img.set_pixel(x, y, Color(0.25, 0.18, 0.08, (0.5 - v) * 0.14))
			else:
				img.set_pixel(x, y, Color(1, 1, 0.95, (v - 0.5) * 0.10))
	for f in 140:
		var p := Vector2(rng.randf() * n, rng.randf() * n)
		var dir := Vector2.from_angle(rng.randf() * TAU)
		var length := rng.randf_range(4.0, 14.0)
		var c := Color(0.3, 0.22, 0.1, rng.randf_range(0.08, 0.18)) if rng.randf() < 0.6 else Color(1, 1, 0.95, 0.15)
		for s in int(length):
			var q := p + dir * s + Vector2(0, sin(s * 0.5) * 0.6)
			img.set_pixel(posmod(int(q.x), n), posmod(int(q.y), n), c)
	return ImageTexture.create_from_image(img)

## Key check before the shift: key a dot, then a dash; each shows on the
## tape (labelled DOT / DASH) with a word on what was sent. Then any press
## starts. Doubles as the one-screen Morse lesson for first-timers.
func _draw_ready_screen() -> void:
	draw_row(0, border_top(), Config.COLORS.border)
	var left := "KEY CHECK - BEFORE THE SHIFT"
	var right := "OPERATOR %s - %s" % [GameState.nickname, GameState.class_name_of(GameState.difficulty)]
	draw_row(1, fmt(left + " ".repeat(maxi(1, cols - 4 - left.length() - right.length())) + right), Config.COLORS.title)
	draw_row(2, sep_heavy(), Config.COLORS.border)
	var phase := GameState.connection_phase
	var blink_on := int(Time.get_unix_time_from_system() * 2) % 2 == 0
	draw_row(3, fmt("CHECK YOUR TELEGRAPH KEY (THE SPACE BAR WORKS TOO):"), Config.COLORS.text)
	var steps := [["[1] TAP THE KEY BRIEFLY", "= DOT", "."], ["[2] HOLD IT DOWN A LITTLE LONGER", "= DASH", "-"]]
	for i in steps.size():
		var row := 5 + i
		var done := phase > i
		var current := phase == i
		var c: Color = Config.COLORS.correct if done else (Config.COLORS.title if current else Color(Config.COLORS.hint, 0.5))
		draw_text_at(2, row, steps[i][0], c)
		draw_text_at(37, row, steps[i][1], c)
		_draw_morse(offset_x + 45 * CHAR_W, offset_y + row * CHAR_H + CHAR_H / 2.0, steps[i][2], HINT_MORSE_UNIT, c)
		if done:
			draw_text_at(52, row, "OK", Config.COLORS.correct)
		elif current and blink_on:
			draw_text_at(52, row, "<", Config.COLORS.title)
	if not GameState.key_check_text.is_empty():
		draw_row(8, fmt(GameState.key_check_text), Config.COLORS.correct if GameState.key_check_ok else Config.COLORS.amber)
	draw_row(10, sep_light(), Config.COLORS.border)
	draw_row(11, fmt("RECEIVER TAPE:"), Config.COLORS.text)
	draw_row(15, sep_light(), Config.COLORS.border)
	draw_row(16, fmt("HOW MORSE WORKS:"), Config.COLORS.menu_header)
	draw_row(17, fmt("EVERY LETTER IS A SHORT PATTERN OF DOTS AND DASHES:"), Config.COLORS.text)
	var col := 4
	for letter in ["E", "T", "A", "N", "S", "O"]:
		draw_char_at(col, 18, letter, Config.COLORS.title)
		_draw_morse(offset_x + (col + 2) * CHAR_W, offset_y + 18 * CHAR_H + CHAR_H / 2.0, Morse.encode(letter), HINT_MORSE_UNIT, Config.COLORS.morse)
		col += 10
	draw_row(19, fmt("AFTER A LETTER, PAUSE FOR ABOUT A SECOND - THAT ENDS THE LETTER."), Config.COLORS.text)
	draw_row(20, fmt("THE CODE TO SEND IS SHOWN UNDER EACH LETTER. MISSED? JUST KEY IT AGAIN."), Config.COLORS.text)
	_draw_key_picture(21, rows - 6)
	if phase >= 2:
		draw_row(rows - 6, sep_light(), Config.COLORS.border)
		var go := "KEY OK!  TAP THE KEY TO START THE SHIFT"
		var color: Color = Config.COLORS.highlight if blink_on else Config.COLORS.highlight.darkened(0.25)
		draw_row(rows - 5, center_row(go), color)
	draw_row(rows - 4, fmt("HOLD KEY 2 SEC AND RELEASE (OR ESC) : MENU"), Config.COLORS.hint)
	draw_status_bar()

## Neon glow on the big letters (ported from renderer.py _create_neon_text,
## made stronger): rings of faint copies of the glyph around it form a soft
## halo. Strength 1 for the current/colored letters, less for the rest.
const GLOW_RINGS := [2.0, 4.5, 7.5, 11.0]
const GLOW_ALPHA := 0.2
const GLOW_DIRS := 8
## The original's phosphor flicker: a letter dims now and then. Decided per
## FLICKER_STEP slot from a hash of the letter's position (not randf() per
## frame), so the grid only needs redrawing when a slot changes.
const FLICKER_CHANCE := 0.03
const FLICKER_DIM := 0.7
const FLICKER_STEP_MS := 100

## [text color, glow color, glow strength] for a word/practice letter.
func _letter_style(state: String, is_current: bool) -> Array:
	if state == "green":
		return [Config.COLORS.correct, Config.COLORS.neon_glow_green, 1.0]
	if state == "red":
		return [Config.COLORS.wrong, Config.COLORS.neon_glow_red, 1.0]
	if is_current:
		return [Config.COLORS.title, Config.COLORS.neon_glow_orange, 1.0]
	return [Config.COLORS.text, Config.COLORS.neon_glow_orange, 0.6]

func _draw_neon_glyph(center: Vector2, ch: String, size: int, style: Array, ci: CanvasItem = null) -> void:
	var color: Color = style[0]
	if Config.enable_neon:
		var glow: Color = style[1]
		var strength: float = style[2]
		for ri in GLOW_RINGS.size():
			var r: float = GLOW_RINGS[ri]
			var c := Color(glow, GLOW_ALPHA * strength * (1.0 - float(ri) / GLOW_RINGS.size()))
			for k in GLOW_DIRS:
				var ang := TAU * (k + 0.5 * (ri % 2)) / GLOW_DIRS
				_draw_glyph_centered(center + Vector2(cos(ang), sin(ang)) * r, ch, size, c, ci)
		var slot := Time.get_ticks_msec() / FLICKER_STEP_MS
		if absi(hash(Vector3i(int(center.x), int(center.y), slot))) % 1000 < int(FLICKER_CHANCE * 1000):
			color = color.darkened(1.0 - FLICKER_DIM)
	_draw_glyph_centered(center, ch, size, color, ci)

## A centered line of monospace glyphs at size, with neon glow.
func draw_neon_text(center: Vector2, text: String, size: int, style: Array, ci: CanvasItem = null) -> void:
	var adv := font.get_char_size(ord("M"), size).x
	var left := center.x - text.length() * adv / 2.0
	for i in text.length():
		if text[i] != " ":
			_draw_neon_glyph(Vector2(left + (i + 0.5) * adv, center.y), text[i], size, style, ci)

## Draws `letters` large and centered, spanning rows top_row..top_row+1, with
## each letter's Morse hint centered directly under it on top_row+2 (only for
## letters whose index is in show_hint_from..show_hint_upto, like the
## original's progressive reveal).
## Digits and punctuation have long codes ("0" is five dashes), wider than a
## letter's slot: slots widen to the longest hint in the word as far as the
## screen allows, and past that the hints shrink, so they never touch.
const HINT_GAP := 14.0

func _draw_big_letters(top_row: int, letters: String, styles: Array, show_hint_upto: int, show_hint_from := 0) -> void:
	var n := letters.length()
	var widest_units := 0.0
	for i in n:
		widest_units = maxf(widest_units, _morse_width(Morse.encode(letters[i]), 1.0))
	var grid_w := cols * CHAR_W
	var fit_w := (cols - 6) * CHAR_W / float(maxi(n, 1))
	var slot_w := clampf(widest_units * HINT_MORSE_UNIT + HINT_GAP, WORD_SLOT_COLS * CHAR_W, maxf(fit_w, WORD_SLOT_COLS * CHAR_W))
	var u := minf(HINT_MORSE_UNIT, (slot_w - HINT_GAP) / maxf(widest_units, 1.0))
	var start_x := offset_x + roundf((grid_w - n * slot_w) / 2.0)
	var big := font_size * WORD_SCALE
	var letter_center_y := offset_y + (top_row + 1) * CHAR_H
	var hint_center_y := offset_y + (top_row + 2) * CHAR_H + CHAR_H / 2.0
	for i in n:
		var cx := start_x + (i + 0.5) * slot_w
		_draw_neon_glyph(Vector2(cx, letter_center_y), letters[i], big, styles[i])
		if i >= show_hint_from and i <= show_hint_upto:
			var hint := Morse.encode(letters[i])
			_draw_morse(cx - _morse_width(hint, u) / 2.0, hint_center_y, hint, u, Config.COLORS.hint)

## EXTRA class gets no hints: only the current letter's, after a miss on it.
func _draw_word(top_row: int) -> void:
	var word := GameState.current_word
	if word.is_empty():
		return
	var idx := GameState.current_letter_index
	var styles: Array = []
	for i in word.length():
		styles.append(_letter_style(GameState.letter_colors[i], i == idx))
	if GameState.difficulty == "hard":
		var missed := idx < word.length() and GameState.letter_colors[idx] == "red"
		_draw_big_letters(top_row, word, styles, idx if missed else -1, idx)
	else:
		_draw_big_letters(top_row, word, styles, idx)

## Game screen, laid out as a telegraph station:
##   rows 3-4   instrument panel: SHIFT time bar | SPEED | SENT | ERRORS | STREAK lamps
##   rows 6-10  the telegram: big word, Morse hints, the word's burning fuse
##   rows 12-15 receiver tape (+ TX lamp, drawn by PaperTape)
##   rows 17-24 transmission log, newest first
## Labels and frames are static; values are on the dynamic layer.
const PANEL_SEPARATORS := [29, 40, 49, 59]
const PANEL_COL := {"session": 2, "speed": 31, "sent": 42, "errors": 51, "streak": 61}
const SESSION_BAR_CELLS := 20
const LOG_TOP_ROW := 18
const LOG_ROWS := 7

func _draw_game_screen() -> void:
	draw_row(0, border_top(), Config.COLORS.border)
	var left := "TELEGRAPH LINE 1 - LINKMEETUP#9"
	var right := "OPERATOR %s - %s" % [GameState.nickname.to_upper(), GameState.class_name_of(GameState.difficulty)]
	draw_row(1, fmt(left + " ".repeat(maxi(1, cols - 4 - left.length() - right.length())) + right), Config.COLORS.title)
	draw_row(2, sep_heavy(), Config.COLORS.border)
	draw_text_at(PANEL_COL.session, 3, "SHIFT TIME", Config.COLORS.hint)
	draw_text_at(PANEL_COL.speed, 3, "SPEED", Config.COLORS.hint)
	draw_text_at(PANEL_COL.sent, 3, "SENT", Config.COLORS.hint)
	draw_text_at(PANEL_COL.errors, 3, "ERRORS", Config.COLORS.hint)
	var every: int = GameState.get_difficulty_settings().get("streak_bonus_every_words", 3)
	var amount: int = int(GameState.get_difficulty_settings().get("streak_bonus_amount", 0.0))
	draw_text_at(PANEL_COL.streak, 3, "STREAK %d = +%ds" % [every, amount], Config.COLORS.hint)
	for c: int in PANEL_SEPARATORS:
		var x := offset_x + c * CHAR_W + CHAR_W / 2.0
		_ci.draw_rect(Rect2(x - 1, offset_y + 3 * CHAR_H + 2, 2, 2 * CHAR_H - 4), Color(Config.COLORS.border, 0.5))
	draw_row(5, sep_light(), Config.COLORS.border)
	draw_row(11, sep_light(), Config.COLORS.border)
	draw_row(12, fmt("RECEIVER TAPE:"), Config.COLORS.text)
	draw_row(16, sep_light(), Config.COLORS.border)
	draw_row(17, fmt("TRANSMISSION LOG:"), Config.COLORS.text)
	_fill_blank(LOG_TOP_ROW)
	_draw_log_sheet()
	draw_row(rows - 4, fmt("........ / C CLEAR   .-... / M ETHER   ...-.- TWICE / ESC ESC ABORT"), Config.COLORS.hint)
	draw_status_bar()

## Text at a grid position, no row framing.
func draw_text_at(col: int, row: int, text: String, color: Color) -> void:
	for i in text.length():
		draw_char_at(col + i, row, text[i], color)

## A segmented LED-style bar: `cells` grid cells from `col`, `fill` 0..1 lit.
func _draw_segment_bar(col: int, row: int, cells: int, fill: float, color: Color) -> void:
	var lit := roundi(clampf(fill, 0.0, 1.0) * cells)
	var y := offset_y + row * CHAR_H + 5
	for i in cells:
		var x := offset_x + (col + i) * CHAR_W + 1
		var c: Color = color if i < lit else Color(Config.COLORS.border, 0.12)
		_ci.draw_rect(Rect2(x, y, CHAR_W - 3, CHAR_H - 10), c)

func _time_color(seconds: float, thresholds: Array) -> Color:
	if seconds > thresholds[0]:
		return Config.COLORS.correct
	if seconds > thresholds[1]:
		return Config.COLORS.highlight
	if seconds > thresholds[2]:
		return Config.COLORS.wrong
	return Config.COLORS.critical

## Game screen parts that change during play (drawn on the dynamic layer).
func _draw_game_dynamic() -> void:
	var settings := GameState.get_difficulty_settings()
	# --- instrument panel
	var t := GameState.time_remaining
	var t_color := _time_color(t, [60, 30, 10])
	var full := maxf(settings["game_duration"], t)
	_draw_segment_bar(PANEL_COL.session, 4, SESSION_BAR_CELLS, t / full, t_color)
	draw_text_at(PANEL_COL.session + SESSION_BAR_CELLS + 1, 4, "%3ds" % int(t), t_color)
	var wpm := roundi(GameState.speed_wpm)
	draw_text_at(PANEL_COL.speed, 4, ("%2d WPM" % wpm) if wpm > 0 else "-- WPM",
		Config.COLORS.title if wpm > 0 else Color(Config.COLORS.hint, 0.5))
	draw_text_at(PANEL_COL.sent, 4, "%03d" % GameState.words_completed, Config.COLORS.title)
	draw_text_at(PANEL_COL.errors, 4, "%02d" % GameState.total_errors,
		Config.COLORS.wrong if GameState.total_errors > 0 else Config.COLORS.title)
	var every: int = settings.get("streak_bonus_every_words", 3)
	var lit := GameState.streak_count % every
	if GameState.bonus_time_received >= 0.0:
		lit = every  # all lamps flash while the bonus banner is up
	for i in every:
		var c := Vector2(offset_x + (PANEL_COL.streak + i * 3) * CHAR_W + CHAR_W / 2.0, offset_y + 4.5 * CHAR_H)
		if i < lit:
			_ci.draw_circle(c, 9.0, Color(Config.COLORS.correct, 0.25), true, -1.0, true)
			_ci.draw_circle(c, 6.0, Config.COLORS.correct, true, -1.0, true)
		else:
			_ci.draw_circle(c, 6.0, Color(Config.COLORS.border, 0.15), true, -1.0, true)
	if GameState.bonus_time_received >= 0.0:
		draw_text_at(PANEL_COL.streak + every * 3, 4, "+%ds!" % GameState.bonus_amount, Config.COLORS.correct)
	elif GameState.bonus_total >= settings.get("max_bonus_total", INF):
		draw_text_at(PANEL_COL.streak + every * 3, 4, "USED UP", Color(Config.COLORS.hint, 0.6))

	# --- the telegram: word, hints, fuse
	if GameState.mode == "telegram":
		_draw_telegram_strip(6)
	else:
		draw_text_at(2, 6, "TELEGRAM #%03d - KEY THIS WORD:" % (GameState.transmission_log.size() + 1), Config.COLORS.text)
	_draw_word(7)
	var word_left := GameState.get_word_time_remaining()
	var f_color := _time_color(word_left, [10, 5, 2])
	var n := GameState.current_word.length()
	var fuse_cells := maxi(n * WORD_SLOT_COLS - 8, 8)
	var fuse_col := (cols - fuse_cells) / 2
	_draw_segment_bar(fuse_col, 10, fuse_cells, word_left / maxf(GameState.word_time_limit, 0.1), f_color)
	draw_text_at(fuse_col + fuse_cells + 1, 10, "%.1fs" % word_left, f_color)

	_draw_log_lines()

	# --- banners, most important first
	if GameState.current_state != GameState.State.PLAYING:
		return
	if _abort_armed():
		_banner("SEND SK ...-.- AGAIN TO ABORT (NOT SAVED)" if abort_by_morse else "PRESS ESC AGAIN TO ABORT THE SHIFT (NOT SAVED)", Config.COLORS.wrong)
	elif _level_banner_on():
		if GameState.level_up:
			_banner("GOOD KEYING - LONGER WORDS ON THE LINE NOW (%d LETTERS)" % (4 + Words.novice_level), Config.COLORS.amber)
		else:
			_banner("BACK TO SHORTER WORDS - KEEP GOING", Config.COLORS.warning)
	elif _speed_banner_on():
		_banner(_speed_banner_text(), Config.COLORS.morse)
	elif _telegram_banner_on():
		var tg: Dictionary = GameState.telegrams[-1]
		if tg.get("new", false):
			_banner("DELIVERED: %s %s - NEW IN YOUR ARCHIVE (%d/%d)" % [tg.year, tg.source,
				Words.collected_telegram_count(GameState.nickname), Words.telegram_count()], Config.COLORS.amber)
		elif tg.delivered:
			_banner("TELEGRAM DELIVERED: %s %s" % [tg.year, tg.source], Config.COLORS.correct)
		elif int(tg.sent) == int(tg.total):
			_banner("TELEGRAM REJECTED: %d ERRORS, %d ALLOWED - %s %s" % [tg.errors, Controller.TELEGRAM_MAX_ERRORS,
				tg.year, tg.source], Config.COLORS.warning)
		else:
			_banner("TELEGRAM %d/%d WORDS: %s %s - NOT FOR THE ARCHIVE" % [tg.sent, tg.total, tg.year, tg.source], Config.COLORS.warning)
	elif t <= 10.0:
		var critical := t <= 5.0
		var template := "*** TIME CRITICAL: %ds ***" if critical else "** TIME LOW: %ds **"
		_banner(template % int(t), Config.COLORS.wrong if critical else Config.COLORS.warning)

func _banner(text: String, color: Color) -> void:
	var wrow := rows - 6
	_ci.draw_rect(Rect2(offset_x, offset_y + wrow * CHAR_H, cols * CHAR_W, CHAR_H), Color(color, 0.15))
	draw_row(wrow, center_row(text), color)

const TELEGRAM_BANNER_SECONDS := 3.5
const SPEED_BANNER_SECONDS := 2.5
const LEVEL_BANNER_SECONDS := 3.0

func _level_banner_on() -> bool:
	return GameState.level_change_time >= 0.0 \
		and Time.get_unix_time_from_system() - GameState.level_change_time < LEVEL_BANNER_SECONDS

func _on_speed_changed(faster: bool) -> void:
	GameState.speed_change_time = Time.get_unix_time_from_system()
	GameState.speed_change_faster = faster

func _speed_banner_on() -> bool:
	return GameState.speed_change_time >= 0.0 \
		and Time.get_unix_time_from_system() - GameState.speed_change_time < SPEED_BANNER_SECONDS

## QRQ / QRS: the Q-codes for "send faster" / "send slower".
func _speed_banner_text() -> String:
	var pause := "LETTER PAUSE NOW %.2fs" % Rhythm.letter_gap()
	if GameState.speed_change_faster:
		return "QRQ - THE LINE SPEEDS UP TO YOUR HAND - " + pause
	return "QRS - THE LINE SLOWS DOWN FOR YOU - " + pause

func _telegram_banner_on() -> bool:
	return GameState.telegram_banner_time >= 0.0 \
		and Time.get_unix_time_from_system() - GameState.telegram_banner_time < TELEGRAM_BANNER_SECONDS

## TELEGRAMS mode: the message being keyed on a strip of telegraph-form
## paper - year, words already sent in ink, the current one in blue and
## underlined, the rest faint.
func _draw_telegram_strip(row: int) -> void:
	var words := Words.telegram_words
	if words.is_empty():
		return
	var r := Rect2(offset_x + 2 * CHAR_W, offset_y + row * CHAR_H + 1, (cols - 4) * CHAR_W, CHAR_H - 2)
	_ci.draw_rect(r, CARD_PAPER)
	_ci.draw_texture_rect(paper_grain, r, true)
	var y := r.get_center().y
	var x := _ink_text(r.position.x + 6, y, String(Words.telegram[0]) + "  ", font_size, INK_RED)
	var adv := font.get_char_size(ord("M"), font_size).x
	for i in words.size():
		var w: String = words[i]
		var c: Color = INK if i < Words.telegram_index else (INK_BLUE if i == Words.telegram_index else Color(INK, 0.3))
		if x + w.length() * adv > r.end.x - 6:
			_ink_text(x, y, "...", font_size, Color(INK, 0.3))
			break
		var end := _ink_text(x, y, w, font_size, c)
		if i == Words.telegram_index:
			_ci.draw_rect(Rect2(x, r.end.y - 3, end - x, 2), INK_BLUE)
		x = end + adv

## End of shift, over the frozen game screen: the line is closed, the totals
## count up, and a bar fills until the QSL card (Controller.show_qsl).
func _draw_shift_end() -> void:
	var gs := GameState
	var t := Time.get_unix_time_from_system() - gs.shift_end_time
	_ci.draw_rect(Rect2(Vector2.ZERO, size), Color(0, 0, 0, 0.55))
	var w := 52
	var h := 14
	var c0 := (cols - w) / 2
	var r0 := 7
	_ci.draw_rect(Rect2(offset_x + c0 * CHAR_W, offset_y + r0 * CHAR_H, w * CHAR_W, h * CHAR_H), Config.COLORS.background)
	draw_text_at(c0, r0, "╔" + "═".repeat(w - 2) + "╗", Config.COLORS.border)
	for i in range(1, h - 1):
		draw_char_at(c0, r0 + i, "║", Config.COLORS.border)
		draw_char_at(c0 + w - 1, r0 + i, "║", Config.COLORS.border)
	draw_text_at(c0, r0 + h - 1, "╚" + "═".repeat(w - 2) + "╝", Config.COLORS.border)
	var cx := offset_x + (c0 + w / 2.0) * CHAR_W
	var blink := int(t * 4) % 2 == 0 or t > 2.0
	if blink:
		draw_neon_text(Vector2(cx, offset_y + (r0 + 2) * CHAR_H), "END OF SHIFT", font_size * 2,
			[Config.COLORS.morse, Config.COLORS.neon_glow_orange, 1.0])
	var lines := ["TIME IS UP - THE LINE IS CLOSED", "QRT: THE STATION GOES OFF THE AIR"]
	for i in lines.size():
		var l: String = lines[i]
		draw_text_at(c0 + (w - l.length()) / 2, r0 + 4 + i, l, Config.COLORS.text)
	var shown := mini(int(t * 12), 30) / 30.0
	var stats := [["WORDS SENT", roundi(gs.words_completed * shown), Config.COLORS.correct],
		["ERRORS", roundi(gs.total_errors * shown), Config.COLORS.wrong if gs.total_errors > 0 else Config.COLORS.correct]]
	if gs.mode == "telegram":
		stats.append(["TELEGRAMS DELIVERED", roundi(gs.telegrams_delivered() * shown), Config.COLORS.correct])
	for i in stats.size():
		var row := r0 + 7 + i
		draw_text_at(c0 + 10, row, stats[i][0], Config.COLORS.hint)
		draw_text_at(c0 + 36, row, "%3d" % stats[i][1], stats[i][2])
	var fill := clampf(t / Config.SHIFT_END_SECONDS, 0.0, 1.0)
	var bar_row := r0 + h - 3
	draw_text_at(c0 + 3, bar_row, "WRITING YOUR QSL CARD", Config.COLORS.hint)
	_draw_segment_bar(c0 + 26, bar_row, w - 30, fill, Config.COLORS.morse)  # typed out by _update_qsl_typing
	if t >= Config.SHIFT_END_SKIP_AFTER:
		var hint := "ENTER / KEY : SHOW IT NOW"
		draw_text_at(c0 + (w - hint.length()) / 2, r0 + h - 2, hint, Config.COLORS.hint)

func _draw_practice_letter(top_row: int) -> void:
	var letter := GameState.practice_letter
	if letter.is_empty():
		return
	if not GameState.practice_revealed and GameState.practice_mode == "ear":
		# by ear: nothing to read until it's keyed right (or given away)
		var style := _letter_style("red" if GameState.practice_letter_color == "red" else "white", true)
		_draw_big_letters(top_row, "?", [style], -1)
		return
	_draw_big_letters(top_row, letter, [_letter_style(GameState.practice_letter_color, true)], 0)

## The Koch order, six per row: learned characters bright, the newest one
## amber, the ones still to come faint.
func _draw_alphabet_chart(start_row: int, num_rows: int) -> void:
	var free := GameState.practice_mode != "koch"   # free and ear: the whole code
	var order: String = "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789" if free else Controller.KOCH_ORDER
	var learned := order.length() + 1 if free else GameState.practice_level
	var per_row := 6
	var entry_cols := 13
	for r in num_rows:
		var cy := offset_y + (start_row + r) * CHAR_H + CHAR_H / 2.0
		for c in per_row:
			var idx := r * per_row + c
			if idx >= order.length():
				break
			var letter := order[idx]
			var col := 2 + c * entry_cols
			var lc: Color = Config.COLORS.text
			var mc: Color = Config.COLORS.hint
			if idx == learned - 1:
				lc = Config.COLORS.amber
				mc = Config.COLORS.amber
			elif idx >= learned:
				lc = Color(Config.COLORS.hint, 0.3)
				mc = Color(Config.COLORS.hint, 0.2)
			draw_char_at(col, start_row + r, letter, lc)
			_draw_morse(offset_x + (col + 2) * CHAR_W, cy, Morse.encode(letter), CHART_MORSE_UNIT, mc)

## Radio school, two modes (TAB switches): Koch lessons - the target is sent
## as sound first, the operator keys it back - and free practice: random
## characters from the whole code, the next few shown.
func _draw_practice_screen() -> void:
	var mode := GameState.practice_mode
	var free := mode != "koch"   # free and ear both use the whole code
	draw_row(0, border_top(), Config.COLORS.border)
	var names := {"koch": "KOCH METHOD", "free": "FREE PRACTICE", "ear": "BY EAR"}
	var title: String = "RADIO SCHOOL - " + names[mode]
	var key_hint := "KEY: ...-.- MENU  -...- NEXT"
	if mode == "ear":
		key_hint += "  .-.-. REPLAY"
	draw_row(1, fmt(title + " ".repeat(maxi(1, cols - 4 - title.length() - key_hint.length())) + key_hint), Config.COLORS.title)
	draw_row(2, sep_heavy(), Config.COLORS.border)
	draw_row(4, sep_light(), Config.COLORS.border)
	var prompts := {"koch": "LISTEN, THEN KEY IT BACK:", "free": "KEY THIS ONE - THEN THE NEXT:", "ear": "LISTEN AND KEY WHAT YOU HEARD:"}
	draw_row(5, fmt(prompts[mode]), Config.COLORS.text)
	draw_row(10, sep_light(), Config.COLORS.border)
	draw_row(11, fmt("RECEIVER TAPE:"), Config.COLORS.text)
	draw_row(15, sep_light(), Config.COLORS.border)
	if free:
		_draw_alphabet_chart(16, 6)   # the chart is the whole code, no heading needed
	else:
		var learned: String = Controller.KOCH_ORDER.substr(0, GameState.practice_level)
		draw_row(16, fmt("LESSON %d: %s" % [GameState.practice_level - 1, " ".join(learned.split(""))]), Config.COLORS.menu_header)
		draw_row(17, sep_light(), Config.COLORS.border)
		_draw_alphabet_chart(18, 6)
	draw_row(24, sep_light(), Config.COLORS.border)
	if mode == "ear":
		draw_row(25, fmt("ENTER : HEAR IT AGAIN   AFTER %d MISSES THE ANSWER IS SHOWN" % Controller.EAR_MISSES_TO_SHOW), Config.COLORS.hint)
	elif free:
		draw_row(25, fmt("RANDOM LETTERS AND DIGITS FROM THE WHOLE CODE - NO LESSONS"), Config.COLORS.hint)
	else:
		draw_row(25, fmt("A NEW CHARACTER IS ADDED WHEN YOU KEY THE LAST %d WITH %d%% RIGHT" % [Controller.KOCH_WINDOW, roundi(Controller.KOCH_PASS * 100)]), Config.COLORS.hint)
	draw_row(rows - 4, fmt("........ / C CLEAR   .-... / M ETHER   TAB NEXT MODE   ESC MENU"), Config.COLORS.hint)
	draw_status_bar()

## Practice screen parts that change while practicing (dynamic layer).
## Practice screen parts that change while practicing (dynamic layer).
func _draw_practice_dynamic() -> void:
	if GameState.practice_mode != "koch":
		draw_row(3, fmt("COMPLETED: %d   ERRORS: %d" % [GameState.practice_completed, GameState.practice_errors]), Config.COLORS.text)
		_draw_practice_letter(6)
		if GameState.practice_mode == "free":
			var next := "NEXT: " + "  ".join(GameState.practice_queue)
			draw_text_at(cols - 3 - next.length(), 7, next, Color(Config.COLORS.hint, 0.7))
		if _speed_banner_on():
			_banner(_speed_banner_text(), Config.COLORS.morse)
		return
	var recent := GameState.practice_recent
	var progress := "%d/%d RIGHT" % [recent.count(true), Controller.KOCH_WINDOW]
	draw_row(3, fmt("COMPLETED: %d   ERRORS: %d   NEXT LETTER: %s" % [GameState.practice_completed, GameState.practice_errors, progress]), Config.COLORS.text)
	_draw_practice_letter(6)
	if _new_letter_banner_on():
		var letter: String = Controller.KOCH_ORDER[GameState.practice_level - 1]
		_banner("NEW CHARACTER LEARNED: %s - IT IS IN THE LESSON NOW" % letter, Config.COLORS.amber)
	elif _speed_banner_on():
		_banner(_speed_banner_text(), Config.COLORS.morse)

const NEW_LETTER_BANNER_SECONDS := 3.0

func _new_letter_banner_on() -> bool:
	return GameState.practice_new_letter_time >= 0.0 \
		and Time.get_unix_time_from_system() - GameState.practice_new_letter_time < NEW_LETTER_BANNER_SECONDS

## Game over as a QSL card - the postcard radio operators mail each other to
## confirm a contact: who, to whom, when, and how it went. Drawn once on the
## static layer.
const CARD_PAPER := Color8(214, 200, 164)
const INK := Color8(35, 32, 60)
const INK_BLUE := Color8(30, 60, 140)
const INK_RED := Color8(175, 40, 35)
const INK_AMBER := Color8(190, 120, 20)
const INK_GREEN := Color8(40, 120, 50)

func _draw_game_over() -> void:
	draw_row(0, border_top(), Config.COLORS.border)
	draw_row(1, fmt("SHIFT OVER - YOUR QSL CARD FROM LINKMEETUP#9"), Config.COLORS.title)
	draw_row(2, sep_heavy(), Config.COLORS.border)
	_fill_blank(3)
	draw_row(rows - 5, fmt("DOT / ENTER : NEW SHIFT AS %s     DASH / ESC : MENU" % GameState.nickname), Config.COLORS.hint)
	draw_row(rows - 4, fmt("HOLD KEY 2 SEC AND RELEASE (OR L) : STATION LOG"), Config.COLORS.hint)
	draw_status_bar()

## Where the card lies once it's out (screen px).
func _qsl_card_rect() -> Rect2:
	return Rect2(offset_x + 6 * CHAR_W, offset_y + 3 * CHAR_H + 6, (cols - 12) * CHAR_W, 22 * CHAR_H)

## Shows card_view on the QSL screen, redrawing card_vp when what it shows
## changes, and slides it up. True while it moves (the screen must render).
func _place_qsl_card() -> bool:
	var on: bool = GameState.current_state == GameState.State.GAME_OVER and not easter_egg.is_playing()
	card_view.visible = on
	if not on:
		last_card_key = []
		return false
	var card := _qsl_card_rect()
	var key: Array = [cols, rows, font_size, Time.get_time_string_from_system().substr(0, 5)]
	if key != last_card_key:
		last_card_key = key
		card_vp.size = Vector2i(card.size + Vector2.ONE * CARD_MARGIN * 2.0)
		card_view.size = Vector2(card_vp.size)
		card_canvas.size = Vector2(card_vp.size)
		card_canvas.queue_redraw()
		card_vp.render_target_update_mode = SubViewport.UPDATE_ONCE
		screen_renders_pending = 2
	var out := 1.0 - pow(1.0 - clampf(_qsl_elapsed() / QSL_SLIDE_SECONDS, 0.0, 1.0), 3.0)
	var pos := card.position - Vector2.ONE * CARD_MARGIN
	pos.y += (1.0 - out) * (size.y - card.position.y)
	var moved := pos != card_view.position
	card_view.position = pos
	return moved

func _draw_card_layer() -> void:
	_ci = card_canvas
	var card := _qsl_card_rect()
	_draw_qsl_card(Rect2(Vector2.ONE * CARD_MARGIN, card.size))
	_ci = self

func _qsl_elapsed() -> float:
	return Time.get_unix_time_from_system() - GameState.qsl_shown_time

## Left-aligned monospace text in px, vertically centered on y.
func _ink_text(x: float, y: float, text: String, size: int, color: Color) -> float:
	var adv := font.get_char_size(ord("M"), size).x
	for i in text.length():
		if text[i] != " ":
			_draw_glyph_centered(Vector2(x + (i + 0.5) * adv, y), text[i], size, color)
	return x + text.length() * adv

func _ink_text_centered(cx: float, y: float, text: String, size: int, color: Color) -> void:
	var adv := font.get_char_size(ord("M"), size).x
	_ink_text(cx - text.length() * adv / 2.0, y, text, size, color)

## The card reads top to bottom in order of importance: words sent (big) and
## a verdict in plain words (record? personal best? how far from it? place
## on the board and what the next place takes), then speed / accuracy /
## errors, the words of the shift, and the radio parts (RST, 73) with their
## meaning spelled out.
func _draw_qsl_card(r: Rect2) -> void:
	var gs := GameState
	var small := font_size
	var adv := font.get_char_size(ord("M"), small).x
	_draw_paper(r)
	# airmail edge: red / blue dashes around the card
	var inset := 7.0
	var dash := 22.0
	var k := 0
	var x := r.position.x + inset
	while x < r.end.x - inset - dash:
		var c: Color = INK_RED if k % 2 == 0 else INK_BLUE
		_ci.draw_rect(Rect2(x, r.position.y + inset, dash - 6, 5), c)
		_ci.draw_rect(Rect2(x, r.end.y - inset - 5, dash - 6, 5), c)
		x += dash
		k += 1
	var y := r.position.y + inset + dash
	k = 1
	while y < r.end.y - inset - dash:
		var c: Color = INK_RED if k % 2 == 0 else INK_BLUE
		_ci.draw_rect(Rect2(r.position.x + inset, y, 5, dash - 6), c)
		_ci.draw_rect(Rect2(r.end.x - inset - 5, y, 5, dash - 6), c)
		y += dash
		k += 1

	var left := r.position.x + 36
	var width := r.size.x - 72
	var y0 := r.position.y + 40
	# header: from the station to the operator, when, how
	var hx := _ink_text(left, y0, "QSL", roundi(small * 1.5), INK_RED)
	hx = _ink_text(hx + adv, y0, "LINKMEETUP#9 > ", small, INK)
	_ink_text(hx, y0, gs.nickname, small, INK_BLUE)
	var date := Time.get_date_dict_from_system()
	var when := "%02d.%02d.%d  %s  CW" % [date.day, date.month, date.year, Time.get_time_string_from_system().substr(0, 5)]
	# the postage sits in the top right corner, like on a postcard; the date
	# makes room for its postmark
	var ps := Rect2(r.end.x - 34 - 78, r.position.y + 22, 78, 94)
	_ink_text(ps.position.x - 52 - when.length() * adv, y0, when, small, Color(INK, 0.6))
	_ci.draw_rect(Rect2(left, y0 + 22, width, 2), Color(INK, 0.4))
	_draw_postage(ps, date)

	# the result: big number + verdict
	var session := gs.session()
	var pts := HighScores.points(session)
	var unit := "TELEGRAM" if gs.mode == "telegram" else "WORD"
	var rank := HighScores.get_rank(gs.nickname, session, gs.difficulty)
	var of := HighScores.operator_count(gs.nickname, gs.difficulty)
	var verdict := _qsl_verdict(rank, of)
	qsl_verdict_now = verdict
	var col_w := 230.0
	_ink_text_centered(left + col_w / 2.0, y0 + 92, str(pts), small * 5, verdict[2])
	_ink_text_centered(left + col_w / 2.0, y0 + 158, "TELEGRAMS" if gs.mode == "telegram" else "WORDS SENT", small, INK)
	var vx := left + col_w + 24
	_ink_text(vx, y0 + 70, verdict[0], small * 2, verdict[2])
	_ink_text(vx, y0 + 108, verdict[1], small, INK)
	var line_y := y0 + 138
	if gs.words_completed > 0 and verdict[3] != "NEW RECORD":
		var place := "#%d OF %d OPERATORS IN %s CLASS" % [rank, of, gs.class_name_of(gs.difficulty)]
		if rank > 1:
			var above := HighScores.operator_at(gs.nickname, rank - 1, gs.difficulty)
			if not above.is_empty():
				var need := maxi(HighScores.points(above) - pts, 0) + 1
				place = "#%d OF %d - %d MORE %s%s FOR #%d" % [rank, of, need, unit, "" if need == 1 else "S", rank - 1]
		_ink_text(vx, line_y, place, small, INK)
		line_y += 26
	var best_word := gs.best_word()
	if not best_word.is_empty():
		var bx := _ink_text(vx, line_y, "BEST WORD: ", small, Color(INK, 0.6))
		bx = _ink_text(bx, line_y, String(best_word.word), small, INK_BLUE)
		_ink_text(bx, line_y, " - %d WPM, CLEAN" % roundi(best_word.wpm), small, Color(INK, 0.6))
	_ci.draw_rect(Rect2(left, y0 + 184, width, 1), Color(INK, 0.3))

	# how it went
	var acc := gs.get_accuracy()
	var stats := [
		["SPEED", "%d WPM" % roundi(gs.average_speed()) if gs.average_speed() > 0.0 else "-", INK_BLUE],
		["ACCURACY", "%d%%" % roundi(acc) if gs.words_completed + gs.total_errors > 0 else "-", INK_BLUE],
		["ERRORS", str(gs.total_errors), INK_RED if gs.total_errors > 0 else INK_GREEN],
		["CLASS", gs.class_name_of(gs.difficulty), INK],
	]
	for i in stats.size():
		var sx := left + i * width / stats.size()
		_ink_text(sx, y0 + 210, stats[i][0], small, Color(INK, 0.55))
		_ink_text(sx, y0 + 238, stats[i][1], roundi(small * 1.5), stats[i][2])

	if gs.mode == "telegram":
		_draw_qsl_telegrams(left, width, y0 + 284)
	else:
		# the words of the shift, one square each
		var strip_y := y0 + 284
		var qx := _ink_text(left, strip_y, "YOUR WORDS: ", small, INK)
		var sq := 14.0
		for e: Dictionary in gs.transmission_log:
			if qx + sq > left + width:
				break
			var c: Color = INK_RED
			if e.sent:
				c = INK_GREEN if int(e.errors) == 0 else INK_AMBER
			_ci.draw_rect(Rect2(qx, strip_y - sq / 2.0, sq, sq), c)
			if not e.sent:
				_ci.draw_line(Vector2(qx + 3, strip_y - 4), Vector2(qx + sq - 3, strip_y + 4), CARD_PAPER, 2.0)
				_ci.draw_line(Vector2(qx + 3, strip_y + 4), Vector2(qx + sq - 3, strip_y - 4), CARD_PAPER, 2.0)
			qx += sq + 5
		if gs.transmission_log.is_empty():
			_ink_text(qx, strip_y, "NONE", small, Color(INK, 0.5))
		else:
			var lx := left + 12 * adv
			for item in [[INK_GREEN, "SENT CLEAN"], [INK_AMBER, "SENT WITH ERRORS"], [INK_RED, "LOST (TIME OUT)"]]:
				_ci.draw_rect(Rect2(lx, strip_y + 22 - 5, 10, 10), item[0])
				lx = _ink_text(lx + 16, strip_y + 22, item[1], small, Color(INK, 0.7)) + 24

		# radio bits, translated
		var readability := 5 if acc >= 95 else (4 if acc >= 85 else (3 if acc >= 70 else (2 if acc >= 50 else 1)))
		var strength := clampi(1 + gs.words_completed / 2, 1, 9)
		var read_words: String = ["UNREADABLE", "HARD TO READ", "READABLE", "EASY TO READ", "PERFECT COPY"][readability - 1]
		var strength_words := "FAINT" if strength <= 3 else ("GOOD" if strength <= 6 else "STRONG")
		var rst_y := y0 + 340
		var rx := _ink_text(left, rst_y, "RST ", small, INK)
		rx = _ink_text(rx, rst_y, "%d%d9" % [readability, strength], roundi(small * 1.5), INK_BLUE)
		_ink_text(rx + adv, rst_y, "SIGNAL REPORT: %s, %s SIGNAL" % [read_words, strength_words], small, Color(INK, 0.75))
	_ink_text(left, r.end.y - 34, "73 = BEST REGARDS FROM LINKMEETUP#9", small, Color(INK, 0.6))
	# a faint hint at the easter egg, like a pencilled PS
	_ink_text(left, r.end.y - 60, "PS: TIME TRAVELERS KEY 88 ON THE MENU", small - 2, Color(INK, 0.28))

## The rubber stamp on the card lying at r, only when it says something.
func _draw_qsl_stamp(r: Rect2) -> void:
	if qsl_verdict_now.is_empty():
		return
	var verdict := qsl_verdict_now
	var small := font_size
	var stamp: String = verdict[3]
	var since_stamp := _qsl_elapsed() - QSL_STAMP_AT
	if stamp.is_empty() or since_stamp < 0.0:
		return
	var drop := clampf(since_stamp / STAMP_DROP_SECONDS, 0.0, 1.0)
	var stamp_size := small * 2
	var sw := font.get_char_size(ord("M"), stamp_size).x * stamp.length() + 36
	var stamp_k := lerpf(1.8, 1.0, drop * drop)
	_ci.draw_set_transform(Vector2(r.end.x - sw / 2.0 - 40, r.end.y - 62), -0.18, Vector2(stamp_k, stamp_k))
	var stamp_color := Color(verdict[2], 0.25 + 0.55 * drop)
	_ci.draw_rect(Rect2(-sw / 2.0, -30, sw, 60), stamp_color, false, 4.0)
	_ci.draw_rect(Rect2(-sw / 2.0 + 6, -24, sw - 12, 48), stamp_color, false, 1.5)
	_ink_text_centered(0, 0, stamp, stamp_size, stamp_color)
	_ci.draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)

## TELEGRAMS mode, in place of the word squares and RST: what was sent, one
## line per telegram - year and sender, the start of the text, and how it
## went (DELIVERED / n/m WORDS / CUT OFF for the one the shift ended on).
const QSL_TELEGRAM_LINES := 4

func _draw_qsl_telegrams(left: float, width: float, top: float) -> void:
	var gs := GameState
	var small := font_size
	var adv := font.get_char_size(ord("M"), small).x
	var entries := []
	for tg: Dictionary in gs.telegrams:
		var status := "%d/%d WORDS" % [tg.sent, tg.total]
		var ink := INK_AMBER
		if tg.delivered:
			status = "NEW! DELIVERED" if tg.get("new", false) else "DELIVERED"
			ink = INK_GREEN
		elif int(tg.sent) == int(tg.total):
			status = "%d ERRORS - REJECTED" % tg.errors
			ink = INK_RED
		entries.append([tg.year, tg.source, tg.get("text", ""), status, ink])
	if Words.telegram_index >= 0 and not Words.telegram_finished() and not Words.telegram.is_empty():
		entries.append([Words.telegram[0], Words.telegram[1], Words.telegram[2],
			"CUT OFF %d/%d" % [gs.message_sent, Words.telegram_words.size()], INK_RED])
	_ink_text(left, top, "TELEGRAMS YOU SENT:", small, INK)
	var arch := "YOUR ARCHIVE: %d / %d" % [Words.collected_telegram_count(gs.nickname), Words.telegram_count()]
	_ink_text(left + width - arch.length() * adv, top, arch, small, INK_BLUE)
	if entries.is_empty():
		_ink_text(left + 21 * adv, top, "NONE", small, Color(INK, 0.5))
		return
	var shown := entries.size() if entries.size() <= QSL_TELEGRAM_LINES else QSL_TELEGRAM_LINES - 1
	for i in shown:
		var e: Array = entries[i]
		var y := top + (i + 1) * CHAR_H
		var x := _ink_text(left + 2 * adv, y, String(e[0]), small, INK_RED)
		x = _ink_text(x + adv, y, String(e[1]), small, INK)
		var status: String = e[3]
		var status_x := left + width - status.length() * adv
		_ink_text(status_x, y, status, small, e[4])
		var room := int((status_x - x) / adv) - 4
		var text: String = e[2]
		if room > 6:
			if text.length() > room:
				text = text.substr(0, room - 3) + "..."
			_ink_text(x + 2 * adv, y, text, small, Color(INK, 0.45))
	if shown < entries.size():
		_ink_text(left + 2 * adv, top + (shown + 1) * CHAR_H, "+%d MORE" % (entries.size() - shown), small, Color(INK, 0.6))

## [headline, line under it, ink, stamp ("" = none)] for the QSL card.
func _qsl_verdict(rank: int, of: int) -> Array:
	var gs := GameState
	var pts := HighScores.points(gs.session())  # words, telegrams in TELEGRAPHER
	var unit := "TELEGRAM" if gs.mode == "telegram" else "WORD"
	var prev := gs.previous_best
	if gs.words_completed == 0:
		return ["NO WORDS SENT", "TAP = DOT, HOLD = DASH. TRY AGAIN!", INK_RED, "NO QSO"]
	if pts == 0:
		return ["NO TELEGRAM DELIVERED", "KEY ONE WHOLE, WITH %d ERRORS AT MOST" % Controller.TELEGRAM_MAX_ERRORS, INK_AMBER, ""]
	if rank == 1 and pts > prev:
		return ["NEW STATION RECORD!", "BEST OF ALL %d OPERATORS IN THIS CLASS" % of, INK_RED, "NEW RECORD"]
	if prev >= 0 and pts > prev:
		return ["NEW PERSONAL BEST!", "+%d ABOVE YOUR PREVIOUS BEST OF %d %sS" % [pts - prev, prev, unit], INK_GREEN, "PERSONAL BEST"]
	if prev >= 0:
		var need := prev - pts + 1
		return ["SO CLOSE!" if need <= 2 else "SHIFT LOGGED", "%d MORE %s%s TO BEAT YOUR BEST OF %d" % [need, unit, "" if need == 1 else "S", prev], INK_BLUE, ""]
	if gs.returning:
		return ["FIRST SHIFT DONE!", "FIRST %s SHIFT. NOW BEAT IT!" % gs.class_name_of(gs.difficulty), INK_BLUE, ""]
	return ["FIRST SHIFT DONE!", "WELCOME TO THE LINE. NOW BEAT YOUR SCORE!", INK_BLUE, ""]

## LAST CALLERS as the station's logbook: a ruled paper page, every session
## newest first (that's what a BBS's last callers list is), and beside it
## the best operators of one class (TAB cycles the class).
func _draw_high_scores() -> void:
	draw_row(0, border_top(), Config.COLORS.border)
	draw_row(1, fmt("LAST CALLERS - STATION LOG OF LINKMEETUP#9"), Config.COLORS.title)
	draw_row(2, sep_heavy(), Config.COLORS.border)
	draw_row(rows - 4, fmt("- / TAB NEXT TABLE   ...-.- / -... / ESC MENU"), Config.COLORS.hint)
	draw_status_bar()
	var r := Rect2(offset_x + 3 * CHAR_W, offset_y + 3 * CHAR_H + 6, (cols - 6) * CHAR_W, (rows - 8) * CHAR_H)
	_draw_paper(r)
	_draw_coffee_ring(Vector2(r.end.x - 0.13 * r.size.x, r.end.y - 0.2 * r.size.y), minf(r.size.x, r.size.y) * 0.085)
	var small := font_size
	var adv := font.get_char_size(ord("M"), small).x
	var line_h := float(CHAR_H)
	var left := r.position.x + 44
	var y := r.position.y + 26
	_ink_text(left, y, "STATION LOG", roundi(small * 1.5), INK_RED)
	# columns of the log (in characters from `left`)
	var cols_x := {"date": 0, "time": 7, "call": 14, "class": 30, "words": 42, "err": 47}
	var best_x := left + 54 * adv
	y += 34
	var head := [["date", "DATE"], ["time", "TIME"], ["call", "CALLSIGN"], ["class", "CLASS"], ["words", "WRDS"], ["err", "ERR"]]
	for h in head:
		_ink_text(left + cols_x[h[0]] * adv, y, h[1], small, Color(INK, 0.7))
	_ink_text(best_x, y, "BEST %s" % GameState.class_name_of(GameState.high_score_difficulty), small, Color(INK, 0.7))
	# ruled lines and the red margin
	var first_line := y + line_h / 2.0
	var n_lines := int((r.end.y - 16 - first_line) / line_h)
	for i in n_lines + 1:
		_ci.draw_rect(Rect2(r.position.x + 10, first_line + i * line_h, r.size.x - 20, 1), Color(INK_BLUE, 0.25))
	_ci.draw_rect(Rect2(left - 14, r.position.y + 8, 2, r.size.y - 16), Color(INK_RED, 0.5))
	_ci.draw_rect(Rect2(best_x - 18, first_line, 1, n_lines * line_h), Color(INK, 0.3))
	var sessions := HighScores.all_sessions()
	if sessions.is_empty():
		_ink_text(left, first_line + line_h / 2.0, "NO CALLS LOGGED YET", small, Color(INK, 0.5))
	for i in mini(sessions.size(), n_lines):
		var s: Dictionary = sessions[i]
		var ly := first_line + (i + 0.5) * line_h
		var date := String(s.get("date", ""))  # YYYY-MM-DDTHH:MM:SS
		_ink_text(left + cols_x.date * adv, ly, date.substr(8, 2) + "." + date.substr(5, 2), small, INK)
		_ink_text(left + cols_x.time * adv, ly, date.substr(11, 5), small, INK)
		_ink_text(left + cols_x.call * adv, ly, String(s["nickname"]).to_upper().substr(0, 15), small, INK_BLUE)
		_ink_text(left + cols_x["class"] * adv, ly, GameState.class_name_of(String(s.get("difficulty", "easy"))), small, INK)
		_ink_text(left + cols_x.words * adv, ly, "%3d" % int(s["words_completed"]), small, INK)
		_ink_text(left + cols_x.err * adv, ly, "%3d" % int(s.get("errors", 0)), small, INK_RED if int(s.get("errors", 0)) > 0 else INK)
	var best := HighScores.best_per_operator(GameState.high_score_difficulty, n_lines)
	if best.is_empty():
		_ink_text(best_x, first_line + line_h / 2.0, "NOBODY YET", small, Color(INK, 0.5))
	for i in best.size():
		var b: Dictionary = best[i]
		var ly := first_line + (i + 0.5) * line_h
		var c: Color = INK_RED if i == 0 else INK
		_ink_text(best_x, ly, "%2d %s" % [i + 1, String(b["nickname"]).to_upper().substr(0, 10)], small, c)
		_ink_text(best_x + 14 * adv, ly, "%3d" % HighScores.points(b), small, c)
	_draw_dog_ear(r, 34.0)

## A mug was set down on the log once (twice, a little apart): faint rings of
## dried coffee, darker at the rim where it pooled, not quite closed.
func _draw_coffee_ring(c: Vector2, radius: float) -> void:
	var coffee := Color(0.45, 0.27, 0.1)
	_ci.draw_arc(c, radius, 0.4, TAU - 0.15, 64, Color(coffee, 0.16), 3.0, true)
	_ci.draw_arc(c, radius - 3.0, 0.0, TAU, 64, Color(coffee, 0.06), 4.0, true)
	_ci.draw_arc(c + Vector2(2, 1), radius + 1.5, 2.2, 4.6, 32, Color(coffee, 0.2), 1.5, true)
	_ci.draw_arc(c + Vector2(radius * 0.55, -radius * 0.3), radius * 0.98, 3.6, 5.6, 32, Color(coffee, 0.1), 2.0, true)

## The page's top right corner folded over: the corner cut away, its back
## (a shade darker, with a soft crease shadow) lying on the page.
func _draw_dog_ear(r: Rect2, fold: float) -> void:
	var tr := Vector2(r.end.x, r.position.y)
	var a := tr + Vector2(-fold, 0)
	var b := tr + Vector2(0, fold)
	_ci.draw_colored_polygon(PackedVector2Array([a, tr, b]), Config.COLORS.background)
	var corner := tr + Vector2(-fold, fold)
	_ci.draw_colored_polygon(PackedVector2Array([a + Vector2(2, 3), b + Vector2(2, 3), corner + Vector2(3, 4)]), Color(0, 0, 0, 0.18))
	_ci.draw_colored_polygon(PackedVector2Array([a, b, corner]), CARD_PAPER.darkened(0.14))
	_ci.draw_line(a, b, Color(0, 0, 0, 0.25), 1.0, true)

# ---------------------------------------------------------------- input

func _unhandled_input(event: InputEvent) -> void:
	if quitting or not (event is InputEventKey):
		return
	last_input_time = Time.get_ticks_msec() / 1000.0
	var key_event := event as InputEventKey
	if key_event.keycode == KEY_SPACE:
		if not key_event.echo:
			if key_event.pressed:
				_begin_morse_press(true)
			elif space_pressed:
				_morse_release(Time.get_ticks_msec() / 1000.0 - space_press_time)
		return
	if easter_egg.is_playing():
		if key_event.pressed and not key_event.echo:
			easter_egg.skip()
		return
	if key_event.pressed and not key_event.echo:
		_keypress_sound(key_event.keycode)
		if key_event.keycode == KEY_F11:
			_toggle_fullscreen()
			return
		_handle_keydown(key_event)

## Typewriter sounds for the keyboard: ESC returns the carriage, other keys
## click. SPACE is the Morse key (it has its sidetone).
func _keypress_sound(keycode: int) -> void:
	if keycode == KEY_SPACE:
		return
	if keycode == KEY_ESCAPE:
		Radio.carriage_return()
	else:
		Radio.key_click()

func _toggle_fullscreen() -> void:
	if DisplayServer.window_get_mode() == DisplayServer.WINDOW_MODE_FULLSCREEN:
		DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_WINDOWED)
	else:
		DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_FULLSCREEN)

func _handle_keydown(event: InputEventKey) -> void:
	var state := GameState.current_state
	if event.keycode == KEY_Q and event.ctrl_pressed and event.alt_pressed:
		_quit(KIOSK_EXIT_CODE)  # really close: the kiosk doesn't start it again
		return
	if event.keycode == KEY_M and state != GameState.State.NICKNAME_INPUT:
		_toggle_ether()
		return
	if state == GameState.State.MAIN_MENU:
		_menu_keydown(event)
	elif state == GameState.State.DIFFICULTY_SELECT:
		_difficulty_keydown(event)
	elif state == GameState.State.NICKNAME_INPUT:
		_nickname_keydown(event)
	elif state == GameState.State.READY:
		_ready_keydown(event)
	elif state == GameState.State.PLAYING:
		_game_keydown(event)
	elif state == GameState.State.PRACTICE:
		_practice_keydown(event)
	elif state == GameState.State.GAME_OVER:
		_game_over_keydown(event)
	elif state == GameState.State.HIGH_SCORES:
		_high_scores_keydown(event)
	elif state == GameState.State.SHIFT_END:
		if _is_enter(event.keycode):
			_skip_shift_end()

func _on_telegraph_down() -> void:
	last_input_time = Time.get_ticks_msec() / 1000.0
	_begin_morse_press(false)

func _on_telegraph_up(duration: float) -> void:
	last_input_time = Time.get_ticks_msec() / 1000.0
	if telegraph_pressed:
		_morse_release(duration)

func _begin_morse_press(from_space: bool) -> void:
	if quitting or space_pressed or telegraph_pressed:
		return
	var state := GameState.current_state
	if (state == GameState.State.GAME_OVER and not _qsl_keying_open()) \
			or (state == GameState.State.DIFFICULTY_SELECT and stamp_start >= 0.0) \
			or (state == GameState.State.NICKNAME_INPUT and _signing()):
		return
	space_pressed = from_space
	if from_space:
		space_press_time = Time.get_ticks_msec() / 1000.0
	telegraph_pressed = not from_space
	if easter_egg.is_playing():
		space_pressed = false
		telegraph_pressed = false
		easter_egg.skip()
		return
	_key_signal(true)
	if _key_command_screen():
		_menu_morse_press()
	elif state in [GameState.State.READY, GameState.State.PLAYING]:
		Controller.on_key_press()
	elif state == GameState.State.SHIFT_END:
		_skip_shift_end()
	elif state == GameState.State.PRACTICE:
		Controller.on_practice_key_press()

func _morse_release(duration: float) -> void:
	space_pressed = false
	telegraph_pressed = false
	_key_signal(false)
	if _key_command_screen():
		if key_press_state == GameState.current_state:
			_menu_morse_release(duration)
		key_press_state = -1
	elif GameState.current_state == GameState.State.PLAYING:
		Controller.on_key_release(duration)
	elif GameState.current_state == GameState.State.PRACTICE:
		Controller.on_practice_key_release(duration)
	elif GameState.current_state == GameState.State.READY:
		TelegraphKey.set_needle(0.0)
		if duration >= LONG_KEY_HOLD:
			GameState.change_state(GameState.State.MAIN_MENU)
		elif GameState.connection_phase >= 2:
			Controller.start_game_from_ready()
		else:
			Controller.on_ready_key_release(duration)
	elif GameState.current_state == GameState.State.GAME_OVER:
		_qsl_key_release(duration)

func _on_input_state_changed() -> void:
	abort_armed_until = 0.0
	space_pressed = false
	telegraph_pressed = false
	key_press_state = -1
	_key_signal(false)
	tape.key(false)
	TelegraphKey.set_needle(0.0)
	_sync_key_command_screen()

## Screens the key drives as a command menu, not as a Morse key.
func _key_command_screen() -> bool:
	return GameState.current_state in [GameState.State.MAIN_MENU, GameState.State.DIFFICULTY_SELECT,
		GameState.State.NICKNAME_INPUT, GameState.State.HIGH_SCORES]

## Stamp the chosen class for either input device.
func _select_license() -> void:
	if stamp_start >= 0.0:
		return
	var action := GameState.get_selected_menu_action()
	if action in ["easy", "hard", "telegram"]:
		stamp_class = action
		stamp_start = Time.get_ticks_msec() / 1000.0
		Radio.stop_cw()
		Radio.stamp()

## The key's CONFIRM command on the callsign screen: sign a non-empty callsign.
func _accept_nickname() -> void:
	if _signing():
		return
	if GameState.confirm_nickname():
		_start_signing()

func _is_enter(keycode: int) -> bool:
	return keycode == KEY_ENTER or keycode == KEY_KP_ENTER

## No way out of the menu but Ctrl+Alt+Q (see _handle_keydown): it's a kiosk.
func _menu_keydown(event: InputEventKey) -> void:
	if event.keycode == KEY_UP:
		GameState.move_menu_selection(-1)
	elif event.keycode == KEY_DOWN:
		GameState.move_menu_selection(1)
	elif _is_enter(event.keycode):
		_run_menu_action(GameState.get_selected_menu_action())
	elif event.unicode > 0:
		var i := _hotkey_index(GameState.menu_options, char(event.unicode))
		if i >= 0:
			GameState.selected_menu_index = i
			_run_menu_action(GameState.get_selected_menu_action())

func _run_menu_action(action: String) -> void:
	menu_sequence = ""
	menu_decoded = ""
	if action == "start":
		GameState.mode = "words"
		GameState.change_state(GameState.State.DIFFICULTY_SELECT)
	elif action == "practice":
		Controller.start_practice_mode()
	elif action == "high_scores":
		GameState.change_state(GameState.State.HIGH_SCORES)

func _hotkey_index(options: Array[Dictionary], letter: String) -> int:
	for i in options.size():
		if options[i]["key"] == letter.to_upper():
			return i
	return -1

func _difficulty_keydown(event: InputEventKey) -> void:
	if stamp_start >= 0.0:
		return  # being stamped; the license goes in by itself
	if event.keycode == KEY_ESCAPE or event.keycode == KEY_B:
		GameState.change_state(GameState.State.MAIN_MENU)
	elif event.keycode == KEY_UP or event.keycode == KEY_LEFT:
		GameState.move_menu_selection(-1)
	elif event.keycode == KEY_DOWN or event.keycode == KEY_RIGHT:
		GameState.move_menu_selection(1)
	elif _is_enter(event.keycode) or (event.unicode > 0 and _select_difficulty_hotkey(char(event.unicode))):
		_select_license()

func _select_difficulty_hotkey(letter: String) -> bool:
	var i := _hotkey_index(GameState.difficulty_options, letter)
	if i >= 0:
		GameState.selected_difficulty_index = i
	return i >= 0

func _nickname_keydown(event: InputEventKey) -> void:
	if _signing():
		return  # the examiner is signing; the shift starts by itself
	if event.keycode == KEY_ESCAPE:
		GameState.change_state(GameState.State.MAIN_MENU)
	elif _is_enter(event.keycode):
		_accept_nickname()
	elif event.keycode == KEY_BACKSPACE:
		GameState.remove_nickname_char()
	elif event.unicode > 0:
		var c := char(event.unicode)
		if ALLOWED_NICK_CHARS.find(c) != -1:
			GameState.add_nickname_char(c)

func _ready_keydown(event: InputEventKey) -> void:
	if event.keycode == KEY_ESCAPE:
		GameState.change_state(GameState.State.MAIN_MENU)

func _game_keydown(event: InputEventKey) -> void:
	if event.keycode == KEY_ESCAPE:
		_request_abort(false)
	elif event.keycode == KEY_C:
		Controller.clear_current_input()
		tape.cancel_letter()

func _abort_armed() -> bool:
	return Time.get_unix_time_from_system() < abort_armed_until

func _request_abort(by_morse: bool) -> void:
	if _abort_armed() and abort_by_morse == by_morse:
		abort_armed_until = 0.0
		GameState.change_state(GameState.State.MAIN_MENU)
	else:
		abort_by_morse = by_morse
		abort_armed_until = Time.get_unix_time_from_system() + (KEY_ABORT_CONFIRM_SECONDS if by_morse else ABORT_CONFIRM_SECONDS)

func _toggle_ether() -> void:
	Radio.toggle_ether()
	if not Radio.enable_ether:
		_cut_receptions()

func _skip_shift_end() -> void:
	if Time.get_unix_time_from_system() - GameState.shift_end_time >= Config.SHIFT_END_SKIP_AFTER:
		Controller.show_qsl()

func _practice_keydown(event: InputEventKey) -> void:
	if event.keycode == KEY_ESCAPE:
		Controller.leave_practice()
		GameState.change_state(GameState.State.MAIN_MENU)
	elif event.keycode == KEY_TAB:
		Controller.toggle_practice_mode()
		tape.clear()
	elif _is_enter(event.keycode):
		Controller.replay_practice_sound()
	elif event.keycode == KEY_C:
		Controller.clear_practice_input()
		tape.cancel_letter()

## ENTER: another shift with the same callsign and class (via the key check);
## L: the station log; ESC: back to the menu.
func _game_over_keydown(event: InputEventKey) -> void:
	if event.keycode == KEY_ESCAPE:
		GameState.change_state(GameState.State.MAIN_MENU)
	elif _is_enter(event.keycode):
		_qsl_again()
	elif event.keycode == KEY_L:
		GameState.change_state(GameState.State.HIGH_SCORES)

## On the QSL card the telegraph key (or SPACE) answers too: a dot for
## another shift, a dash back to the menu, or a long hold for the log. Only presses that start once the
## card has been up QSL_KEY_DELAY, so the press that skipped END OF SHIFT
## doesn't count.
const QSL_KEY_DELAY := 1.0

func _qsl_keying_open() -> bool:
	return Time.get_unix_time_from_system() - GameState.qsl_shown_time >= QSL_KEY_DELAY

func _qsl_key_release(duration: float) -> void:
	if duration >= LONG_KEY_HOLD:
		GameState.change_state(GameState.State.HIGH_SCORES)
	elif Rhythm.is_dot(duration):
		_qsl_again()
	else:
		GameState.change_state(GameState.State.MAIN_MENU)

## Another shift with the same callsign and class (via the key check).
func _qsl_again() -> void:
	GameState.previous_best = HighScores.previous_best(GameState.nickname, GameState.difficulty)
	GameState.returning = HighScores.has_played(GameState.nickname)
	Controller.start_new_game()

func _high_scores_keydown(event: InputEventKey) -> void:
	if event.keycode == KEY_ESCAPE:
		GameState.change_state(GameState.State.MAIN_MENU)
	elif event.keycode == KEY_TAB:
		GameState.switch_high_score_difficulty()

# ---------------------------------------------------------------- menu Morse

## The menu decodes with the same adaptive timing as play (Rhythm), so a
## hand that has just sped up in a shift is understood here too.
func _menu_morse_press() -> void:
	_sync_key_command_screen()
	Rhythm.on_press(not menu_sequence.is_empty())
	menu_last_element = -1.0  # no letter ends while the key is down
	key_press_state = GameState.current_state

func _menu_morse_release(duration: float) -> void:
	menu_sequence += "." if Rhythm.on_release(duration) else "-"
	menu_last_element = Time.get_unix_time_from_system()

## Decodes Morse keyed on the command screens (main menu, class select,
## callsign, station log) after the inter-letter pause. A screen change drops
## an unfinished sequence so its release doesn't land on the next screen.
func _sync_key_command_screen() -> void:
	var state := GameState.current_state
	if state != key_command_state:
		key_command_state = state
		menu_sequence = ""
		menu_decoded = ""
		menu_last_element = -1.0

func _update_key_commands() -> void:
	_sync_key_command_screen()
	if not _key_command_screen():
		return
	var now := Time.get_unix_time_from_system()
	if menu_last_element < 0.0:
		return
	var idle := now - menu_last_element
	if not menu_sequence.is_empty() and idle >= Rhythm.letter_gap():
		var pattern := Rhythm.settle(menu_sequence)
		menu_sequence = ""
		_on_key_command(pattern)
	elif menu_sequence.is_empty() and idle >= MENU_MORSE_IDLE_CLEAR:
		menu_decoded = ""
		menu_last_element = -1.0

func _on_key_command(pattern: String) -> void:
	match GameState.current_state:
		GameState.State.MAIN_MENU:
			_menu_key_command(pattern)
		GameState.State.DIFFICULTY_SELECT:
			_difficulty_key_command(pattern)
		GameState.State.NICKNAME_INPUT:
			_nickname_key_command(pattern)
		GameState.State.HIGH_SCORES:
			_high_scores_key_command(pattern)

func _menu_key_command(pattern: String) -> void:
	if pattern in [Morse.HH, Morse.AS]:
		menu_decoded = ""
		menu_last_element = -1.0
		if pattern == Morse.AS:
			_toggle_ether()
		return
	var letter := Morse.decode(pattern)
	var action: String = {"S": "start", "R": "practice", "L": "high_scores"}.get(letter, "")
	if not action.is_empty():
		_run_menu_action(action)
		return
	menu_decoded = (menu_decoded + (letter if not letter.is_empty() else "?")).right(12)
	for code in EASTER_EGG_CODES:
		if menu_decoded.ends_with(code):
			menu_decoded = ""
			menu_last_element = -1.0
			easter_egg.play(code)
			return

## Class select: N NOVICE, X EXTRA, T TELEGRAPHER, B back to the menu.
func _difficulty_key_command(pattern: String) -> void:
	if stamp_start >= 0.0:
		return
	match pattern:
		"-.":
			GameState.selected_difficulty_index = 0
			_select_license()
		"-..-":
			GameState.selected_difficulty_index = 1
			_select_license()
		"-":
			GameState.selected_difficulty_index = 2
			_select_license()
		"-...", Morse.SK:
			GameState.change_state(GameState.State.MAIN_MENU)

## Callsign: letters, digits and hyphen; AR confirms, HH deletes, SK goes back.
func _nickname_key_command(pattern: String) -> void:
	if _signing():
		return
	match pattern:
		".-.-.":
			_accept_nickname()
			return
		Morse.HH:
			GameState.remove_nickname_char()
			return
		Morse.SK:
			GameState.change_state(GameState.State.MAIN_MENU)
			return
	var letter := Morse.decode(pattern)
	if letter.is_empty():
		return
	if ALLOWED_NICK_CHARS.find(letter) != -1:
		GameState.add_nickname_char(letter)

## Station log: T cycles the table, B returns to the menu.
func _high_scores_key_command(pattern: String) -> void:
	match pattern:
		"-":
			GameState.switch_high_score_difficulty()
		"-...", Morse.SK:
			GameState.change_state(GameState.State.MAIN_MENU)

func _blink() -> bool:
	return Time.get_ticks_msec() % 1000 < 500

func _draw_menu_dynamic() -> void:
	_draw_ether_monitor()
	_draw_menu_morse(ETHER_ROW - 1)

func _draw_menu_morse(row: int) -> void:
	const LABEL := "MORSE INPUT:"
	const LEFT := 3
	var text_col := LEFT + LABEL.length() + 2
	draw_text_at(LEFT, row, LABEL, Config.COLORS.hint)
	draw_text_at(text_col, row, menu_decoded, Config.COLORS.text)
	var marks_col := text_col + menu_decoded.length() + (2 if not menu_decoded.is_empty() else 0)
	_draw_command_marks(marks_col, row, menu_sequence, Config.COLORS.morse)

func _draw_command_marks(col: int, row: int, pattern: String, color: Color) -> void:
	var x := offset_x + col * CHAR_W
	var y := offset_y + row * CHAR_H + CHAR_H / 2.0
	# Budget for a dash and its gap per mark so even a stuck key burst fits.
	var max_marks := int((cols - 2 - col) * CHAR_W / (4.0 * HINT_MORSE_UNIT))
	_draw_morse(x, y, pattern.left(maxi(0, max_marks)), HINT_MORSE_UNIT, color)

# ---------------------------------------------------------------- ether monitor

func _on_transmission(rx: Dictionary) -> void:
	if not Radio.enable_ether:
		return  # receiver off: nothing copied
	# where on the scale this station is: it stays there when the dial moves
	rx["scale_pos"] = dial_pos + PASSBAND * (inverse_lerp(450.0, 1340.0, float(rx["freq"])) - 0.5)
	receptions.append(rx)
	if receptions.size() > ETHER_LOG_SIZE:
		receptions.pop_front()

## Receiver switched off: whatever was being copied stops where it is.
func _cut_receptions() -> void:
	var now := Time.get_ticks_msec() / 1000.0
	for rx in receptions:
		rx["cut"] = minf(rx.get("cut", INF), now - rx["start"])

## Lines on screen, oldest first: [year, text copied so far, still
## receiving, signal dB, source]. Only as many as there are rows for.
func _ether_lines() -> Array:
	var now := Time.get_ticks_msec() / 1000.0
	var out := []
	for rx in receptions:
		var cut: float = rx.get("cut", INF)
		var elapsed: float = minf(now - rx["start"], cut)
		var marks: Array = rx["marks"]
		var got := ""
		for m in marks:
			if m[0] > elapsed:
				break
			got = m[1]
		if got.is_empty():
			continue
		out.append([rx["year"], got, elapsed < cut and elapsed < marks[-1][0] + 0.3, rx["db"], rx["source"]])
	return out.slice(maxi(0, out.size() - TAPE_LINES))

## One strike per newly printed character, and a line feed when a new
## message starts printing. At most one strike per update (15 Hz).
func _line_feed_step() -> int:
	var t := Time.get_unix_time_from_system() - line_fed_at
	return mini(int(t / LINE_FEED_SECONDS * 6.0), 6)

func _teleprinter_sounds() -> void:
	var now := Time.get_ticks_msec() / 1000.0
	var fed := false
	var struck := false
	for rx in receptions:
		var elapsed: float = minf(now - float(rx["start"]), float(rx.get("cut", INF)))
		var n := 0
		for m in rx["marks"]:
			if float(m[0]) > elapsed:
				break
			n = String(m[1]).length()
		var before: int = rx.get("printed", 0)
		if n > 0 and before == 0:
			fed = true
		elif n > before:
			struck = true
		rx["printed"] = n
	if fed:
		Radio.line_feed()
		line_fed_at = Time.get_unix_time_from_system()
	elif struck:
		Radio.print_strike()

## Stations sending right now: [place in the passband 0..1, key down]. Each
## station stays at its spot on the scale, so when the dial is retuned the
## marks slide across the passband (and drop out past its edges). Stepped
## so the dynamic layer only redraws when it changes.
func _stations_on_dial() -> Array:
	var now := Time.get_ticks_msec() / 1000.0
	var out := []
	if not Radio.enable_ether:
		return out
	for rx in receptions:
		if rx.has("cut"):
			continue
		var keying: Array = rx.get("keying", [])
		var t: float = now - float(rx["start"])
		if keying.is_empty() or t > float(keying[-1][1]):
			continue
		var down := false
		for iv in keying:
			if t < float(iv[0]):
				break
			if t <= float(iv[1]):
				down = true
				break
		var place: float = (float(rx.get("scale_pos", dial_pos)) - dial_pos) / PASSBAND + 0.5
		if place < 0.0 or place > 1.0:
			continue  # tuned off it: out of the passband
		out.append([snappedf(place, 0.01), down])
	return out

## Main menu: the needle swings on each mark of the stations in the passband,
## in step with the audio (the same keying the dial marks show).
func _update_menu_needle() -> void:
	if GameState.current_state != GameState.State.MAIN_MENU:
		if menu_needle:
			menu_needle = false
			TelegraphKey.set_needle(0.0)
		return
	menu_needle = true
	var down := false
	if not Radio.egg_active:
		for st in _stations_on_dial():
			if st[1]:
				down = true
				break
	TelegraphKey.set_needle(Config.NEEDLE_DEFLECTION if down else 0.0)

## S-meter on the ether bus: fast attack, slow release, like a needle.
## Sampled at S_METER_HZ so the menu redraws at that rate at most.
func _update_s_meter() -> void:
	if GameState.current_state != GameState.State.MAIN_MENU:
		return
	var now := Time.get_ticks_msec() / 1000.0
	if now < s_meter_next:
		return
	s_meter_next = now + 1.0 / S_METER_HZ
	# Measured on the Pi: hiss alone peaks around -25 dB (S1-S2), the
	# loudest stations around -14 dB (S9).
	var level := clampf((Radio.ether_level_db() + 27.0) / 13.0 * 9.0, 0.0, 9.0)
	s_meter = level if level > s_meter else lerpf(s_meter, level, 0.25)
	s_meter_level = roundi(s_meter)
	# the operator touches the tuning knob now and then
	if now >= dial_next_retune:
		if dial_next_retune > 0.0:
			var step := randf_range(0.04, 0.08) * (1.0 if randf() < 0.5 else -1.0)
			var target := clampf(dial_target + step, 0.35, 0.65)
			if absf(target - dial_target) > 0.01:
				Radio.tuning(target > dial_target)
			dial_target = target
		dial_next_retune = now + randf_range(RETUNE_EVERY.x, RETUNE_EVERY.y)
	dial_pos = lerpf(dial_pos, dial_target, 0.06)
	_teleprinter_sounds()

## The ether monitor as a receiver: on the left its front panel (a lit
## tuning dial whose pointer drifts to the station being copied, an analog
## S-meter, the RX lamp), on the right the teleprinter's paper with what it
## copied, line by line.
const RX_PANEL_COLS := 30
const TAPE_LINES := 3
const PANEL_METAL := Color8(36, 38, 44)
const PANEL_EDGE := Color8(88, 90, 100)
const DIAL_GLASS := Color8(46, 30, 8)

func _draw_ether_monitor() -> void:
	var top := offset_y + ETHER_ROW * CHAR_H + 3
	var h := (rows - 3 - ETHER_ROW) * CHAR_H - 8
	var small := font_size - 4
	var adv := font.get_char_size(ord("M"), small).x
	var on := Radio.enable_ether
	var g := rx_glow   # 0 = cold, 1 = fully lit
	# --- receiver front panel
	var panel := Rect2(offset_x + 2 * CHAR_W, top, RX_PANEL_COLS * CHAR_W, h)
	_ci.draw_rect(panel, PANEL_METAL)
	_ci.draw_rect(Rect2(panel.position, Vector2(panel.size.x, 2)), PANEL_EDGE)
	_ci.draw_rect(Rect2(panel.position, Vector2(2, panel.size.y)), PANEL_EDGE)
	_ci.draw_rect(Rect2(panel.position + Vector2(0, panel.size.y - 2), Vector2(panel.size.x, 2)), Color(0, 0, 0, 0.6))
	for c in [panel.position + Vector2(6, 6), Vector2(panel.end.x - 6, panel.position.y + 6),
			Vector2(panel.position.x + 6, panel.end.y - 6), panel.end - Vector2(6, 6)]:
		_ci.draw_circle(c, 2.5, PANEL_EDGE, true, -1.0, true)
	# tuning dial: lit glass, scale, pointer
	var dial := Rect2(panel.position + Vector2(14, 8), Vector2(panel.size.x - 28, h * 0.42))
	_ci.draw_rect(dial, DIAL_GLASS.darkened(0.5 * (1.0 - g)))
	_ci.draw_rect(dial, Color(Config.COLORS.morse, 0.18 * g))
	var glow: Color = Color(Config.COLORS.hint, 0.4).lerp(Config.COLORS.morse, g)
	var margin := 26.0   # room for the end labels
	for k in 41:
		var x := dial.position.x + margin + (dial.size.x - 2 * margin) * k / 40.0
		var tall := k % 10 == 0
		_ci.draw_rect(Rect2(x, dial.end.y - (9 if tall else 4), 1, 9 if tall else 4), Color(glow, 0.8))
		if tall:
			var lbl := "7.%03d" % k if k == 0 else ".%03d" % k
			_ink_text_centered(x, dial.position.y + dial.size.y * 0.38, lbl, small, Color(glow, 0.9))
	var scale_w := dial.size.x - 2 * margin
	var px := dial.position.x + margin + scale_w * dial_pos
	if g > 0.0:
		# passband: what the receiver hears, a lighter band around the pointer
		var pb := Rect2(px - scale_w * PASSBAND / 2.0, dial.position.y + 2, scale_w * PASSBAND, dial.size.y - 4)
		_ci.draw_rect(pb, Color(Config.COLORS.morse, 0.12 * g))
		# each station on the air: a mark at its pitch, bright while its key is down
		for st in _stations_on_dial():
			var mx: float = px + scale_w * PASSBAND * (float(st[0]) - 0.5)
			var bright: bool = st[1]
			var c: Color = Color(Color8(255, 240, 180), g) if bright else Color(Config.COLORS.morse, 0.35 * g)
			_ci.draw_rect(Rect2(mx - 2, dial.position.y + dial.size.y * 0.55, 4, dial.size.y * 0.3), c)
			if bright:
				_ci.draw_rect(Rect2(mx - 4, dial.position.y + dial.size.y * 0.5, 8, dial.size.y * 0.4), Color(Config.COLORS.morse, 0.25))
	_ci.draw_rect(Rect2(px - 1, dial.position.y + 2, 2, dial.size.y - 4), Color8(230, 60, 40))
	_ci.draw_rect(Rect2(dial.position - Vector2(1, 1), dial.size + Vector2(2, 2)), Color(0, 0, 0, 0.7), false, 1.0)
	# S-meter: a cream face with an arc scale and a needle
	var meter := Rect2(panel.position.x + 14, dial.end.y + 6, 120, panel.end.y - dial.end.y - 12)
	_ci.draw_rect(meter, CARD_PAPER)
	var pivot := Vector2(meter.get_center().x, meter.end.y - 3)
	var radius := minf(meter.size.x * 0.46, meter.size.y - 6)
	for k in 10:
		var t := k / 9.0
		var ang := lerpf(PI * 1.15, PI * 1.85, t)
		var dir := Vector2(cos(ang), sin(ang))
		var col: Color = INK_RED if k >= 7 else INK
		_ci.draw_line(pivot + dir * (radius - 5), pivot + dir * radius, col, 1.5)
	_ink_text(meter.position.x + 3, meter.position.y + 7, "S", small - 2, INK)
	var needle_t := clampf(s_meter / 9.0, 0.0, 1.0) * g
	var nang := lerpf(PI * 1.15, PI * 1.85, needle_t)
	_ci.draw_line(pivot, pivot + Vector2(cos(nang), sin(nang)) * (radius - 2), Color8(20, 18, 30), 1.5, true)
	_ci.draw_circle(pivot, 2.5, INK, true, -1.0, true)
	# RX lamp and the mute key
	var receiving := false
	for l in _ether_lines():
		if l[2]:
			receiving = true
	var lamp := Vector2(meter.end.x + 22, meter.get_center().y - 2)
	var lamp_lit := g if receiving else 0.0
	_ci.draw_circle(lamp, 5.0, Color8(30, 50, 34).lerp(Config.COLORS.accent, lamp_lit), true, -1.0, true)
	if lamp_lit > 0.0:
		_ci.draw_circle(lamp, 9.0, Color(Config.COLORS.accent, 0.25 * lamp_lit), true, -1.0, true)
	_ink_text(lamp.x + 10, lamp.y, "RX", small, Color(Config.COLORS.hint, 0.8))
	var key_lbl := "[M] MUTE" if on else "[M] ON"
	_ink_text(panel.end.x - 10 - key_lbl.length() * adv, meter.end.y - 6, key_lbl, small, Color(Config.COLORS.hint, 0.7))
	# --- teleprinter: paper coming up out from behind the platen roller
	var roller_h := 16.0
	var paper := Rect2(panel.end.x + 18, top, offset_x + (cols - 2) * CHAR_W - panel.end.x - 26, h - roller_h + 2)
	_ci.draw_rect(paper, CARD_PAPER)
	_ci.draw_texture_rect(paper_grain, paper, true)
	var roller := Rect2(paper.position.x - 10, paper.end.y - 4, paper.size.x + 20, roller_h)
	_ci.draw_rect(roller, Color8(28, 28, 32))
	_ci.draw_rect(Rect2(roller.position + Vector2(0, 2), Vector2(roller.size.x, 2)), Color8(90, 92, 100))
	_ci.draw_rect(Rect2(roller.position + Vector2(0, roller.size.y - 3), Vector2(roller.size.x, 3)), Color(0, 0, 0, 0.6))
	for kx in [roller.position.x - 6, roller.end.x - 2]:   # the knobs at its ends
		_ci.draw_rect(Rect2(kx, roller.position.y - 3, 8, roller.size.y + 6), Color8(58, 60, 66))
		_ci.draw_rect(Rect2(kx + 1, roller.position.y - 2, 2, roller.size.y + 4), Color8(110, 112, 120))
	# the machine's name, raised lettering on the roller bar
	var plate := "TELEPRINTER - HISTORIC TRAFFIC"
	var plate_size := small - 4
	var pcx := roller.get_center().x
	var pcy := roller.get_center().y + 1
	_ink_text_centered(pcx + 1, pcy + 1, plate, plate_size, Color(0, 0, 0, 0.7))
	_ink_text_centered(pcx, pcy, plate, plate_size, Color8(150, 152, 160))
	var line_h := paper.size.y / TAPE_LINES
	# right after a line feed the lines are still sliding up
	var feed := clampf((Time.get_unix_time_from_system() - line_fed_at) / LINE_FEED_SECONDS, 0.0, 1.0)
	var slide := line_h * (1.0 - feed)
	var pl := paper.position.x + 10
	if not on:
		_ink_text(pl, paper.position.y + line_h * 0.55, "RECEIVER OFF", small, Color(INK, 0.5))
		return
	var max_chars := int((paper.end.x - pl - 6 * adv) / adv) - 1
	var lines := _ether_lines()
	for i in lines.size():
		var l: Array = lines[i]
		var y := paper.position.y + 2.0 + (line_h - 2.0) * (i + 0.45) + slide
		if y > paper.end.y - 4:
			continue
		var rcv: bool = l[2]
		_ink_text(pl, y, String(l[0]), small, INK_RED)
		var text: String = String(l[1]).right(max_chars)
		var tx := pl + 6 * adv
		var end := _ink_text(tx, y, text, small, INK if rcv else Color(INK, 0.6))
		if rcv:
			if _blink():
				_ci.draw_rect(Rect2(end + 1, y - small * 0.45, adv * 0.8, small * 0.9), INK)
		else:
			var src := " - " + String(l[4])
			if text.length() + src.length() <= max_chars:
				_ink_text(end, y, src, small, Color(INK, 0.35))

# ---------------------------------------------------------------- key, tape

## One place for "the Morse key went down/up", from SPACE or the telegraph
## key: the sidetone follows it everywhere, the tape only during play.
# ---------------------------------------------------------------- desk details

func _log_typed_chars() -> int:
	return log_typed_from + maxi(0, int((Time.get_ticks_msec() / 1000.0 - log_typed_at) * LOG_TYPE_CPS))

func _log_feed_step() -> int:
	return mini(int((Time.get_ticks_msec() / 1000.0 - log_fed_at) / LOG_FEED_SECONDS * 6.0), 6)

## The log's lines, oldest first, each a list of [column, text, ink].
func _log_lines() -> Array:
	return _telegram_log_lines() if GameState.mode == "telegram" else _word_log_lines()

func _word_log_lines() -> Array:
	var out := []
	var entries := GameState.transmission_log
	for n in entries.size():
		var e: Dictionary = entries[n]
		var sent: bool = e.sent
		var errs: int = e.errors
		var parts := [[0, "#%03d" % (n + 1), INK_RED], [6, String(e.word), INK],
			[18, "SENT" if sent else "LOST - TIME OUT", INK_GREEN if sent else INK_RED]]
		if sent:
			parts.append([25, "%4.1fs" % e.seconds, Color(INK, 0.6)])
			parts.append([33, "CLEAN" if errs == 0 else "%d ERR" % errs, INK_GREEN if errs == 0 else INK_RED])
		if int(e.bonus) > 0:
			parts.append([41, "+%ds BONUS" % int(e.bonus), INK_BLUE])
		out.append(parts)
	return out

## TELEGRAMS mode: a telegram per line - year, its words as they're sent
## (a word lost to the clock faint red) and, once it's over, who sent it
## and how it went. A long one wraps onto more lines, as a teleprinter
## would, so a new word only ever adds to the end. Every word dealt is one
## transmission_log entry, so each telegram's words are the next `total`
## entries; the one being keyed has the rest.
func _telegram_log_lines() -> Array:
	var out := []
	var entries := GameState.transmission_log
	var width := _log_width()
	var i := 0
	for tg: Dictionary in GameState.telegrams:
		var status := ["%d/%d WORDS - INCOMPLETE" % [tg.sent, tg.total], INK_AMBER]
		if tg.delivered:
			status = ["NEW! DELIVERED" if tg.get("new", false) else "DELIVERED", INK_GREEN]
		elif int(tg.sent) == int(tg.total):
			status = ["%d ERRORS - REJECTED" % tg.errors, INK_RED]
		out.append_array(_telegram_lines(tg.year, tg.source, entries.slice(i, i + int(tg.total)), status, width))
		i += int(tg.total)
	# the telegram being keyed, from its first word: until then the last
	# one's line is the newest (its status types out, then the sheet feeds)
	if i < entries.size() and not Words.telegram.is_empty():
		out.append_array(_telegram_lines(Words.telegram[0], Words.telegram[1], entries.slice(i), [], width))
	return out

const TELEGRAM_TEXT_COL := 6

func _telegram_lines(year: String, source: String, words: Array, status: Array, width: int) -> Array:
	var lines := []
	var parts := [[0, year, INK_RED]]
	var col := TELEGRAM_TEXT_COL
	for w: Dictionary in words:
		var word := String(w.word)
		if col > TELEGRAM_TEXT_COL and col + word.length() > width:
			lines.append(parts)
			parts = []
			col = TELEGRAM_TEXT_COL
		parts.append([col, word, INK if w.sent else Color(INK_RED, 0.55)])
		col += word.length() + 1
	if not status.is_empty():
		var text: String = status[0]
		var status_col := width - text.length()
		# who sent it, faint after the text (as on the menu's teleprinter)
		var from := "- " + source
		if col + from.length() <= status_col - 2:
			parts.append([col, from, Color(INK, 0.35)])
		elif col > status_col - 1:
			# no room left for the status: a line of its own, with the sender
			lines.append(parts)
			parts = []
			if TELEGRAM_TEXT_COL + from.length() <= status_col - 2:
				parts.append([TELEGRAM_TEXT_COL, from, Color(INK, 0.35)])
		parts.append([status_col, text, status[1]])
	lines.append(parts)
	return lines

## Columns that fit on the sheet.
func _log_width() -> int:
	return int((_log_sheet_rect().size.x - 24) / font.get_char_size(ord("M"), font_size).x)

## The head carries over a blank stretch at once (a status at the right
## edge, a wrapped line's indent): from `from` to the next character.
static func _skip_blanks(text: String, from: int) -> int:
	while from < text.length() and text[from] == " ":
		from += 1
	return from

## A line as plain text (its columns filled in), to see what changed.
static func _line_text(parts: Array) -> String:
	var out := ""
	for part: Array in parts:
		var col: int = part[0]
		if out.length() < col:
			out += " ".repeat(col - out.length())
		out = out.substr(0, col) + String(part[1])
	return out

## The transmission log's sheet (rows LOG_TOP_ROW..+LOG_ROWS) and the
## roller it comes out of, on the static layer.
func _log_sheet_rect() -> Rect2:
	var top := offset_y + LOG_TOP_ROW * CHAR_H + 2
	return Rect2(offset_x + 2 * CHAR_W + 4, top, (cols - 4) * CHAR_W - 8, LOG_ROWS * CHAR_H - LOG_ROLLER_H)

const LOG_ROLLER_H := 16.0
const LOG_LINES := 6

func _draw_log_sheet() -> void:
	var paper := _log_sheet_rect()
	_ci.draw_rect(paper, CARD_PAPER)
	_ci.draw_texture_rect(paper_grain, paper, true)
	var roller := Rect2(paper.position.x - 10, paper.end.y - 4, paper.size.x + 20, LOG_ROLLER_H)
	_ci.draw_rect(roller, Color8(28, 28, 32))
	_ci.draw_rect(Rect2(roller.position + Vector2(0, 2), Vector2(roller.size.x, 2)), Color8(90, 92, 100))
	_ci.draw_rect(Rect2(roller.position + Vector2(0, roller.size.y - 3), Vector2(roller.size.x, 3)), Color(0, 0, 0, 0.6))
	for kx in [roller.position.x - 6, roller.end.x - 2]:
		_ci.draw_rect(Rect2(kx, roller.position.y - 3, 8, roller.size.y + 6), Color8(58, 60, 66))
		_ci.draw_rect(Rect2(kx + 1, roller.position.y - 2, 2, roller.size.y + 4), Color8(110, 112, 120))
	var plate := "TELEPRINTER - STATION LOG"
	var pc := roller.get_center() + Vector2(0, 1)
	_ink_text_centered(pc.x + 1, pc.y + 1, plate, font_size - 4, Color(0, 0, 0, 0.7))
	_ink_text_centered(pc.x, pc.y, plate, font_size - 4, Color8(150, 152, 160))

## The log's lines on the sheet, oldest at the top, the newest by the roller
## and still being typed; right after a new one the sheet is feeding up.
func _draw_log_lines() -> void:
	var paper := _log_sheet_rect()
	var small := font_size
	var adv := font.get_char_size(ord("M"), small).x
	var line_h := paper.size.y / LOG_LINES
	var pl := paper.position.x + 12
	var lines := _log_lines()
	if lines.is_empty():
		var ey := paper.position.y + 2.0 + (line_h - 2.0) * (LOG_LINES - 1 + 0.45)
		_ink_text(pl, ey, "... AWAITING FIRST TRANSMISSION", small, Color(INK, 0.4))
		return
	var feed := clampf((Time.get_ticks_msec() / 1000.0 - log_fed_at) / LOG_FEED_SECONDS, 0.0, 1.0)
	var slide := line_h * (1.0 - feed)
	var shown := mini(lines.size(), LOG_LINES)
	var typing := GameState.current_state == GameState.State.PLAYING
	for i in shown:
		var n := lines.size() - shown + i
		var y := paper.position.y + 2.0 + (line_h - 2.0) * (LOG_LINES - shown + i + 0.45) + slide
		if y > paper.end.y - 4:
			continue
		var newest := n == lines.size() - 1
		var parts: Array = lines[n]
		var line_len := _line_text(parts).length()
		var upto := mini(_log_typed_chars(), line_len) if newest and typing else line_len
		var end := pl + upto * adv
		for part: Array in parts:
			var col: int = part[0]
			if col >= upto:
				break
			end = _ink_text(pl + col * adv, y, String(part[1]).substr(0, upto - col), small, part[2])
		if newest and typing and upto < line_len:
			_ci.draw_rect(Rect2(pl + upto * adv + 1, y - small * 0.45, adv * 0.8, small * 0.9), Color(INK, 0.5))  # the type head

## Follows the log: a new line feeds the sheet up and types out; a changed
## newest line (a telegram's next word, its status) types from where it
## changed. A typebar strike per printed character (not the spaces), at
## most one a frame.
func _update_log_typing() -> void:
	var lines := _log_lines()
	var n := lines.size()
	var text := _line_text(lines[-1]) if n > 0 else ""
	var now := Time.get_ticks_msec() / 1000.0
	if GameState.current_state != GameState.State.PLAYING or n < log_seen:
		# not typing, or a new shift cleared the log: shown as it is
		log_seen = n
		log_text_seen = text
		log_typed_from = text.length()
		log_struck = text.length()
		if GameState.current_state != GameState.State.PLAYING:
			return
	if n > log_seen:
		log_seen = n
		log_fed_at = now
		log_typed_at = now + LOG_FEED_SECONDS
		log_typed_from = _skip_blanks(text, 0)
		log_struck = log_typed_from
		Radio.log_line_feed()
	elif text != log_text_seen:
		var same := 0
		while same < mini(text.length(), log_text_seen.length()) and text[same] == log_text_seen[same]:
			same += 1
		log_typed_from = _skip_blanks(text, mini(same, _log_typed_chars()))
		log_typed_at = now
		log_struck = log_typed_from
	log_text_seen = text
	var typed := mini(_log_typed_chars(), text.length())
	while log_struck < typed:
		log_struck += 1
		if text[log_struck - 1] != " ":
			Radio.type_strike()
			break

## END OF SHIFT: someone types the QSL card - keystrokes in bursts with the
## odd pause, from after the QRT until the card is out.
func _update_qsl_typing() -> void:
	if GameState.current_state != GameState.State.SHIFT_END:
		return
	var now := Time.get_unix_time_from_system()
	var t := now - GameState.shift_end_time
	if t < 1.0 or t > Config.SHIFT_END_SECONDS - 0.2 or now < qsl_typing_next:
		return
	Radio.key_click()
	qsl_typing_next = now + (randf_range(0.07, 0.16) if randf() > 0.12 else randf_range(0.35, 0.6))

## Something is coming in: a station keying inside the passband, or the
## line's own Morse (QRT SK at the end of a shift).
func _rx_active() -> bool:
	if Radio.cw_player.playing:
		return true
	for st in _stations_on_dial():
		if st[1]:
			return true
	return false

## The modem's lamps in the status bar: TX while the key is down, RX while
## something comes in, CD (carrier detect) always - we're connected.
func _draw_status_leds() -> void:
	if status_led_col < 0:
		return
	if GameState.current_state == GameState.State.GAME_OVER and _qsl_elapsed() < QSL_SLIDE_SECONDS:
		return  # the QSL card is sliding up over the status bar
	var y := offset_y + (rows - 2) * CHAR_H + CHAR_H / 2.0
	var lamps := [key_is_down, _rx_active(), true]
	var colors := [Color(1.0, 0.85, 0.3), Color(0.45, 1.0, 0.45), Color(0.45, 1.0, 0.45)]
	for i in 3:
		var c := Vector2(offset_x + (status_led_col + i * 4 + 2.5) * CHAR_W, y)
		_ci.draw_circle(c, CHAR_H * 0.24, Color(0, 0, 0, 0.45), true, -1.0, true)
		if lamps[i]:
			_ci.draw_circle(c, CHAR_H * 0.34, Color(colors[i], 0.3), true, -1.0, true)
			_ci.draw_circle(c, CHAR_H * 0.18, colors[i], true, -1.0, true)

## Key check: the straight key itself, drawn in the logo's colours, between
## rows top and bottom: its label a row under `top` (a blank row after the
## text above), the key standing on `bottom`. The lever dips and the
## contacts spark while it's pressed, so a first-timer sees what to do.
func _draw_key_picture(top: int, bottom: int) -> void:
	var h := (bottom - top - 2) * CHAR_H
	if h < 3 * CHAR_H:
		return
	var s := clampf(h / 75.0, 0.7, 1.8)
	var base_y := offset_y + bottom * CHAR_H - 24.0 * s
	var cx := offset_x + cols * CHAR_W * 0.5
	var brass := Color8(240, 200, 60)
	var wood := Color8(150, 75, 20)
	var steel := Color8(170, 170, 175)
	var dark := Color8(60, 60, 66)
	var p := func(x: float, y: float) -> Vector2: return Vector2(cx + x * s, base_y + y * s)
	# base board and its brass plate
	_ci.draw_rect(Rect2(p.call(-130, 0), Vector2(260, 18) * s), wood)
	_ci.draw_rect(Rect2(p.call(-130, 0), Vector2(260, 4) * s), brass)
	_ci.draw_rect(Rect2(p.call(-120, 18), Vector2(240, 4) * s), Color(0, 0, 0, 0.35))
	# trunnion at the back, contact post at the front
	_ci.draw_rect(Rect2(p.call(55, -38), Vector2(22, 38) * s), steel)
	_ci.draw_rect(Rect2(p.call(-62, -12), Vector2(12, 12) * s), steel)
	# lever: from the pivot forward to the knob, dipping when pressed
	var pivot: Vector2 = p.call(66, -32)
	var dip := deg_to_rad(7.0) if key_is_down else 0.0
	var arm := Vector2(-150, 0).rotated(-dip) * s
	var front := pivot + arm
	_ci.draw_line(pivot + Vector2(28, 0).rotated(-dip) * s, front, steel, 7.0 * s)
	_ci.draw_circle(pivot, 6.0 * s, dark)
	# the knob
	var knob := Rect2(front + Vector2(-20, -16) * s, Vector2(40, 16) * s)
	_ci.draw_rect(knob, dark)
	_ci.draw_rect(Rect2(knob.position, Vector2(knob.size.x, 4 * s)), Color8(110, 110, 120))
	# contact gap and spark
	var contact: Vector2 = p.call(-56, -12)
	var lever_y := pivot.y + (contact.x - pivot.x) * tan(dip)
	if key_is_down:
		for a in 6:
			var d := Vector2.from_angle(a * TAU / 6.0 + 0.3) * 7.0 * s
			_ci.draw_line(contact + Vector2(0, -3 * s), contact + Vector2(0, -3 * s) + d, Color8(255, 240, 150), 2.0)
	else:
		_ci.draw_line(Vector2(contact.x, lever_y + 4 * s), contact, Color(Config.COLORS.hint, 0.4), 1.0)
	# the cable to the station, like the logo's
	var cable := PackedVector2Array([p.call(130, 10), p.call(160, 10), p.call(160, -20), p.call(200, -20)])
	_ci.draw_polyline(cable, Color8(60, 200, 210), 3.0 * s)
	var label := "THIS IS YOUR KEY - PRESS THE KNOB" if not key_is_down else "THAT'S IT!"
	draw_text_at((cols - label.length()) / 2, top + 1, label, Color(Config.COLORS.hint, 0.8))

## QSL card postage: a perforated stamp (the station's key, value 73 - best
## regards) cancelled by a round postmark with the date and wavy lines.
func _draw_postage(ps: Rect2, date: Dictionary) -> void:
	var small := font_size
	_ci.draw_rect(ps, Color(1, 1, 1, 0.3))
	var hole := 2.8
	var step := 9.0
	var x := ps.position.x + step / 2.0
	while x < ps.end.x:
		_ci.draw_circle(Vector2(x, ps.position.y), hole, CARD_PAPER)
		_ci.draw_circle(Vector2(x, ps.end.y), hole, CARD_PAPER)
		x += step
	var y := ps.position.y + step / 2.0
	while y < ps.end.y:
		_ci.draw_circle(Vector2(ps.position.x, y), hole, CARD_PAPER)
		_ci.draw_circle(Vector2(ps.end.x, y), hole, CARD_PAPER)
		y += step
	var inner := ps.grow(-7)
	_ci.draw_rect(inner, Color(INK_BLUE, 0.14))
	_ci.draw_rect(inner, Color(INK_BLUE, 0.7), false, 1.5)
	_ink_text_centered(inner.get_center().x, inner.position.y + 11, "LM#9", small - 3, INK_BLUE)
	# a tiny straight key
	var c := inner.get_center() + Vector2(0, -2)
	_ci.draw_rect(Rect2(c + Vector2(-22, 7), Vector2(44, 6)), INK_RED)
	_ci.draw_rect(Rect2(c + Vector2(12, -2), Vector2(6, 9)), INK)
	_ci.draw_line(c + Vector2(18, -1), c + Vector2(-16, -4), INK, 2.5)
	_ci.draw_rect(Rect2(c + Vector2(-22, -9), Vector2(12, 6)), INK)
	_ink_text_centered(inner.get_center().x, inner.end.y - 11, "73", small, INK_RED)
	# postmark over the stamp's upper left corner
	var pm := Vector2(ps.position.x - 6, ps.position.y + 30)
	var ink := Color(INK, 0.6)
	_ci.draw_arc(pm, 34.0, 0.0, TAU, 56, ink, 2.0, true)
	_ci.draw_arc(pm, 28.0, 0.0, TAU, 56, ink, 1.0, true)
	var months := ["JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"]
	_ci.draw_set_transform(pm, -0.2, Vector2.ONE)
	_ink_text_centered(0, -13, "LM#9", small - 4, ink)
	_ink_text_centered(0, 1, "%02d %s" % [date.day, months[date.month - 1]], small - 3, ink)
	_ink_text_centered(0, 14, str(date.year), small - 4, ink)
	_ci.draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
	# cancellation waves from the postmark across the stamp
	for i in 4:
		var pts := PackedVector2Array()
		var wy := pm.y - 30 + i * 9
		var wx := pm.x + 36
		while wx < ps.end.x + 18:
			pts.append(Vector2(wx, wy + sin((wx - pm.x) * 0.22) * 3.0))
			wx += 3.0
		_ci.draw_polyline(pts, ink, 1.5, true)

func _key_signal(down: bool) -> void:
	key_is_down = down
	Radio.set_key(down)
	var state := GameState.current_state
	if state in [GameState.State.PLAYING, GameState.State.PRACTICE, GameState.State.READY]:
		tape.key(down)

func _on_letter_decoded(letter: String, correct: bool) -> void:
	tape.label(letter, Config.COLORS.correct if correct else Config.COLORS.wrong)

func _on_keyed_game_command(command: String) -> void:
	tape.cancel_letter()
	match command:
		"back":
			if GameState.current_state == GameState.State.PRACTICE:
				Controller.leave_practice()
				GameState.change_state(GameState.State.MAIN_MENU)
			else:
				_request_abort(true)
		"clear":
			if GameState.current_state == GameState.State.PRACTICE:
				Controller.clear_practice_input()
			else:
				Controller.clear_current_input()
		"ether":
			_toggle_ether()
		"next":
			Controller.toggle_practice_mode()
			tape.clear()
		"replay":
			Controller.replay_practice_sound()

## Tape rows (under the RECEIVER TAPE: label): game screen 13-15, practice
## and key check 12-14. Fresh paper on each entry.
## (The END OF SHIFT box covers the tape, so it's hidden then.)
const TAPE_TOP_ROW := {GameState.State.PLAYING: 13, GameState.State.PRACTICE: 12,
	GameState.State.READY: 12}
const TAPE_ROWS := 3

func _place_tape() -> void:
	var state := GameState.current_state
	tape.visible = TAPE_TOP_ROW.has(state) and not easter_egg.is_playing()
	if state != tape_state:
		tape_state = state
		tape.clear()
	if tape.visible:
		tape.position = Vector2(offset_x + 2 * CHAR_W, offset_y + TAPE_TOP_ROW[state] * CHAR_H)
		tape.size = Vector2((cols - 4) * CHAR_W, TAPE_ROWS * CHAR_H)

## Exit through the CRT switch-off animation.
## Ctrl+Alt+Q is the only way to close the game; it exits with this code,
## which tells kiosk_pi.sh to stop instead of starting the game again (any
## other exit, e.g. a crash, and the kiosk restarts it).
const KIOSK_EXIT_CODE := 42

func _quit(exit_code := 0) -> void:
	if quitting:
		return
	quitting = true
	Radio.set_key(false)
	get_tree().get_first_node_in_group("crt").power_off(get_tree().quit.bind(exit_code))
