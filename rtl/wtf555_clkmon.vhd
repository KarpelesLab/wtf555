-------------------------------------------------------------------------------
-- wtf555_clkmon - window watchdog on a heartbeat from another clock domain
--
-- The foreign domain toggles `hb` at a known rate. We measure the spacing of
-- its edges with our own clock:
--   spacing < MIN_CNT  -> foreign clock too fast (or ours too slow)
--   spacing > MAX_CNT  -> foreign clock too slow or dead (or ours too fast)
--
-- `ok` drops on the very first bad measurement and only comes back after
-- QUAL_LEN consecutive good ones: trust is lost instantly and earned slowly.
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.wtf555_pkg.all;

entity wtf555_clkmon is
  generic (
    MIN_CNT  : positive := 4;
    MAX_CNT  : positive := 64;
    QUAL_LEN : positive := 8
  );
  port (
    clk : in  std_logic;
    rst : in  std_logic;
    hb  : in  std_logic;                -- asynchronous heartbeat
    ok  : out std_logic
  );
end entity wtf555_clkmon;

architecture rtl of wtf555_clkmon is
  constant C_CW : positive := clog2(MAX_CNT + 2);
  constant C_QW : positive := maxi(1, clog2(QUAL_LEN + 1));

  signal hb_s  : std_logic;
  signal hb_d  : std_logic := '0';
  signal cnt   : unsigned(C_CW - 1 downto 0) := (others => '0');
  signal good  : unsigned(C_QW - 1 downto 0) := (others => '0');
  signal armed : std_logic := '0';
  signal ok_r  : std_logic := '0';
begin

  u_sync : entity work.wtf555_sync
    generic map (STAGES => 3, INIT => '0')
    port map (clk => clk, d => hb, q => hb_s);

  process (clk)
  begin
    if rising_edge(clk) then
      hb_d <= hb_s;
      if rst = '1' then
        cnt   <= (others => '0');
        good  <= (others => '0');
        armed <= '0';
        ok_r  <= '0';
      elsif (hb_s xor hb_d) = '1' then
        cnt <= to_unsigned(1, C_CW);
        if armed = '0' then
          armed <= '1';                 -- first edge only starts the stopwatch
        elsif cnt < MIN_CNT then
          good <= (others => '0');      -- too fast
          ok_r <= '0';
        elsif good >= QUAL_LEN - 1 then
          ok_r <= '1';
        else
          good <= good + 1;
        end if;
      elsif cnt > MAX_CNT then
        armed <= '0';                   -- too slow / dead
        good  <= (others => '0');
        ok_r  <= '0';
      else
        cnt <= cnt + 1;
      end if;
    end if;
  end process;

  ok <= ok_r;

end architecture rtl;
