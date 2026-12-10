# SPDX-FileCopyrightText: © 2024 Tiny Tapeout
# SPDX-License-Identifier: Apache-2.0
#
# Smoke test for the virtual pet. It reads pixels straight off the VGA output pins,
# so it runs on both the RTL and the gate-level netlist (no internal signals).

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge, ReadOnly

H_TOTAL, V_TOTAL = 800, 525
FRAME = H_TOTAL * V_TOTAL
X0, Y0, CELL = 192, 112, 32          # where the 8x8 dot display sits on screen
EGG = 0x00183C6E7E763C00             # the egg sprite, row 0 in the top byte
BACK = 0x04                          # ui_in[2]: back / status button


def rgb(u):
    """uo_out = {hsync, B0, G0, R0, vsync, B1, G1, R1} -> (r, g, b), 2 bits each."""
    r = ((u & 1) << 1) | ((u >> 4) & 1)
    g = (((u >> 1) & 1) << 1) | ((u >> 5) & 1)
    b = (((u >> 2) & 1) << 1) | ((u >> 6) & 1)
    return r, g, b


class Screen:
    """Counts clocks from reset, so it knows which pixel is on the pins at any moment."""

    def __init__(self, dut):
        self.dut = dut
        self.clocks = 0

    async def reset(self):
        dut = self.dut
        dut.ena.value = 1
        dut.ui_in.value = 0
        dut.uio_in.value = 0
        dut.rst_n.value = 0
        await ClockCycles(dut.clk, 10)
        await FallingEdge(dut.clk)
        dut.rst_n.value = 1
        self.clocks = 0  # clock edge n after this shows pixel n - 1 of frame 0

    async def goto(self, frame, x, y):
        target = frame * FRAME + y * H_TOTAL + x + 1
        assert target > self.clocks, "pixels must be read in screen order"
        await ClockCycles(self.dut.clk, target - self.clocks)
        await ReadOnly()
        self.clocks = target
        return self.dut.uo_out.value.to_unsigned()

    async def set_inputs(self, value):
        await FallingEdge(self.dut.clk)  # leave the read-only phase; no rising edge passes
        self.dut.ui_in.value = value

    async def dots(self, frame):
        """Read the middle of each of the 64 dots; return 8 row bytes (1 = lit)."""
        rows = []
        for r in range(8):
            bits = 0
            for c in range(8):
                u = await self.goto(frame, X0 + CELL * c + CELL // 2, Y0 + CELL * r + CELL // 2)
                lit = rgb(u) not in ((0, 0, 0), (0, 0, 1))  # off dots are dark blue
                bits |= lit << (7 - c)
            rows.append(bits)
        return rows


def show(rows):
    return "\n".join(f"{x:08b}".replace("0", ".").replace("1", "#") for x in rows)


@cocotb.test()
async def test_project(dut):
    cocotb.start_soon(Clock(dut.clk, 40, unit="ns").start())  # ~25 MHz
    scr = Screen(dut)
    await scr.reset()

    # VGA sync: hsync is low in pixels 656-751 of each line, vsync low in lines 490-491
    assert (await scr.goto(1, 100, 10)) >> 7 & 1 == 1, "hsync should be high in the picture"
    assert (await scr.goto(1, 700, 10)) >> 7 & 1 == 0, "hsync should be low in its pulse"

    # Frame 1: the egg (it only hops and turns later, so it is in its plain pose)
    rows = await scr.dots(1)
    dut._log.info("frame 1:\n" + show(rows))
    expected = [(EGG >> (8 * (7 - r))) & 0xFF for r in range(8)]
    assert rows == expected, "the egg should be on screen after reset"
    assert (await scr.goto(1, 300, 400)) >> 3 & 1 == 1, "vsync should be high in the picture"
    assert (await scr.goto(1, 300, 491)) >> 3 & 1 == 0, "vsync should be low in its pulse"
    assert dut.uio_oe.value.to_unsigned() == 0x81, "uio[0] and uio[7] are outputs"

    # Press "back" before frame 2 starts: the status screen shows full hunger and happiness bars
    await scr.set_inputs(BACK)
    rows = await scr.dots(2)
    await scr.set_inputs(0)
    dut._log.info("frame 2 (status):\n" + show(rows))
    assert rows[1] == rows[2] == 0xFF, "hunger bar should be full"
    assert rows[5] == rows[6] == 0xFF, "happiness bar should be full"
    assert rows[0] == 0x00, "no steps yet"
