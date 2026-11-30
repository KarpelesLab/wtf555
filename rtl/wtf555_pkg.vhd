-------------------------------------------------------------------------------
-- wtf555_pkg - shared types, encodings and helpers for the WTF555
--
-- "The 555 timer has been around since the 1970s.
--  Somewhere, someone is writing 200 lines of code to replace one."
--
-- Challenge accepted. And then some.
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

package wtf555_pkg is

  -----------------------------------------------------------------------------
  -- Supervisor FSM encoding.
  -- One-hot, so every single-bit upset lands on an illegal code (zero or two
  -- bits set). The register is additionally mirrored in an inverted shadow.
  -----------------------------------------------------------------------------
  subtype t_state is std_logic_vector(6 downto 0);
  constant ST_BOOT : t_state := "0000001";  -- settle after reset
  constant ST_WAIT : t_state := "0000010";  -- wait for both clocks to qualify
  constant ST_POST : t_state := "0000100";  -- power-on self test of the voters
  constant ST_ARM  : t_state := "0001000";  -- lanes running, output still muted
  constant ST_RUN  : t_state := "0010000";  -- output live
  constant ST_TRIP : t_state := "0100000";  -- locked out, output safe
  constant ST_ACK  : t_state := "1000000";  -- operator is holding fault_ack

  function is_legal (s : t_state) return boolean;

  -----------------------------------------------------------------------------
  -- Sticky fault cause bits
  -----------------------------------------------------------------------------
  subtype t_fault is std_logic_vector(6 downto 0);
  constant F_LANES   : natural := 0;  -- two or more TMR lanes disagree
  constant F_WDGCLK  : natural := 1;  -- clk_wdg outside its window (seen by sys)
  constant F_FSM     : natural := 2;  -- illegal supervisor state / shadow mismatch
  constant F_POST    : natural := 3;  -- power-on self test failed
  constant F_STUCK   : natural := 4;  -- output high for longer than allowed
  constant F_WDGKILL : natural := 5;  -- watchdog domain withdrew its permission
  constant F_RAIL    : natural := 6;  -- dual-rail output stage not complementary

  -----------------------------------------------------------------------------
  -- Power-on self test vectors: what to inject and what the voters must say
  -----------------------------------------------------------------------------
  constant C_POST_STEPS : natural := 6;

  type t_post_vec is record
    inject : std_logic_vector(2 downto 0);
    voted  : std_logic;
    mism   : std_logic_vector(2 downto 0);
  end record;

  function post_vector (step : natural) return t_post_vec;

  -----------------------------------------------------------------------------
  -- Control voltage clamp (in 1/256ths of "VCC")
  -----------------------------------------------------------------------------
  constant C_CTRL_MIN : unsigned(7 downto 0) := x"20";
  constant C_CTRL_MAX : unsigned(7 downto 0) := x"E0";

  -----------------------------------------------------------------------------
  -- Helpers
  -----------------------------------------------------------------------------
  function clog2 (n : positive) return natural;       -- bits to count 0..n-1
  function maxi (a, b : integer) return integer;
  function maj3 (v : std_logic_vector(2 downto 0)) return std_logic;
  function ones3 (v : std_logic_vector(2 downto 0)) return natural;

  -- Clock-monitor window, in monitor-clock cycles, for a heartbeat that
  -- toggles every 2**hb_div cycles of the monitored clock.
  function win_min (hb_div, mon_khz, src_khz : positive) return positive;
  function win_max (hb_div, mon_khz, src_khz : positive) return positive;

end package wtf555_pkg;

package body wtf555_pkg is

  function is_legal (s : t_state) return boolean is
  begin
    return s = ST_BOOT or s = ST_WAIT or s = ST_POST or s = ST_ARM
        or s = ST_RUN  or s = ST_TRIP or s = ST_ACK;
  end function;

  function post_vector (step : natural) return t_post_vec is
    variable hot : std_logic_vector(2 downto 0) := "000";
    variable r   : t_post_vec;
  begin
    hot(step mod 3) := '1';
    r.mism := hot;
    if step < 3 then
      r.inject := hot;        -- one liar: it must be outvoted and identified
      r.voted  := '0';
    else
      r.inject := not hot;    -- two liars: they win, the honest one is blamed
      r.voted  := '1';
    end if;
    return r;
  end function;

  function clog2 (n : positive) return natural is
    variable r : natural := 0;
    variable v : natural := n - 1;
  begin
    while v > 0 loop
      r := r + 1;
      v := v / 2;
    end loop;
    return r;
  end function;

  function maxi (a, b : integer) return integer is
  begin
    if a > b then return a; else return b; end if;
  end function;

  function maj3 (v : std_logic_vector(2 downto 0)) return std_logic is
  begin
    return (v(0) and v(1)) or (v(1) and v(2)) or (v(0) and v(2));
  end function;

  function ones3 (v : std_logic_vector(2 downto 0)) return natural is
    variable n : natural := 0;
  begin
    for i in v'range loop
      if v(i) = '1' then n := n + 1; end if;
    end loop;
    return n;
  end function;

  function win_expected (hb_div, mon_khz, src_khz : positive) return positive is
  begin
    return maxi(1, ((2 ** hb_div) * mon_khz) / src_khz);
  end function;

  function win_min (hb_div, mon_khz, src_khz : positive) return positive is
  begin
    return maxi(1, win_expected(hb_div, mon_khz, src_khz) / 2 - 1);
  end function;

  function win_max (hb_div, mon_khz, src_khz : positive) return positive is
  begin
    return win_expected(hb_div, mon_khz, src_khz) * 2 + 2;
  end function;

end package body wtf555_pkg;
