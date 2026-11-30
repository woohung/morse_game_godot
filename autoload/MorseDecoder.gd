extends Node
## Ported from morse_game/src/core/morse_decoder.py

const HH := "........"
const SK := "...-.-"
const AS := ".-..."

const CODE := {
	"A": ".-", "B": "-...", "C": "-.-.", "D": "-..", "E": ".",
	"F": "..-.", "G": "--.", "H": "....", "I": "..", "J": ".---",
	"K": "-.-", "L": ".-..", "M": "--", "N": "-.", "O": "---",
	"P": ".--.", "Q": "--.-", "R": ".-.", "S": "...", "T": "-",
	"U": "..-", "V": "...-", "W": ".--", "X": "-..-", "Y": "-.--",
	"Z": "--..",
	"1": ".----", "2": "..---", "3": "...--", "4": "....-", "5": ".....",
	"6": "-....", "7": "--...", "8": "---..", "9": "----.", "0": "-----",
	".": ".-.-.-", "?": "..--..", "/": "-..-.", "-": "-....-",
	"(": "-.--.", ")": "-.--.-",
}

var _reverse: Dictionary = {}

func _ready() -> void:
	for letter in CODE.keys():
		_reverse[CODE[letter]] = letter

## Convert a single Morse pattern (e.g. "...") to a character, or "" if unknown.
func decode(code: String) -> String:
	if code.is_empty():
		return ""
	return _reverse.get(code, "")

## Convert a single character to its Morse pattern, or "" if not encodable.
func encode(character: String) -> String:
	return CODE.get(character.to_upper(), "")
