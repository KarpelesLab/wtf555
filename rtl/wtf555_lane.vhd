-------------------------------------------------------------------------------
-- wtf555_lane - one complete 555, in digital form
--
-- Contains everything the original has, minus the silicon:
--   * a 16-bit "capacitor" that charges and discharges exponentially
--     (v += (VCC - v) / 2**TAU_SHIFT, just like a real RC network)
--   * the resistor ladder: upper threshold = CTRL, lower threshold = CTRL / 2
--   * the two comparators
--   * the SR flip-flop, with the original priority RESET > TRIGGER > THRESHOLD
--   * the discharge transistor (it drains the capacitor while the latch is low)
--
-- mode = '0'  astable   : TRIG and THRES are both wired to the capacitor.
--                         charge tick   = (ra + rb + 1) clocks
--                         discharge tick = (rb + 1) clocks
-- mode = '1'  monostable: TRIG comes from the trig_n pin, THRES from the
--                         capacitor, which is clamped to zero while idle.
--                         charge tick   = (ra + 1) clocks
--
-- Three of these run in parallel; each has its own input synchronisers so
-- that not even a metastable flop is a single point of failure.
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.wtf555_pkg.all;

entity wtf555_lane is
  generic (
    LOCKIN_LEN  : positive := 2;        -- samples to accept a trigger (fast)
    TURNOFF_LEN : positive := 6;        -- samples to accept a threshold (slow)
    TAU_SHIFT   : positive := 4         -- RC time constant = 2**TAU_SHIFT ticks
  );
  port (
    clk     : in  std_logic;
    rst     : in  std_logic;            -- synchronous, from the supervisor
    -- asynchronous 555 pins
    trig_n  : in  std_logic;
    thres   : in  std_logic;
    reset_n : in  std_logic;
    -- quasi-static configuration (synchronous to clk)
    mode    : in  std_logic;
    ra      : in  std_logic_vector(7 downto 0);
    rb      : in  std_logic_vector(7 downto 0);
    ctrl    : in  std_logic_vector(7 downto 0);
    -- fault injection (self test / SEU emulation): inverts the lane output
    inject  : in  std_logic;
    -- results
    q       : out std_logic;
    clamped : out std_logic             -- ctrl was outside the legal range
  );
end entity wtf555_lane;

architecture rtl of wtf555_lane is

  constant C_FULL : unsigned(15 downto 0) := (others => '1');

  signal trig_n_s  : std_logic;
  signal thres_s   : std_logic;
  signal reset_n_s : std_logic;

  signal ctrl_c    : unsigned(7 downto 0);
  signal upper     : unsigned(15 downto 0);
  signal lower     : unsigned(15 downto 0);

  signal vcap      : unsigned(15 downto 0) := (others => '0');
  signal pre       : unsigned(8 downto 0)  := (others => '0');
  signal period    : unsigned(8 downto 0);

  signal cmp_trig  : std_logic;
  signal cmp_thres : std_logic;
  signal trig_raw  : std_logic;
  signal thres_raw : std_logic;
  signal trig_f    : std_logic;
  signal thres_f   : std_logic;

  signal ff        : std_logic := '0';

begin

  -----------------------------------------------------------------------------
  -- Pin synchronisers (per lane, on purpose)
  -----------------------------------------------------------------------------
  u_sync_trig : entity work.wtf555_sync
    generic map (STAGES => 2, INIT => '1')
    port map (clk => clk, d => trig_n, q => trig_n_s);

  u_sync_thres : entity work.wtf555_sync
    generic map (STAGES => 2, INIT => '0')
    port map (clk => clk, d => thres, q => thres_s);

  u_sync_reset : entity work.wtf555_sync
    generic map (STAGES => 2, INIT => '0')
    port map (clk => clk, d => reset_n, q => reset_n_s);

  -----------------------------------------------------------------------------
  -- Resistor ladder, with the control voltage clamped to something sane
  -----------------------------------------------------------------------------
  ctrl_c <= C_CTRL_MIN when unsigned(ctrl) < C_CTRL_MIN else
            C_CTRL_MAX when unsigned(ctrl) > C_CTRL_MAX else
            unsigned(ctrl);
  clamped <= '1' when ctrl_c /= unsigned(ctrl) else '0';

  upper <= ctrl_c & x"00";
  lower <= '0' & upper(15 downto 1);

  -----------------------------------------------------------------------------
  -- Comparators
  -----------------------------------------------------------------------------
  cmp_trig  <= '1' when vcap < lower  else '0';
  cmp_thres <= '1' when vcap >= upper else '0';

  trig_raw  <= cmp_trig when mode = '0' else not trig_n_s;
  thres_raw <= cmp_thres or thres_s;

  -- fast to lock in ...
  u_filt_trig : entity work.wtf555_afilter
    generic map (SET_LEN => LOCKIN_LEN, CLR_LEN => 1)
    port map (clk => clk, rst => rst, d => trig_raw, q => trig_f);

  -- ... slow to turn off
  u_filt_thres : entity work.wtf555_afilter
    generic map (SET_LEN => TURNOFF_LEN, CLR_LEN => 1)
    port map (clk => clk, rst => rst, d => thres_raw, q => thres_f);

  -----------------------------------------------------------------------------
  -- The flip-flop
  -----------------------------------------------------------------------------
  p_latch : process (clk)
  begin
    if rising_edge(clk) then
      if rst = '1' or reset_n_s = '0' then
        ff <= '0';
      elsif trig_f = '1' then
        ff <= '1';
      elsif thres_f = '1' then
        ff <= '0';
      end if;
    end if;
  end process p_latch;

  -----------------------------------------------------------------------------
  -- R, R and C
  -----------------------------------------------------------------------------
  period <= resize(unsigned(ra), 9) + 1                when mode = '1' else
            resize(unsigned(ra), 9) + unsigned(rb) + 1 when ff = '1'   else
            resize(unsigned(rb), 9) + 1;

  p_cap : process (clk)
    variable v_delta : unsigned(15 downto 0);
  begin
    if rising_edge(clk) then
      if rst = '1' then
        vcap <= (others => '0');
        pre  <= (others => '0');
      elsif mode = '1' and ff = '0' then
        -- monostable idle: the discharge transistor wins instantly
        vcap <= (others => '0');
        pre  <= (others => '0');
      elsif pre >= period - 1 then
        pre <= (others => '0');
        if ff = '1' then
          v_delta := shift_right(C_FULL - vcap, TAU_SHIFT);
          if v_delta = 0 and vcap /= C_FULL then
            v_delta := to_unsigned(1, 16);
          end if;
          vcap <= vcap + v_delta;
        else
          v_delta := shift_right(vcap, TAU_SHIFT);
          if v_delta = 0 and vcap /= 0 then
            v_delta := to_unsigned(1, 16);
          end if;
          vcap <= vcap - v_delta;
        end if;
      else
        pre <= pre + 1;
      end if;
    end if;
  end process p_cap;

  q <= ff xor inject;

end architecture rtl;
