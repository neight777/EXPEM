# SPDX-License-Identifier: Apache-2.0
#
# Pin-level tests. They run against the Hardcaml-generated Verilog (RTL) and, in CI,
# against the gate-level netlist from the GDS flow, so keep them to the TT pins.
# Add more test_*.py files in this directory; the Makefile picks them up.

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge

LATENCY = 3  # 2 input synchroniser stages + 1 output register (lib/project.ml)


async def start(dut):
    """Start a 10 MHz clock and hold reset for 10 cycles."""
    cocotb.start_soon(Clock(dut.clk, 100, unit="ns").start())
    dut.ena.value = 1
    dut.ui_in.value = 0
    dut.uio_in.value = 0
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 10)
    dut.rst_n.value = 1
    await FallingEdge(dut.clk)


async def settle(dut, cycles):
    """Wait [cycles] rising edges, then sample on the falling edge."""
    await ClockCycles(dut.clk, cycles)
    await FallingEdge(dut.clk)


@cocotb.test()
async def test_ui_in_to_uo_out(dut):
    await start(dut)
    for value in (0x00, 0xA5, 0x3C, 0xFF):
        dut.ui_in.value = value
        await settle(dut, LATENCY)
        assert dut.uo_out.value.to_unsigned() == value


@cocotb.test()
async def test_uio4_inverts(dut):
    await start(dut)
    dut.ui_in.value = 0xA5
    dut.uio_in.value = 0b0001_0000
    await settle(dut, LATENCY)
    assert dut.uo_out.value.to_unsigned() == 0x5A


@cocotb.test()
async def test_bidirectional_pins(dut):
    await start(dut)
    assert dut.uio_oe.value.to_unsigned() == 0x0F  # uio[3:0] outputs, uio[7:4] inputs
    first = dut.uio_out.value.to_unsigned() & 0xF
    for step in range(1, 20):
        await FallingEdge(dut.clk)  # one rising edge later
        assert dut.uio_out.value.to_unsigned() & 0xF == (first + step) % 16
    assert dut.uio_out.value.to_unsigned() >> 4 == 0  # undriven bits read as 0
