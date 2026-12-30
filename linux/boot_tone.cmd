# Tone test card: load the stand-alone design, then stay at the U-Boot prompt.
# U-Boot refuses a design made for another chip, so try the 7020's, then the 7010's.
if load mmc 0:1 0x04000000 tone_7020.bit && fpga loadb 0 0x04000000 ${filesize}; then
  setenv chip 7020
elif load mmc 0:1 0x04000000 tone_7010.bit && fpga loadb 0 0x04000000 ${filesize}; then
  setenv chip 7010
fi
if test -n "${chip}"; then
  echo "Tone test running on the ${chip}. The README lists the formats and the buttons."
else
  echo "ERROR: the tone test design did not load"
fi
