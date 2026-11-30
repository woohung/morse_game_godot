extends Node
## The line adapts to the operator's hand. Running averages of their dots,
## dashes and the gaps between elements inside a letter set the two numbers
## that decoding depends on:
##  - threshold(): a press shorter than this is a dot (midway between their
##    average dot and dash, but no more than 2.5 dots: a dash is 3 dots, and
##    a beginner's one long deliberate dash shouldn't swallow their dashes),
##  - letter_gap(): this much silence ends a letter: 2.2 of their average
##    in-letter gaps (in standard timing a gap inside a letter is 1 unit and
##    between letters 3, so the line splits the difference), but at least
##    1.6x the longest of the recent ones, so one uneven pause doesn't split
##    a letter.
## It starts at Config's fixed values, so a beginner sees no change, and
## speeds up as the keying gets quicker and steadier. A misread letter tells
## which way it's off: keyed shorter than the target's code and its start =
## cut short, so the line waits longer; keyed longer, starting with the
## target's code = two letters ran together, so it waits less. Big enough changes are announced as QRQ (faster) /
## QRS (slower), like operators asking each other on the air.
## Reset for every shift (at the key check, which seeds the dot and dash),
## every practice session and back on the menu: the stand is played by one
## person after another, each with their own hand.
## Without a key check (radio school, the menu's easter egg) the line isn't
## calibrated: a fast hand's dashes may all fall under the starting
## threshold (a slow hand's dots over it), so a letter reads as all dots or
## all dashes. settle() then splits the letter by its own contrast - dashes
## run 2.5-4x a dot - and the first letter with a clear split calibrates
## the line like the key check would.

signal speed_changed(faster: bool)

const ALPHA := 0.25              # weight of the newest sample in the averages
const SEED_ALPHA := 0.85         # the key check's dot and dash count more
const DASH_MIN_DOTS := 2.5       # the threshold never sits above this many dots
const THRESHOLD_RANGE := Vector2(0.10, 0.45)
const LETTER_GAP_RANGE := Vector2(0.18, 1.2)
const GAP_PER_LETTER := 2.2      # letter gap = this many in-letter gaps
const GAP_OVER_LONGEST := 1.6    # ...and at least this times the longest recent one
const RECENT_GAPS := 10
const BACKOFF := 1.3             # in-letter gap estimates grow by this on a misread
const ANNOUNCE_STEP := 0.2       # letter gap change (relative) worth a QRQ/QRS
const ANNOUNCE_COOLDOWN := 6.0   # seconds between QRQ/QRS banners
const CONTRAST := 2.5            # settle(): long presses at least this x the short ones

var dot_avg := Config.DOT_DURATION
var dash_avg := Config.DASH_DURATION
var gap_avg := Config.LETTER_GAP / GAP_PER_LETTER
var _recent_gaps: Array[float] = []
var _seq_gaps: Array[float] = []   # silences inside the sequence being keyed
var _seq_durations: Array[float] = []  # presses of the sequence being keyed
var calibrated := false            # dot and dash known: key check or settle()
var _announced_gap := Config.LETTER_GAP
var _announce_time := -INF
var _last_release := -1.0

func reset(initial_letter_gap := Config.LETTER_GAP) -> void:
	dot_avg = Config.DOT_DURATION
	dash_avg = Config.DASH_DURATION
	gap_avg = initial_letter_gap / GAP_PER_LETTER
	_recent_gaps.clear()
	_seq_gaps.clear()
	_announced_gap = initial_letter_gap
	_announce_time = -INF
	_last_release = -1.0
	_seq_durations.clear()
	calibrated = false

func threshold() -> float:
	var t := minf((dot_avg + dash_avg) / 2.0, DASH_MIN_DOTS * dot_avg)
	return clampf(t, THRESHOLD_RANGE.x, THRESHOLD_RANGE.y)

func letter_gap() -> float:
	var g := gap_avg * GAP_PER_LETTER
	if not _recent_gaps.is_empty():
		g = maxf(g, GAP_OVER_LONGEST * _recent_gaps.max())
	return clampf(g, LETTER_GAP_RANGE.x, LETTER_GAP_RANGE.y)

func is_dot(duration: float) -> bool:
	return duration < threshold()

## Key down. `in_letter`: elements of the current letter are already keyed,
## so the silence since the last release was a gap inside the letter.
func on_press(in_letter: bool) -> void:
	var now := Time.get_unix_time_from_system()
	if not in_letter:
		_seq_gaps.clear()
		_seq_durations.clear()
	if in_letter and _last_release >= 0.0:
		var gap := now - _last_release
		_seq_gaps.append(gap)
		if gap < letter_gap():
			gap_avg = clampf(lerpf(gap_avg, gap, ALPHA), 0.04, 0.4)
			_recent_gaps.append(gap)
			if _recent_gaps.size() > RECENT_GAPS:
				_recent_gaps.pop_front()
			_announce()

## The key check's dot or dash: weighs more than one keyed in play.
func seed(duration: float, dot: bool) -> void:
	if dot:
		dot_avg = clampf(lerpf(dot_avg, duration, SEED_ALPHA), 0.03, 0.4)
	else:
		dash_avg = clampf(lerpf(dash_avg, duration, SEED_ALPHA), 0.1, 1.2)
	calibrated = true

## A letter is over: `seq` as the threshold read it. On an uncalibrated line,
## a letter read all one way that has clearly short and long presses is
## re-read by their contrast, and the dot and dash learned from it.
## `target`: the code wanted, if known (radio school). A letter of one kind
## of element (M, O, T; E, I, S, H) has no contrast: keyed with the right
## count of presses, all near the threshold on the target's side, it's read
## as the target and that element is learned.
func settle(seq: String, target := "") -> String:
	if calibrated or _seq_durations.size() != seq.length():
		return seq
	if target != "" and seq != target and seq.length() == target.length() \
			and not (target.contains(".") and target.contains("-")):
		var thr := threshold()
		var dashes := target[0] == "-"
		for x in _seq_durations:
			if (dashes and x < 0.6 * thr) or (not dashes and x > 1.2 * thr):
				return seq
		if dashes:
			dash_avg = clampf(lerpf(dash_avg, _mean(_seq_durations), SEED_ALPHA), 0.1, 1.2)
		else:
			dot_avg = clampf(lerpf(dot_avg, _mean(_seq_durations), SEED_ALPHA), 0.03, 0.4)
		return target
	if seq.length() < 2:
		return seq
	if seq.contains(".") and seq.contains("-"):
		return seq
	var d := _seq_durations.duplicate()
	d.sort()
	var cut := -1
	var best := CONTRAST
	for i in d.size() - 1:
		var ratio: float = d[i + 1] / maxf(d[i], 0.01)
		if ratio >= best:
			best = ratio
			cut = i
	if cut < 0:
		return seq
	var short := d.slice(0, cut + 1)
	var long := d.slice(cut + 1)
	# read all dots, the long ones must be near the threshold to be dashes
	# (not a tap and a sluggish dot); read all dashes, the short near it
	if seq[0] == "." and long[0] < 0.6 * threshold():
		return seq
	if seq[0] == "-" and short[-1] > 1.6 * threshold():
		return seq
	var split: float = sqrt(short[-1] * long[0])
	var out := ""
	for x in _seq_durations:
		out += "." if x < split else "-"
	self.seed(_mean(short), true)
	self.seed(_mean(long), false)
	return out

static func _mean(a: Array) -> float:
	var s := 0.0
	for x in a:
		s += x
	return s / maxi(a.size(), 1)

## Key up after `duration`; returns whether it was a dot.
func on_release(duration: float) -> bool:
	_last_release = Time.get_unix_time_from_system()
	_seq_durations.append(duration)
	var dot := is_dot(duration)
	if dot:
		dot_avg = clampf(lerpf(dot_avg, duration, ALPHA), 0.03, 0.4)
	else:
		dash_avg = clampf(lerpf(dash_avg, duration, ALPHA), 0.1, 1.2)
	return dot

## A letter was read wrong (`keyed`, while `target_code` was wanted). If the
## line cut it short, give more time between letters; if it ran two letters
## together, less. Other mistakes are the operator's, not the line's.
func on_misread(keyed: String, target_code: String) -> void:
	if keyed.is_empty() or target_code.is_empty():
		return
	if keyed.length() < target_code.length() and target_code.begins_with(keyed):
		_scale_gaps(BACKOFF, 0.02)
	elif keyed.length() > target_code.length():
		# letters ran together: the silences inside what was keyed fall into
		# short ones (inside letters) and long ones (between letters) - put
		# the letter gap between the two, or just shorten it if they don't
		if not _split_gaps():
			_scale_gaps(1.0 / BACKOFF, 0.0)

## Splits the silences of the last sequence at their biggest jump (if the
## long ones are at least 1.6x the short ones) and sets the letter gap
## halfway between. Returns whether it found such a split.
func _split_gaps() -> bool:
	if _seq_gaps.size() < 3:
		return false
	var g := _seq_gaps.duplicate()
	g.sort()
	var best := -1
	var best_ratio := 1.6
	for i in g.size() - 1:
		var ratio: float = g[i + 1] / maxf(g[i], 0.01)
		if ratio > best_ratio:
			best_ratio = ratio
			best = i
	if best < 0:
		return false
	var split: float = (g[best] + g[best + 1]) / 2.0
	var short := g.slice(0, best + 1)
	var mean := 0.0
	for s in short:
		mean += s
	mean /= short.size()
	gap_avg = clampf(mean, 0.02, 0.4)
	_recent_gaps.assign(_recent_gaps.filter(func(x): return x < split))
	for s in short:
		_recent_gaps.append(s)
	while _recent_gaps.size() > RECENT_GAPS:
		_recent_gaps.pop_front()
	_announce()
	return true

func _scale_gaps(factor: float, add: float) -> void:
	gap_avg = clampf(gap_avg * factor + add, 0.04, 0.4)
	for i in _recent_gaps.size():
		_recent_gaps[i] = clampf(_recent_gaps[i] * factor + add, 0.02, 0.6)
	_announce()

func _announce() -> void:
	var now := Time.get_unix_time_from_system()
	if now - _announce_time < ANNOUNCE_COOLDOWN:
		return
	var gap := letter_gap()
	if gap < _announced_gap * (1.0 - ANNOUNCE_STEP):
		_announce_time = now
		_announced_gap = gap
		speed_changed.emit(true)
	elif gap > _announced_gap * (1.0 + ANNOUNCE_STEP):
		_announce_time = now
		_announced_gap = gap
		speed_changed.emit(false)

## Speed of keying `word` in `seconds` (first press to last release), in
## words per minute by the PARIS standard: 50 units per word, a dot and an
## in-letter gap 1 unit, a dash 3, a gap between letters 3.
func wpm(word: String, seconds: float) -> float:
	if seconds <= 0.2:
		return 0.0
	var units := 0
	for i in word.length():
		var code := Morse.encode(word[i])
		for e in code:
			units += 1 if e == "." else 3
		units += code.length() - 1
		if i < word.length() - 1:
			units += 3
	return (units / 50.0) / (seconds / 60.0)
