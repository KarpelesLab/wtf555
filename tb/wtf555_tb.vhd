-------------------------------------------------------------------------------
-- wtf555_tb - self-checking testbench for the WTF555
--
-- Exercises the 555 behaviour (astable, monostable, reset, control voltage)
-- and then abuses it: lane upsets, a dead watchdog clock, a dead system clock,
-- a stuck trigger, an impatient operator and an operator leaning on the ack
-- button.
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
use work.wtf555_pkg.all;

entity wtf555_tb is
end entity wtf555_tb;

architecture sim of wtf555_tb is

  constant T_SYS : time := 10 ns;       -- 100 MHz
  constant T_WDG : time := 83 ns;       -- ~12 MHz

  constant C_ACK_LEN : positive := 200;
  constant C_MAX_ON  : natural  := 8000;

  signal clk_sys    : std_logic := '0';
  signal clk_wdg    : std_logic := '0';
  signal sys_run    : boolean   := true;
  signal wdg_run    : boolean   := true;
  signal wdg_fast   : boolean   := false;
  signal arst_n     : std_logic := '0';

  signal trig_n     : std_logic := '1';
  signal thres      : std_logic := '0';
  signal reset_n    : std_logic := '1';
  signal ctrl       : std_logic_vector(7 downto 0) := x"AA";
  signal mode       : std_logic := '0';
  signal ra         : std_logic_vector(7 downto 0) := x"03";
  signal rb         : std_logic_vector(7 downto 0) := x"01";
  signal fault_ack  : std_logic := '0';
  signal tst_inject : std_logic_vector(2 downto 0) := "000";

  signal dout       : std_logic;
  signal dout_n     : std_logic;
  signal disch      : std_logic;
  signal ready      : std_logic;
  signal tripped    : std_logic;
  signal degraded   : std_logic;
  signal ctrl_clamp : std_logic;
  signal lane_fault : std_logic_vector(2 downto 0);
  signal fault      : std_logic_vector(6 downto 0);

  signal ready_d    : std_logic := '0';
  signal checks     : natural := 0;

begin

  -----------------------------------------------------------------------------
  -- Clocks (individually stoppable)
  -----------------------------------------------------------------------------
  p_clk_sys : process
  begin
    wait for T_SYS / 2;
    if sys_run then clk_sys <= not clk_sys; end if;
  end process p_clk_sys;

  p_clk_wdg : process
  begin
    if wdg_fast then wait for T_WDG / 8; else wait for T_WDG / 2; end if;
    if wdg_run then clk_wdg <= not clk_wdg; end if;
  end process p_clk_wdg;

  -----------------------------------------------------------------------------
  -- DUT
  -----------------------------------------------------------------------------
  dut : entity work.wtf555
    generic map (
      SYS_KHZ       => 100_000,
      WDG_KHZ       => 12_048,
      BOOT_LEN      => 16,
      ARM_LEN       => 16,
      ACK_LEN       => C_ACK_LEN,
      MAX_ON_CYCLES => C_MAX_ON)
    port map (
      clk_sys    => clk_sys,
      clk_wdg    => clk_wdg,
      arst_n     => arst_n,
      trig_n     => trig_n,
      dout       => dout,
      reset_n    => reset_n,
      ctrl       => ctrl,
      thres      => thres,
      disch      => disch,
      mode       => mode,
      ra         => ra,
      rb         => rb,
      dout_n     => dout_n,
      fault_ack  => fault_ack,
      tst_inject => tst_inject,
      ready      => ready,
      tripped    => tripped,
      degraded   => degraded,
      ctrl_clamp => ctrl_clamp,
      lane_fault => lane_fault,
      fault      => fault);

  -----------------------------------------------------------------------------
  -- Invariants, checked continuously
  -----------------------------------------------------------------------------
  -- the rails are always complementary and disch mirrors the output
  p_inv_rails : process
  begin
    wait on dout, dout_n, disch;
    wait for 100 ps;                    -- let the delta cycles settle
    assert dout_n = not dout
      report "INVARIANT: dout/dout_n not complementary" severity failure;
    assert disch = not dout
      report "INVARIANT: disch does not mirror dout" severity failure;
  end process p_inv_rails;

  -- no output unless the supervisor says we are ready
  p_inv_ready : process (clk_sys)
  begin
    if falling_edge(clk_sys) then
      ready_d <= ready;
      if ready = '0' and ready_d = '0' then
        assert dout = '0'
          report "INVARIANT: dout high while not ready" severity failure;
      end if;
    end if;
  end process p_inv_ready;

  -----------------------------------------------------------------------------
  -- Stimulus
  -----------------------------------------------------------------------------
  p_stim : process

    procedure check (cond : boolean; msg : string) is
    begin
      checks <= checks + 1;
      assert cond report "FAILED: " & msg severity failure;
      report "ok: " & msg;
    end procedure;

    procedure sys_ticks (n : natural) is
    begin
      for i in 1 to n loop
        wait until rising_edge(clk_sys);
      end loop;
    end procedure;

    procedure wait_ready (timeout : time; msg : string) is
    begin
      if ready /= '1' then
        wait until ready = '1' for timeout;
      end if;
      check(ready = '1', msg);
    end procedure;

    procedure wait_trip (timeout : time; bit_no : natural; msg : string) is
    begin
      if tripped /= '1' then
        wait until tripped = '1' for timeout;
      end if;
      check(tripped = '1' and fault(bit_no) = '1', msg);
      sys_ticks(3);
      check(dout = '0' and dout_n = '1' and disch = '1', "outputs in safe state");
    end procedure;

    procedure acknowledge (msg : string) is
    begin
      fault_ack <= '0';
      sys_ticks(10);
      fault_ack <= '1';
      wait_ready(100 us, msg);
      fault_ack <= '0';
      check(fault = "0000000" and lane_fault = "000" and tripped = '0',
            "fault record cleared after recovery");
    end procedure;

    -- measure one high phase and one low phase, in clk_sys cycles
    procedure measure (variable hi, lo : out natural) is
      variable t0, t1, t2 : time;
    begin
      wait until rising_edge(dout) for 1 ms;
      t0 := now;
      wait until falling_edge(dout) for 1 ms;
      t1 := now;
      wait until rising_edge(dout) for 1 ms;
      t2 := now;
      hi := (t1 - t0) / T_SYS;
      lo := (t2 - t1) / T_SYS;
    end procedure;

    procedure fire_trigger is
    begin
      wait until rising_edge(clk_sys);
      trig_n <= '0';
      sys_ticks(5);
      trig_n <= '1';
    end procedure;

    variable hi, lo, hi2, lo2 : natural;
    variable t0 : time;

  begin
    ---------------------------------------------------------------------------
    report "=== 1. power-up: clock qualification and self test ===";
    wait for 100 ns;
    arst_n <= '1';
    sys_ticks(50);
    check(ready = '0' and dout = '0', "output muted while booting");
    wait_ready(200 us, "ready after BOOT/WAIT/POST/ARM");
    check(fault = "0000000" and degraded = '0', "no faults after self test");

    ---------------------------------------------------------------------------
    report "=== 2. astable ===";
    measure(hi, lo);                    -- first cycle charges from 0 V: longer,
    report "first cycle from empty capacitor: high " & integer'image(hi) & " clk";
    measure(hi2, lo2);                  -- exactly like the real thing
    check(hi > hi2, "first cycle is longer, like on a real 555");
    hi := hi2; lo := lo2;
    report "astable ra=3 rb=1 ctrl=AA: high " & integer'image(hi)
         & " clk, low " & integer'image(lo) & " clk";
    -- ~0.693 * 16 = 11 ticks per phase; charge tick 5 clk, discharge tick 2 clk
    check(hi >= 50 and hi <= 75, "astable high time ~ ln2 * (ra+rb) * C");
    check(lo >= 20 and lo <= 35, "astable low time ~ ln2 * rb * C");

    ra <= x"09"; rb <= x"04";
    measure(hi2, lo2);
    measure(hi2, lo2);
    report "astable ra=9 rb=4 ctrl=AA: high " & integer'image(hi2)
         & " clk, low " & integer'image(lo2) & " clk";
    check(hi2 > 2 * hi and lo2 > 2 * lo, "bigger resistors, slower oscillator");

    ctrl <= x"55";                      -- pull the control voltage down
    measure(hi, lo);
    measure(hi, lo);
    report "astable ra=9 rb=4 ctrl=55: high " & integer'image(hi)
         & " clk, low " & integer'image(lo) & " clk";
    check(hi < hi2, "lower control voltage shortens the high phase");
    check(ctrl_clamp = '0', "ctrl in range is not clamped");
    ctrl <= x"FF";
    sys_ticks(2);
    check(ctrl_clamp = '1', "absurd control voltage is clamped and flagged");
    ctrl <= x"AA"; ra <= x"03"; rb <= x"01";

    ---------------------------------------------------------------------------
    report "=== 3. RESET pin ===";
    wait until rising_edge(dout) for 1 ms;
    reset_n <= '0';
    sys_ticks(6);
    check(dout = '0', "reset_n forces the output low");
    sys_ticks(500);
    check(dout = '0' and tripped = '0', "held in reset, and that is not a fault");
    reset_n <= '1';
    wait until rising_edge(dout) for 10 us;
    check(dout = '1', "oscillation resumes after reset_n");

    ---------------------------------------------------------------------------
    report "=== 4. THRES pin (external force-off), slow turn-off ===";
    wait until rising_edge(dout) for 1 ms;
    wait until rising_edge(clk_sys);
    thres <= '1';
    t0 := now;
    wait until falling_edge(dout) for 1 us;
    thres <= '0';
    report "turn-off latency via thres: " & integer'image((now - t0) / T_SYS) & " clk";
    check((now - t0) / T_SYS >= 8, "turn-off is deliberately slower than lock-in");

    ---------------------------------------------------------------------------
    report "=== 5. monostable ===";
    mode <= '1';
    sys_ticks(200);
    check(dout = '0', "monostable idles low");
    -- a one-sample glitch must not fire it
    wait until rising_edge(clk_sys);
    wait for 1 ns;
    trig_n <= '0';
    wait for T_SYS;
    trig_n <= '1';
    sys_ticks(20);
    check(dout = '0', "single-sample trigger glitch rejected");
    -- a real trigger
    wait until rising_edge(clk_sys);
    trig_n <= '0';
    t0 := now;
    wait until rising_edge(dout) for 1 us;
    report "lock-in latency via trig_n: " & integer'image((now - t0) / T_SYS) & " clk";
    check(dout = '1' and (now - t0) / T_SYS <= 7, "trigger locks in fast");
    trig_n <= '1';
    t0 := now;
    wait until falling_edge(dout) for 1 ms;
    hi := (now - t0) / T_SYS;
    report "monostable ra=3: pulse " & integer'image(hi) & " clk";
    -- ~1.1 * 16 = 17.6 ticks of 4 clk
    check(hi >= 65 and hi <= 90, "monostable pulse ~ 1.1 * ra * C");
    sys_ticks(300);
    check(dout = '0', "one shot means one shot");

    ---------------------------------------------------------------------------
    report "=== 6. single lane upset: degrade, keep working ===";
    tst_inject <= "001";
    sys_ticks(30);
    check(degraded = '1' and lane_fault = "001" and tripped = '0',
          "lane 0 outvoted and written off, still running");
    fire_trigger;
    wait until rising_edge(dout) for 1 us;
    check(dout = '1', "output still works on two lanes");
    wait until falling_edge(dout) for 1 ms;

    ---------------------------------------------------------------------------
    report "=== 7. second lane upset: trip and lock out ===";
    tst_inject <= "011";
    wait_trip(1 us, F_LANES, "two bad lanes trip the supervisor");
    tst_inject <= "000";
    fire_trigger;
    sys_ticks(50);
    check(dout = '0', "trigger ignored while locked out");
    -- impatient operator: ack released too early
    fault_ack <= '1';
    sys_ticks(C_ACK_LEN / 2);
    fault_ack <= '0';
    sys_ticks(C_ACK_LEN * 2);
    check(tripped = '1', "short ack does not unlock");
    acknowledge("long ack + fresh self test unlocks");

    ---------------------------------------------------------------------------
    report "=== 8. self test catches a lane that is still broken ===";
    tst_inject <= "100";
    sys_ticks(30);
    check(lane_fault = "100" and tripped = '0', "lane 2 written off");
    tst_inject <= "110";
    wait_trip(1 us, F_LANES, "tripped again");
    tst_inject <= "100";                -- one lane stays stuck
    fault_ack <= '0';
    sys_ticks(10);
    fault_ack <= '1';
    sys_ticks(C_ACK_LEN + 100);
    check(tripped = '1' and fault(F_POST) = '1', "POST refuses a broken lane");
    -- operator now leans on the button forever: must not unlock
    sys_ticks(C_ACK_LEN * 4);
    check(tripped = '1', "stuck-high ack does not unlock");
    tst_inject <= "000";
    acknowledge("recovered once the lane is healthy");

    ---------------------------------------------------------------------------
    report "=== 9. watchdog clock dies ===";
    wdg_run <= false;
    wait_trip(5 us, F_WDGCLK, "loss of clk_wdg trips the supervisor");
    fault_ack <= '1';
    sys_ticks(C_ACK_LEN * 3);
    check(tripped = '1', "cannot acknowledge while clk_wdg is still dead");
    fault_ack <= '0';
    wdg_run <= true;
    wait for 20 us;
    check(tripped = '1', "clock coming back does not unlock by itself");
    acknowledge("recovered after clk_wdg returned");

    ---------------------------------------------------------------------------
    report "=== 10. watchdog clock runs 4x too fast ===";
    wdg_fast <= true;
    wait_trip(20 us, F_WDGCLK, "overclocked clk_wdg trips the supervisor");
    wdg_fast <= false;
    wait for 20 us;
    acknowledge("recovered after clk_wdg slowed down");

    ---------------------------------------------------------------------------
    report "=== 11. system clock dies with the output high ===";
    ra <= x"FF";                        -- long pulse: ~18 * 256 clk
    sys_ticks(4);
    fire_trigger;
    wait until rising_edge(dout) for 1 us;
    sys_ticks(300);
    check(dout = '1', "long pulse in progress");
    sys_run <= false;
    t0 := now;
    wait until dout = '0' for 10 us;
    report "watchdog domain killed the output after " & time'image(now - t0);
    check(dout = '0' and dout_n = '1' and disch = '1',
          "clk_wdg domain forces the safe state with clk_sys dead");
    wait for 50 us;
    check(dout = '0', "and keeps it there");
    sys_run <= true;
    wait_trip(5 us, F_WDGKILL, "supervisor wakes up, finds it was vetoed, trips");
    ra <= x"03";
    wait for 20 us;
    acknowledge("recovered after clk_sys returned");

    ---------------------------------------------------------------------------
    report "=== 12. stuck trigger: output on for too long ===";
    wait until rising_edge(clk_sys);
    trig_n <= '0';
    wait until rising_edge(dout) for 1 us;
    check(dout = '1', "output held high by stuck trigger");
    wait_trip((C_MAX_ON + 100) * T_SYS, F_STUCK, "stuck-on guard trips");
    trig_n <= '1';
    acknowledge("recovered after trigger released");

    ---------------------------------------------------------------------------
    report "=== 13. back to work ===";
    mode <= '0';
    measure(hi, lo);
    measure(hi, lo);
    check(hi >= 50 and hi <= 75 and lo >= 20 and lo <= 35,
          "astable timing unchanged after all that");

    ---------------------------------------------------------------------------
    report "=== 14. master reset ===";
    arst_n <= '0';
    sys_ticks(3);
    check(ready = '0' and dout = '0', "master reset mutes everything");
    arst_n <= '1';
    wait_ready(200 us, "comes back up after master reset");

    report "*** WTF555 TESTBENCH PASSED: " & integer'image(checks + 1) & " checks ***";
    finish;
  end process p_stim;

  -- global timeout
  p_timeout : process
  begin
    wait for 50 ms;
    report "TIMEOUT" severity failure;
  end process p_timeout;

end architecture sim;
