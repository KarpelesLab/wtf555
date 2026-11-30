-------------------------------------------------------------------------------
-- wtf555 - a triple-redundant, dual-clock, self-testing, fail-safe 555 timer
--
--              +-------------------- clk_sys domain --------------------+
--   trig_n --->| lane 0 --+                                             |
--   thres  --->| lane 1 --+--> voter A --> out_p reg --+                |
--   reset_n -->| lane 2 --+--> voter B --> out_n reg --|--+             |
--              |    ^              |                   |  |             |
--              |    | rst/inject   v                   |  |             |
--              |  supervisor (POST, lockout, ack) -----+  |             |
--              |    ^        | heartbeat (only while sane)|             |
--              +----|--------|----------------------------|-------------+
--                   |        v                            v
--              +----|-- clk_wdg domain ---+        dout   = out_p and wdg_ok
--              | heartbeat   window       |        dout_n = out_n or not wdg_ok
--              | generator   watchdog ----|------> wdg_ok
--              +--------------------------+
--
-- Each clock domain watches the other with a window watchdog. If clk_wdg
-- misbehaves the supervisor trips. If clk_sys misbehaves (or the supervisor
-- loses its mind) the watchdog domain gates the output pins directly, with
-- no help needed from the dead domain.
--
-- Safe state: dout = '0', dout_n = '1', disch = '1' (capacitor drained).
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.wtf555_pkg.all;

entity wtf555 is
  generic (
    SYS_KHZ       : positive := 100_000;  -- clk_sys frequency
    WDG_KHZ       : positive := 12_000;   -- clk_wdg frequency (independent!)
    HB_DIV_SYS    : positive := 6;        -- sys heartbeat toggles every 2**n clocks
    HB_DIV_WDG    : positive := 3;        -- wdg heartbeat toggles every 2**n clocks
    QUAL_LEN      : positive := 8;        -- good heartbeats before a clock is trusted
    LOCKIN_LEN    : positive := 2;        -- samples to turn on  (fast)
    TURNOFF_LEN   : positive := 6;        -- samples to turn off (slow)
    TAU_SHIFT     : positive := 4;        -- RC constant = 2**TAU_SHIFT ticks
    MISMATCH_TOL  : positive := 4;        -- clocks a lane may dissent
    BOOT_LEN      : positive := 64;
    ARM_LEN       : positive := 64;
    ACK_LEN       : positive := 1024;     -- clocks fault_ack must be held
    MAX_ON_CYCLES : natural  := 0         -- stuck-on guard, 0 = off
  );
  port (
    clk_sys     : in  std_logic;
    clk_wdg     : in  std_logic;
    arst_n      : in  std_logic;        -- asynchronous master reset
    -- the classic eight pins, more or less
    trig_n      : in  std_logic;        -- pin 2
    dout        : out std_logic;        -- pin 3
    reset_n     : in  std_logic;        -- pin 4
    ctrl        : in  std_logic_vector(7 downto 0);  -- pin 5, x"AA" = 2/3 VCC
    thres       : in  std_logic;        -- pin 6 (external force-off; the
                                        --        capacitor is wired internally)
    disch       : out std_logic;        -- pin 7, '1' = transistor conducting
    -- the R and C you would have soldered on
    mode        : in  std_logic;        -- '0' astable, '1' monostable
    ra          : in  std_logic_vector(7 downto 0);
    rb          : in  std_logic_vector(7 downto 0);
    -- things a 555 never had
    dout_n      : out std_logic;        -- complementary rail
    fault_ack   : in  std_logic;
    tst_inject  : in  std_logic_vector(2 downto 0);  -- flip a lane (test/SEU)
    ready       : out std_logic;
    tripped     : out std_logic;
    degraded    : out std_logic;        -- running on two lanes
    ctrl_clamp  : out std_logic;
    lane_fault  : out std_logic_vector(2 downto 0);
    fault       : out std_logic_vector(6 downto 0)
  );
end entity wtf555;

architecture rtl of wtf555 is

  -- sys domain
  signal rst_sys     : std_logic;
  signal hb_cnt_sys  : unsigned(HB_DIV_SYS downto 0) := (others => '0');
  signal hb_sys      : std_logic := '0';
  signal healthy     : std_logic;
  signal wdgclk_ok   : std_logic;
  signal wdg_perm    : std_logic;
  signal ack_s       : std_logic;
  signal tst_s       : std_logic_vector(2 downto 0);
  signal sup_inject  : std_logic_vector(2 downto 0);
  signal lane_inject : std_logic_vector(2 downto 0);
  signal lane_rst    : std_logic;
  signal lane_q      : std_logic_vector(2 downto 0);
  signal lane_clamp  : std_logic_vector(2 downto 0);
  signal voted_a     : std_logic;
  signal voted_b     : std_logic;
  signal mism_a      : std_logic_vector(2 downto 0);
  signal mism_b      : std_logic_vector(2 downto 0);
  signal out_en      : std_logic;
  signal out_p_r     : std_logic := '0';
  signal out_n_r     : std_logic := '1';
  signal rail_err    : std_logic;

  -- wdg domain
  signal rst_wdg     : std_logic;
  signal hb_cnt_wdg  : unsigned(HB_DIV_WDG downto 0) := (others => '0');
  signal hb_wdg      : std_logic := '0';
  signal wdg_ok      : std_logic;

  signal dout_i      : std_logic;

  -- redundancy is the whole point: forbid the tools from merging it away
  attribute dont_touch            : string;
  attribute dont_touch of lane_q  : signal is "true";
  attribute dont_touch of voted_a : signal is "true";
  attribute dont_touch of voted_b : signal is "true";
  attribute dont_touch of out_p_r : signal is "true";
  attribute dont_touch of out_n_r : signal is "true";

begin

  -----------------------------------------------------------------------------
  -- Resets: one synchroniser per domain
  -----------------------------------------------------------------------------
  u_rst_sys : entity work.wtf555_rstsync
    port map (clk => clk_sys, arst_n => arst_n, rst => rst_sys);

  u_rst_wdg : entity work.wtf555_rstsync
    port map (clk => clk_wdg, arst_n => arst_n, rst => rst_wdg);

  -----------------------------------------------------------------------------
  -- Heartbeats
  -----------------------------------------------------------------------------
  -- sys: only beats while the supervisor state machine is provably sane
  p_hb_sys : process (clk_sys)
  begin
    if rising_edge(clk_sys) then
      if rst_sys = '1' then
        hb_cnt_sys <= (others => '0');
      elsif healthy = '1' then
        hb_cnt_sys <= hb_cnt_sys + 1;
      end if;
      hb_sys <= hb_cnt_sys(HB_DIV_SYS);
    end if;
  end process p_hb_sys;

  p_hb_wdg : process (clk_wdg)
  begin
    if rising_edge(clk_wdg) then
      if rst_wdg = '1' then
        hb_cnt_wdg <= (others => '0');
      else
        hb_cnt_wdg <= hb_cnt_wdg + 1;
      end if;
      hb_wdg <= hb_cnt_wdg(HB_DIV_WDG);
    end if;
  end process p_hb_wdg;

  -----------------------------------------------------------------------------
  -- Mutual clock supervision
  -----------------------------------------------------------------------------
  -- sys watches wdg
  u_mon_wdg : entity work.wtf555_clkmon
    generic map (
      MIN_CNT  => win_min(HB_DIV_WDG, SYS_KHZ, WDG_KHZ),
      MAX_CNT  => win_max(HB_DIV_WDG, SYS_KHZ, WDG_KHZ),
      QUAL_LEN => QUAL_LEN)
    port map (clk => clk_sys, rst => rst_sys, hb => hb_wdg, ok => wdgclk_ok);

  -- wdg watches sys
  u_mon_sys : entity work.wtf555_clkmon
    generic map (
      MIN_CNT  => win_min(HB_DIV_SYS, WDG_KHZ, SYS_KHZ),
      MAX_CNT  => win_max(HB_DIV_SYS, WDG_KHZ, SYS_KHZ),
      QUAL_LEN => QUAL_LEN)
    port map (clk => clk_wdg, rst => rst_wdg, hb => hb_sys, ok => wdg_ok);

  u_sync_perm : entity work.wtf555_sync
    generic map (STAGES => 2, INIT => '0')
    port map (clk => clk_sys, d => wdg_ok, q => wdg_perm);

  -----------------------------------------------------------------------------
  -- Housekeeping inputs
  -----------------------------------------------------------------------------
  u_sync_ack : entity work.wtf555_sync
    generic map (STAGES => 2, INIT => '0')
    port map (clk => clk_sys, d => fault_ack, q => ack_s);

  g_tst : for i in 0 to 2 generate
    u_sync_tst : entity work.wtf555_sync
      generic map (STAGES => 2, INIT => '0')
      port map (clk => clk_sys, d => tst_inject(i), q => tst_s(i));
  end generate g_tst;

  lane_inject <= sup_inject xor tst_s;

  -----------------------------------------------------------------------------
  -- Three 555s
  -----------------------------------------------------------------------------
  g_lane : for i in 0 to 2 generate
    attribute dont_touch of u_lane : label is "true";
  begin
    u_lane : entity work.wtf555_lane
      generic map (
        LOCKIN_LEN  => LOCKIN_LEN,
        TURNOFF_LEN => TURNOFF_LEN,
        TAU_SHIFT   => TAU_SHIFT)
      port map (
        clk     => clk_sys,
        rst     => lane_rst,
        trig_n  => trig_n,
        thres   => thres,
        reset_n => reset_n,
        mode    => mode,
        ra      => ra,
        rb      => rb,
        ctrl    => ctrl,
        inject  => lane_inject(i),
        q       => lane_q(i),
        clamped => lane_clamp(i));
  end generate g_lane;

  -----------------------------------------------------------------------------
  -- Two voters, one per output rail
  -----------------------------------------------------------------------------
  b_vote : block
    attribute dont_touch of u_voter_a : label is "true";
    attribute dont_touch of u_voter_b : label is "true";
  begin
    u_voter_a : entity work.wtf555_voter
      port map (lanes => lane_q, voted => voted_a, mism => mism_a);
    u_voter_b : entity work.wtf555_voter
      port map (lanes => lane_q, voted => voted_b, mism => mism_b);
  end block b_vote;

  -----------------------------------------------------------------------------
  -- Supervisor
  -----------------------------------------------------------------------------
  u_sup : entity work.wtf555_supervisor
    generic map (
      BOOT_LEN      => BOOT_LEN,
      ARM_LEN       => ARM_LEN,
      ACK_LEN       => ACK_LEN,
      MISMATCH_TOL  => MISMATCH_TOL,
      MAX_ON_CYCLES => MAX_ON_CYCLES)
    port map (
      clk        => clk_sys,
      rst        => rst_sys,
      wdgclk_ok  => wdgclk_ok,
      wdg_perm   => wdg_perm,
      rail_err   => rail_err,
      fault_ack  => ack_s,
      voted_a    => voted_a,
      voted_b    => voted_b,
      mism_a     => mism_a,
      mism_b     => mism_b,
      lane_rst   => lane_rst,
      inject     => sup_inject,
      out_en     => out_en,
      healthy    => healthy,
      ready      => ready,
      tripped    => tripped,
      degraded   => degraded,
      lane_fault => lane_fault,
      fault      => fault);

  -----------------------------------------------------------------------------
  -- Dual-rail output stage
  -----------------------------------------------------------------------------
  p_out : process (clk_sys)
  begin
    if rising_edge(clk_sys) then
      if rst_sys = '1' then
        out_p_r <= '0';
        out_n_r <= '1';
      else
        out_p_r <= voted_a and out_en;
        out_n_r <= not (voted_b and out_en);
      end if;
    end if;
  end process p_out;

  rail_err <= '1' when out_p_r = out_n_r else '0';

  -- Final gate. wdg_ok is a clk_wdg register: it can pull the pins to the safe
  -- state even when clk_sys has stopped with out_p_r frozen high.
  dout_i <= out_p_r and wdg_ok;
  dout   <= dout_i;
  dout_n <= out_n_r or not wdg_ok;
  disch  <= not dout_i;

  ctrl_clamp <= maj3(lane_clamp);

end architecture rtl;
