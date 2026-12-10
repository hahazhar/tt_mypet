<!---

This file is used to generate your project datasheet. Please fill in the information below and delete any unused
sections.

You can also include images in this folder and reference them in the markdown. Each image must be less than
512 kb in size, and the combined size of all images must be less than 1 MB.
-->

## How it works

A Tamagotchi-style virtual pet. It lives on an 8×8 dot display drawn in the middle of a 640×480 VGA
screen (25.175 MHz pixel clock). All timing is counted in video frames, 60 per second.

- The egg hatches after 5 minutes. The baby grows into one of three adult forms after 24 hours;
  which one depends on how often it was neglected.
- Hunger and happiness drop every hour. Poop and sickness appear at random. If the pet is starving
  or sick for 8 hours, it dies; press A (or OK) on the grave for a new egg.
- Menu: food, play (guess which way the pet will turn), clean, medicine.
- Walking counts as playing. A tilt switch on `ui[3]` counts steps: every change is one step, with a
  250 ms lockout so a rattling switch counts once per footfall. Every 625 steps adds 1 happiness.
  Each 24 hours (counted from reset), reaching 5,000 steps removes one neglect mark and missing it adds one.
- Status screen: top row (cyan) = today's steps, one dot per 625; rows 2–3 (orange) = hunger;
  rows 6–7 (pink) = happiness; bottom row = sickness (red) and poop (brown).
- When the pet needs care, a red frame flashes around the display, `uio[0]` goes high, and a
  2 kHz chirp plays on `uio[7]` once a minute (Select on the gamepad mutes it).

## How to test

Connect the TinyVGA Pmod to the outputs and the Gamepad Pmod to `ui[4:6]`, set the clock to
25.175 MHz and reset. An egg appears.

- A or Start: open the menu / confirm. B: back; from the pet, the status screen.
- Left/Right: move through the menu, or guess in the game. Select: mute.
- Without a gamepad, push buttons on `ui[0]` (left / menu), `ui[1]` (OK / guess right) and
  `ui[2]` (back / status) do the same.
- Set `ui[7]` high for fast mode: game time runs about 500× faster (the egg hatches in about
  half a minute) and each step counts as 625 steps, so 8 toggles of `ui[3]` reach 5,000.

In the VGA Playground the keys are: `a`, `b`, arrows and `s` with the gamepad input switched on,
`3` for a step and `7` for fast mode.

## External hardware

- TinyVGA Pmod and a VGA monitor
- Gamepad Pmod with an SNES-style controller (or three push buttons on `ui[0:2]`)
- Optional: a tilt/vibration switch on `ui[3]`, the Tiny Tapeout Audio Pmod (or a piezo) on `uio[7]`,
  an LED on `uio[0]`
