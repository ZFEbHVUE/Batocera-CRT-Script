# Batocera-CRT-Script v44 - step 14: rotation
# Physical screen rotation and EmulationStation orientation -> per-emulator rotation values.
echo ""; b71; center "ROTATING SCREEN"; e71
center "SET THE ACTUAL PHYSICAL ORIENTATION OF YOUR MONITOR"
center "AND THE DIRECTION OF ROTATION (HORIZONTAL <-> VERTICAL)"; e71
center "If you use your monitor normally (no physical rotation),"
center "select: NONE"; e71
center "IMPORTANT"; e71
center "EMULATOR NOTES"; e71
center "* MAME (GroovyMAME): Works for all horizontal and vertical"
center "games automatically on any screen orientation."; e71
center "* FBNeo:"
center "- Horizontal screen -> Horizontal games (no rotation)"
center "Vertical games (rotated)"
center "- Vertical screen   -> Horizontal games (rotated)"
center "Vertical games (no rotation)"; e71
center "* Libretro cores: Works for all horizontal games."
center "Some TATE (vertical) modes may have rotation issues."; e71
center "* Standalone emulators: Works for horizontal games on"
center "rotated screens. Some vertical modes may show bugs."; e71
center "* Future Pinball: Works correctly in both horizontal and"
center "vertical (portrait) display modes."; e71
center "These options allow you to play classic horizontal games on"
center "vertical monitors - with or without rotation - across"
center "various emulators. Remember: by default, emulators run"
center "in horizontal mode (no rotation)."; e71
center "Only GroovyMAME automatically detects whether a game is"
center "horizontal or vertical and adjusts rotation accordingly."; e71; b71; echo ""
declare -a Screen_rotating=( "None" "Clockwise" "Counter-Clockwise" )
for var in "${!Screen_rotating[@]}" ; do echo "$((var+1)) : ${Screen_rotating[$var]}" | tee -a "$CRT_LOG"; done
echo ""; b71; center "Make your choice for the sens of your rotation screen" | tee -a "$CRT_LOG"
center "(Press ENTER for None)"; b71
pick Screen_rotating_choice $((var+1)) d; Screen_rotating_choice=${Screen_rotating_choice:-1}
Rotating_screen=${Screen_rotating[$Screen_rotating_choice-1]}
center_text "Your choice is : ${GREEN} $Rotating_screen${NOCOLOR}" | tee -a "$CRT_LOG"; echo ""; b71
center "EMULATIONSTATION ORIENTATION"
center "MONITOR SETUP (FROM HORIZONTAL)"; e71
center "HORIZONTAL (Default)             ->  NORMAL     (0 deg)"
center "VERTICAL (Counter-Clockwise)     ->  TATE90     (90 deg)"
center "HORIZONTAL (Upside Down)         ->  INVERTED   (180 deg)"
center "VERTICAL (Clockwise)             ->  TATE270    (270 deg or -90 deg)"; e71; b71; echo ""
declare -a ES_orientation=( "NORMAL" "TATE90" "INVERTED" "TATE270" )
if ([ "$TYPE_OF_CARD" == "NVIDIA" ]&&[ "$Drivers_Nvidia_CHOICE" == "Nvidia_Drivers" ]); then
	declare -a display_rotation=( "normal" "normal" "normal" "normal" )
	declare -a display_mame_rotation=( "normal" "left" "normal" "right" )
	case $Rotating_screen in
		None)
			declare -a display_libretro_rotation=( "normal" "right" "normal" "right" )
			declare -a display_standalone_rotation=( "normal" "normal" "normal" "normal" )
			declare -a display_fbneo_rotation=( "normal" "right" "normal" "right" ) ;;
		Clockwise)
			declare -a display_libretro_rotation=( "normal" "left" "normal" "right")
			declare -a display_standalone_rotation=( "normal" "left" "normal" "left" )
			declare -a display_fbneo_rotation=( "normal" "right" "normal" "right" ) ;;
		Counter-Clockwise)
			declare -a display_libretro_rotation=( "normal" "right" "normal" "right" )
			declare -a display_standalone_rotation=( "normal" "right" "normal" "right" )
			declare -a display_fbneo_rotation=( "normal" "right" "normal" "right" ) ;;
		*) echo "problems of choice of rotation" ;;
	esac
else
	declare -a display_rotation=( "normal" "right" "inverted" "left" )
	declare -a display_mame_rotation=( "normal" "normal" "inverted" "normal" )
	case $Rotating_screen in
		None)
			declare -a display_libretro_rotation=( "normal" "right" "inverted" "left" )
			declare -a display_standalone_rotation=( "normal" "right" "inverted" "left" )
			declare -a display_fbneo_rotation=( "normal" "inverted" "inverted" "normal" ) ;;
		Clockwise)
			declare -a display_libretro_rotation=( "normal" "normal" "inverted" "inverted" )
			declare -a display_standalone_rotation=( "normal" "normal" "inverted" "inverted" )
			declare -a display_fbneo_rotation=( "normal" "inverted" "inverted" "normal" ) ;;
		Counter-Clockwise)
			declare -a display_libretro_rotation=( "normal" "inverted" "inverted" "normal" )
			declare -a display_standalone_rotation=( "normal" "inverted" "inverted" "normal" )
			declare -a display_fbneo_rotation=( "normal" "inverted" "inverted" "normal" ) ;;
		*) echo "problems of choice of rotation" ;;
	esac
fi
for var in "${!ES_orientation[@]}" ; do echo "$((var+1)) : ${ES_orientation[$var]}" | tee -a "$CRT_LOG"; done
echo ""; b71; center "Select your EmulationStation orientation"
center "(Choose the position that matches your monitor setup)"
center "(Press ENTER for NORMAL)"; b71
pick es_rotation_choice $((var+1)) d; es_rotation_choice=${es_rotation_choice:-1}
ES_rotation=${ES_orientation[$es_rotation_choice-1]}; display_rotate=${display_rotation[$es_rotation_choice-1]}
display_mame_rotate=${display_mame_rotation[$es_rotation_choice-1]}
display_libretro_rotate=${display_libretro_rotation[$es_rotation_choice-1]}
display_standalone_rotate=${display_standalone_rotation[$es_rotation_choice-1]}
display_fbneo_rotate=${display_fbneo_rotation[$es_rotation_choice-1]}
center_text "Your choice is :  ${GREEN}$ES_rotation${NOCOLOR}" | tee -a "$CRT_LOG"
