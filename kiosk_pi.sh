#!/bin/sh
# Morse BBS as a kiosk on the Raspberry Pi: started by the desktop session
# (autologin -> labwc -> ~/.config/autostart/morse-bbs-kiosk.desktop), it
# runs the game fullscreen and starts it again if it crashes, so the stand
# never needs a mouse. The game can't be closed from its menu; Ctrl+Alt+Q
# closes it for good: it exits with code 42 and the kiosk stops (start it
# again from the desktop icon or by rebooting). Code 78 also stops the loop,
# so an invalid custom telegram file can be fixed before restarting.
#
#   ./kiosk_pi.sh --install    add it to the desktop autostart
#   ./kiosk_pi.sh --uninstall  remove it from the autostart
#   touch ~/.morse_kiosk_off   stop relaunching (rm it to re-enable)
#
# Log: /tmp/morse_godot.log (the latest run).
cd "$(dirname "$0")"
DIR="$(pwd)"
AUTOSTART="$HOME/.config/autostart/morse-bbs-kiosk.desktop"
STOP="$HOME/.morse_kiosk_off"

case "$1" in
--install)
	mkdir -p "$(dirname "$AUTOSTART")"
	cat > "$AUTOSTART" <<DESKTOP
[Desktop Entry]
Type=Application
Name=Morse BBS kiosk
Comment=LinkmeetupBBS telegraph game, relaunched whenever it exits
Exec=$DIR/kiosk_pi.sh
Terminal=false
DESKTOP
	echo "installed: $AUTOSTART"
	exit 0 ;;
--uninstall)
	rm -f "$AUTOSTART"
	echo "removed: $AUTOSTART"
	exit 0 ;;
esac

# one kiosk at a time (the desktop icon or a second login won't double it)
exec 9> /tmp/morse_kiosk.lock
flock -n 9 || exit 0

sleep 3  # let the desktop and audio come up first
while [ ! -e "$STOP" ]; do
	./run_pi.sh > /tmp/morse_godot.log 2>&1
	case $? in
		42) break ;;  # Ctrl+Alt+Q
		78) exit 78 ;; # Invalid custom telegram configuration
	esac
	sleep 2
done
