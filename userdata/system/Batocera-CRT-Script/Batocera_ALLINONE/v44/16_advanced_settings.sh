# Batocera-CRT-Script v44 - step 16: USB polling rate.
# Global super-resolution is not offered in the installer; set it per emulator instead.
echo ""; b71; echo "##                         USB FAST POLLING                          ##"; e71
echo "##  Adjust the USB polling rate for controllers/encoders to reduce   ##"
echo "##  input latency. Higher rates can improve responsiveness but may   ##"
echo "##  increase CPU usage or cause issues on some devices.              ##"; e71
echo "##  If you are unsure, leave this unchanged. Batocera’s default is   ##"
echo "##  generally optimal. Press ENTER to keep the default setting.      ##"; e71; b71; echo ""
declare -a usb_selector=( "Activate(reduce input lag)" "Keep default" )
for var in "${!usb_selector[@]}" ; do echo "			$((var+1)) : ${usb_selector[$var]}" | tee -a "$CRT_LOG"; done
echo ""; b71; echo "##                 Select your USB polling rate option               ##"
echo "##           (Press ENTER to keep the default configuration)         ##"; b71; pick p_rate $((var+1)) b
if [ -z "$p_rate" ] ; then
	echo -e "                    your choice is :${GREEN} Batocera default usb polling rate${NOCOLOR}" | tee -a "$CRT_LOG"
	polling_rate="usbhid.jspoll=0 xpad.cpoll=0"
elif [ "x$p_rate" != "x0" ] ; then
	echo -e "                    your choice is :${GREEN}  ${usb_selector[$p_rate-1]}${NOCOLOR}" | tee -a "$CRT_LOG"
	case $p_rate in
		1) polling_rate="usbhid.jspoll=1 xpad.cpoll=1";;
		*) polling_rate="usbhid.jspoll=0 xpad.cpoll=0";;
	esac
fi