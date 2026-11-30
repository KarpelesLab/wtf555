-------------------------------------------------------------------------------
-- wtf555_prims - small building blocks: synchroniser, reset synchroniser,
--                asymmetric glitch filter, TMR voter
-------------------------------------------------------------------------------

-------------------------------------------------------------------------------
-- N-flop synchroniser
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;

entity wtf555_sync is
  generic (
    STAGES : positive range 2 to 8 := 2;
    INIT   : std_logic := '0'
  );
  port (
    clk : in  std_logic;
    d   : in  std_logic;
    q   : out std_logic
  );
end entity wtf555_sync;

architecture rtl of wtf555_sync is
  signal ff : std_logic_vector(STAGES - 1 downto 0) := (others => INIT);
  attribute async_reg       : string;
  attribute async_reg of ff : signal is "true";
  attribute shreg_extract       : string;
  attribute shreg_extract of ff : signal is "no";
begin
  process (clk)
  begin
    if rising_edge(clk) then
      ff <= ff(STAGES - 2 downto 0) & d;
    end if;
  end process;
  q <= ff(STAGES - 1);
end architecture rtl;

-------------------------------------------------------------------------------
-- Reset synchroniser: asynchronous assert, synchronous release
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;

entity wtf555_rstsync is
  generic (
    STAGES : positive := 3
  );
  port (
    clk    : in  std_logic;
    arst_n : in  std_logic;
    rst    : out std_logic              -- active high, synchronous to clk
  );
end entity wtf555_rstsync;

architecture rtl of wtf555_rstsync is
  signal ff : std_logic_vector(STAGES - 1 downto 0) := (others => '1');
  attribute async_reg       : string;
  attribute async_reg of ff : signal is "true";
begin
  process (clk, arst_n)
  begin
    if arst_n = '0' then
      ff <= (others => '1');
    elsif rising_edge(clk) then
      ff <= ff(STAGES - 2 downto 0) & '0';
    end if;
  end process;
  rst <= ff(STAGES - 1);
end architecture rtl;

-------------------------------------------------------------------------------
-- Asymmetric glitch filter.
-- The output only rises after SET_LEN consecutive high samples and only falls
-- after CLR_LEN consecutive low samples. Choosing SET_LEN /= CLR_LEN is what
-- gives the WTF555 its "locks in faster than it turns off" behaviour.
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.wtf555_pkg.all;

entity wtf555_afilter is
  generic (
    SET_LEN : positive := 2;
    CLR_LEN : positive := 2
  );
  port (
    clk : in  std_logic;
    rst : in  std_logic;
    d   : in  std_logic;
    q   : out std_logic
  );
end entity wtf555_afilter;

architecture rtl of wtf555_afilter is
  constant C_W : positive := maxi(1, clog2(maxi(SET_LEN, CLR_LEN) + 1));
  signal cnt : unsigned(C_W - 1 downto 0) := (others => '0');
  signal q_r : std_logic := '0';
begin
  process (clk)
    variable v_len : natural;
  begin
    if rising_edge(clk) then
      if rst = '1' then
        cnt <= (others => '0');
        q_r <= '0';
      elsif d /= q_r then
        if d = '1' then v_len := SET_LEN; else v_len := CLR_LEN; end if;
        if cnt >= v_len - 1 then
          q_r <= d;
          cnt <= (others => '0');
        else
          cnt <= cnt + 1;
        end if;
      else
        cnt <= (others => '0');
      end if;
    end if;
  end process;
  q <= q_r;
end architecture rtl;

-------------------------------------------------------------------------------
-- 2-out-of-3 voter with per-lane dissent flags
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use work.wtf555_pkg.all;

entity wtf555_voter is
  port (
    lanes : in  std_logic_vector(2 downto 0);
    voted : out std_logic;
    mism  : out std_logic_vector(2 downto 0)
  );
end entity wtf555_voter;

architecture rtl of wtf555_voter is
  signal v : std_logic;
begin
  v     <= maj3(lanes);
  voted <= v;
  mism  <= lanes xor (v & v & v);
end architecture rtl;
