# SPDX-License-Identifier: Apache-2.0
#
# Pin-level tests. They run against the Hardcaml-generated Verilog (RTL) and, in CI,
# against the gate-level netlist from the GDS flow, so keep them to the TT pins.
# Add more test_*.py files in this directory; the Makefile picks them up.
#
# The host link (lib/hostlink/header.ml defines the format): SPI mode 0, 16-bit words,
# ui_in[0] = SCK, ui_in[1] = CS_n, ui_in[2] = MOSI, uo_out[0] = MISO. Each SCK half
# period lasts at least 3 chip clocks.

import json
from pathlib import Path

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles

# The chip clock the GDS flow times the design at (CLOCK_PERIOD in src/config.json,
# 16.667 ns = 60 MHz), so simulated times match the chip. In picoseconds, with the
# odd picosecond in the low half, because tb.v's time precision is 1 ps.
_CONFIG = Path(__file__).resolve().parent.parent / "src" / "config.json"
CLOCK_PERIOD_PS = round(json.loads(_CONFIG.read_text())["CLOCK_PERIOD"] * 1000)

HALF = 3  # SCK half period in chip clocks (fastest allowed)

DEST_FIFO, DEST_CONFIG, DEST_SRAM, DEST_STATUS = 0, 1, 2, 3
CHIP_ID = 0xE701
THREAD_CTRL = 0x0000  # Config.Regmap: thread block, enable is bit 0


def header(thread, dest, read, length):
    return (thread << 13) | (dest << 11) | (int(read) << 10) | length


async def start(dut):
    """Start the chip clock, hold reset for 10 cycles, idle the host link pins."""
    clock = Clock(dut.clk, CLOCK_PERIOD_PS, unit="ps", period_high=CLOCK_PERIOD_PS // 2)
    cocotb.start_soon(clock.start())
    dut._log.info(f"clock: {CLOCK_PERIOD_PS} ps ({1e6 / CLOCK_PERIOD_PS:.3f} MHz)")
    dut.ena.value = 1
    dut.ui_in.value = 0b010  # CS_n high
    dut.uio_in.value = 0
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 10)
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 4)


def set_pins(dut, sck, cs_n, mosi):
    dut.ui_in.value = sck | (cs_n << 1) | (mosi << 2)


async def transfer(dut, words):
    """1 SPI transfer; returns the words received on MISO."""
    set_pins(dut, 0, 0, 0)
    await ClockCycles(dut.clk, 4)
    received = []
    for word in words:
        value = 0
        for bit in range(15, -1, -1):
            mosi = (word >> bit) & 1
            set_pins(dut, 0, 0, mosi)
            await ClockCycles(dut.clk, HALF)
            value = (value << 1) | (dut.uo_out.value.to_unsigned() & 1)
            set_pins(dut, 1, 0, mosi)
            await ClockCycles(dut.clk, HALF)
        received.append(value)
    set_pins(dut, 0, 0, 0)
    await ClockCycles(dut.clk, HALF)
    set_pins(dut, 0, 1, 0)
    await ClockCycles(dut.clk, 8)
    return received


async def write(dut, thread, dest, address, data):
    await transfer(dut, [header(thread, dest, False, len(data)), address] + data)


async def read(dut, dest, address, length):
    reply = await transfer(dut, [header(0, dest, True, length), address] + [0] * (1 + length))
    count = reply[2] & 0x3FF
    return reply[3 : 3 + count]


@cocotb.test()
async def test_chip_id(dut):
    await start(dut)
    assert await read(dut, DEST_STATUS, 0, 2) == [CHIP_ID, 0]


@cocotb.test()
async def test_load_program(dut):
    await start(dut)
    program = [0xCE00, 0xCE00, 0xBEEF, 0x1234, 0x0000, 0xFFFF]
    await write(dut, 0, DEST_SRAM, 0x10, program)
    assert await read(dut, DEST_SRAM, 0x10, len(program)) == program
    # Short read at the end of the 256-word instruction SRAM.
    await write(dut, 0, DEST_SRAM, 254, [0xAAAA, 0x5555])
    assert await read(dut, DEST_SRAM, 254, 8) == [0xAAAA, 0x5555]


@cocotb.test()
async def test_config_write(dut):
    # uio_out[7] is the parity of all configuration registers (uio_oe[7] = 0).
    await start(dut)
    parity = lambda: (dut.uio_out.value.to_unsigned() >> 7) & 1
    assert dut.uio_oe.value.to_unsigned() == 0
    assert parity() == 0
    await write(dut, 4, DEST_CONFIG, THREAD_CTRL, [0x0001])
    assert parity() == 1
    await write(dut, 4, DEST_CONFIG, THREAD_CTRL, [0x0003])
    assert parity() == 0
