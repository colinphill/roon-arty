# Tone test card: load the stand-alone design, then stay at the U-Boot prompt.
# U-Boot refuses a design made for another chip, so try the Z7-20's, then the Z7-10's.
if load mmc 0:1 0x04000000 tone_7020.bit && fpga loadb 0 0x04000000 ${filesize}; then
  setenv chip Z7-20
elif load mmc 0:1 0x04000000 tone_7010.bit && fpga loadb 0 0x04000000 ${filesize}; then
  setenv chip Z7-10
fi
if test -n "${chip}"; then
  echo "Tone test running on the Arty ${chip}. BTN0: next format (LEDs show 0 to 7). SW0 up: one channel at a time."
else
  echo "ERROR: the tone test design did not load"
fi
