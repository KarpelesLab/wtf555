# WTF555

> The 555 timer has been around since the 1970s.
> Somewhere, someone is writing 200 lines of code to replace one.
> — [@MakeAugusta](https://x.com/MakeAugusta/status/2127232411645665401)

Challenge accepted: about 1100 lines of VHDL (plus a 400-line testbench) that
replace one 555. It needs an FPGA, two independent oscillators and a fault
acknowledge button. In exchange it is rather hard to make it do the wrong thing.

## What is in the box

| Original 555            | WTF555                                                                 |
|-------------------------|------------------------------------------------------------------------|
| R, R and C              | `ra`, `rb` and a 16-bit capacitor that charges exponentially           |
| Resistor ladder         | `ctrl` (pin 5): upper threshold = `ctrl`, lower = `ctrl / 2`, clamped  |
| Two comparators         | Two comparators, each behind a glitch filter                           |
| SR flip-flop            | SR flip-flop, same priority: RESET > TRIGGER > THRESHOLD               |
| Discharge transistor    | `disch`, and it really drains the capacitor                            |
| One of everything       | Three of everything, two voters, and a supervisor that trusts nobody   |

`mode = '0'` is astable (`t_high ≈ 0.693·(ra+rb)·C`, `t_low ≈ 0.693·rb·C`),
`mode = '1'` is monostable (`t ≈ 1.1·ra·C`), with C = `2**TAU_SHIFT` ticks.
The first astable cycle is longer because the capacitor starts empty, exactly
like on the real part.

## Fail-safe features

- **Triple modular redundancy.** Three complete 555 lanes, each with its own
  input synchronisers. A lane that disagrees for more than `MISMATCH_TOL`
  clocks is written off (`degraded`); a second one trips the device.
- **Two voters, dual-rail output.** `dout` and `dout_n` come from separate
  voters and registers and are checked for being complementary.
- **Two clocks watching each other.** `clk_sys` and `clk_wdg` each run a
  window watchdog on the other's heartbeat (too slow, stopped *and* too fast).
  The `clk_sys` heartbeat only beats while the supervisor state machine is in
  a legal one-hot state that matches its inverted shadow copy.
- **The watchdog domain gates the pins directly**, so the output goes safe
  even when `clk_sys` stops dead with the output high.
- **Power-on self test.** Before every start the supervisor lies through one
  lane, then through two, and checks both voters reach the right verdict and
  blame the right lane.
- **Stuck-on guard.** Output high for more than `MAX_ON_CYCLES` is a fault.
- **Asymmetry everywhere.**
  - Signal path: a trigger locks in after `LOCKIN_LEN` samples (default 2),
    a threshold only turns it off after `TURNOFF_LEN` samples (default 6).
  - Safety path: tripping takes one clock; leaving the lockout needs healthy
    clocks, a fresh rising edge on `fault_ack` (a stuck button does nothing),
    `fault_ack` held for `ACK_LEN` clocks, and a complete new self test.
  - Clock trust is lost on the first bad heartbeat and regained after
    `QUAL_LEN` good ones.

Safe state: `dout = '0'`, `dout_n = '1'`, `disch = '1'`.
`fault[6:0]` records why: lanes, wdg clock, FSM, POST, stuck-on, wdg veto, rails.

## Known ways to still lose

- Two lanes upset in the same way within `MISMATCH_TOL` clocks outvote the
  honest one. That is what 2-out-of-3 means. The stuck-on guard is the backstop.
- If both clocks stop at once the output freezes where it was. Buy a 555.
- `mode`, `ra`, `rb` and `ctrl` are assumed synchronous to `clk_sys`.

## Running it

```sh
make sim     # xsim: self-checking testbench, 49 checks
make synth   # Vivado: out-of-context synth + place + route, timing/CDC/TMR checks
```

Validated with Vivado 2026.1 on `xc7a35tcpg236-1`: about 400 LUTs and 224
flip-flops, 100 MHz met, no critical CDC findings, all three lanes survive
synthesis un-merged. The NE555 has roughly 25 transistors.

## License

[WTFPL](LICENSE), obviously.
