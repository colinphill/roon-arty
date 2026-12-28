# Tone test card: load the stand-alone design, then stay at the U-Boot prompt.
if load mmc 0:1 0x04000000 top_tone.bit && fpga loadb 0 0x04000000 ${filesize}; then
  echo "Tone test running. BTN0: next format (LEDs show 0 to 7). SW0 up: one channel at a time."
else
  echo "ERROR: the tone test design did not load"
fi
