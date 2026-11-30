-------------------------------------------------------------------------------
-- wtf555_supervisor - decides whether the 555 is allowed to be a 555 today
--
--   BOOT -> WAIT -> POST -> ARM -> RUN
--                    |              |
--                    +---> TRIP <---+        (any fault, from any state)
--                           |  ^
--                           v  |
--                           ACK ----> WAIT   (fault_ack held for ACK_LEN)
--
-- Tripping takes one clock. Getting out of TRIP needs: the watchdog clock
-- healthy again, a fresh rising edge on fault_ack, fault_ack held for ACK_LEN
-- clocks, and then the complete power-on self test all over again.
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.wtf555_pkg.all;

entity wtf555_supervisor is
  generic (
    BOOT_LEN      : positive := 64;
    ARM_LEN       : positive := 64;
    ACK_LEN       : positive := 1024;
    MISMATCH_TOL  : positive := 4;      -- clocks a lane may dissent before blame
    MAX_ON_CYCLES : natural  := 0       -- 0 = stuck-on guard disabled
  );
  port (
    clk        : in  std_logic;
    rst        : in  std_logic;
    -- health inputs
    wdgclk_ok  : in  std_logic;         -- our monitor says clk_wdg is in window
    wdg_perm   : in  std_logic;         -- watchdog domain says we are in window
    rail_err   : in  std_logic;         -- output rails not complementary
    fault_ack  : in  std_logic;
    -- voter observations
    voted_a    : in  std_logic;
    voted_b    : in  std_logic;
    mism_a     : in  std_logic_vector(2 downto 0);
    mism_b     : in  std_logic_vector(2 downto 0);
    -- control
    lane_rst   : out std_logic;
    inject     : out std_logic_vector(2 downto 0);
    out_en     : out std_logic;
    healthy    : out std_logic;         -- gates the heartbeat to the watchdog
    -- status
    ready      : out std_logic;
    tripped    : out std_logic;
    degraded   : out std_logic;
    lane_fault : out std_logic_vector(2 downto 0);
    fault      : out t_fault
  );
end entity wtf555_supervisor;

architecture rtl of wtf555_supervisor is

  constant C_TW : positive := clog2(maxi(maxi(BOOT_LEN, ARM_LEN), ACK_LEN) + 1);
  constant C_MW : positive := clog2(MISMATCH_TOL + 2);
  constant C_OW : positive := clog2(MAX_ON_CYCLES + 2);

  type t_mcnt is array (0 to 2) of unsigned(C_MW - 1 downto 0);

  signal state    : t_state := ST_BOOT;
  signal state_n  : t_state := not ST_BOOT;
  signal state_ok : std_logic;

  -- keep the tools from "optimising" the encoding or the redundant copy
  attribute fsm_encoding            : string;
  attribute fsm_encoding of state   : signal is "none";
  attribute fsm_encoding of state_n : signal is "none";
  attribute dont_touch              : string;
  attribute dont_touch of state     : signal is "true";
  attribute dont_touch of state_n   : signal is "true";

  signal timer    : unsigned(C_TW - 1 downto 0) := (others => '0');
  signal step     : natural range 0 to C_POST_STEPS - 1 := 0;
  signal sub      : unsigned(1 downto 0) := (others => '0');
  signal mcnt     : t_mcnt := (others => (others => '0'));
  signal on_cnt   : unsigned(C_OW - 1 downto 0) := (others => '0');
  signal lfault   : std_logic_vector(2 downto 0) := (others => '0');
  signal fault_r  : t_fault := (others => '0');
  signal ack_low  : std_logic := '0';   -- fault_ack was seen low while tripped
  signal clocks_ok : std_logic;

begin

  state_ok  <= '1' when is_legal(state) and state_n = not state else '0';
  clocks_ok <= wdgclk_ok and wdg_perm;

  healthy  <= state_ok;
  out_en   <= '1' when state = ST_RUN and state_ok = '1' else '0';
  ready    <= '1' when state = ST_RUN and state_ok = '1' else '0';
  tripped  <= '1' when state = ST_TRIP or state = ST_ACK or state_ok = '0' else '0';
  lane_rst <= '0' when state = ST_ARM or state = ST_RUN else '1';
  inject   <= post_vector(step).inject when state = ST_POST else "000";

  degraded   <= '1' when lfault /= "000" else '0';
  lane_fault <= lfault;
  fault      <= fault_r;

  p_fsm : process (clk)
    variable v_next   : t_state;
    variable v_trip   : t_fault;
    variable v_lfault : std_logic_vector(2 downto 0);
    variable v_exp    : t_post_vec;
  begin
    if rising_edge(clk) then
      if rst = '1' then
        state   <= ST_BOOT;
        state_n <= not ST_BOOT;
        timer   <= (others => '0');
        step    <= 0;
        sub     <= (others => '0');
        mcnt    <= (others => (others => '0'));
        on_cnt  <= (others => '0');
        lfault  <= (others => '0');
        fault_r <= (others => '0');
        ack_low <= '0';
      else
        v_next   := state;
        v_trip   := (others => '0');
        v_lfault := lfault;

        case state is

          when ST_BOOT =>
            if timer >= BOOT_LEN - 1 then
              timer  <= (others => '0');
              v_next := ST_WAIT;
            else
              timer <= timer + 1;
            end if;

          when ST_WAIT =>
            step   <= 0;
            sub    <= (others => '0');
            mcnt   <= (others => (others => '0'));
            on_cnt <= (others => '0');
            if clocks_ok = '1' then
              v_next := ST_POST;
            end if;

          when ST_POST =>
            -- Lanes are held in reset, so every lane outputs exactly what we
            -- inject. Lie through one lane, then through two, and insist that
            -- both voters reach the right verdict and blame the right lane.
            if sub = "11" then
              sub   <= (others => '0');
              v_exp := post_vector(step);
              if voted_a = v_exp.voted and voted_b = v_exp.voted
                 and mism_a = v_exp.mism and mism_b = v_exp.mism then
                if step = C_POST_STEPS - 1 then
                  timer  <= (others => '0');
                  v_next := ST_ARM;
                else
                  step <= step + 1;
                end if;
              else
                v_trip(F_POST) := '1';
              end if;
            else
              sub <= sub + 1;
            end if;

          when ST_ARM =>
            if timer >= ARM_LEN - 1 then
              timer  <= (others => '0');
              v_next := ST_RUN;
            else
              timer <= timer + 1;
            end if;

          when ST_RUN =>
            -- a lane that dissents for too long is written off for good
            for i in 0 to 2 loop
              if mism_a(i) = '1' or mism_b(i) = '1' then
                if mcnt(i) >= MISMATCH_TOL then
                  v_lfault(i) := '1';
                else
                  mcnt(i) <= mcnt(i) + 1;
                end if;
              else
                mcnt(i) <= (others => '0');
              end if;
            end loop;
            if ones3(v_lfault) >= 2 then
              v_trip(F_LANES) := '1';
            end if;

            if rail_err = '1' or voted_a /= voted_b then
              v_trip(F_RAIL) := '1';
            end if;

            if MAX_ON_CYCLES > 0 then
              if voted_a = '0' then
                on_cnt <= (others => '0');
              elsif on_cnt >= MAX_ON_CYCLES then
                v_trip(F_STUCK) := '1';
              else
                on_cnt <= on_cnt + 1;
              end if;
            end if;

          when ST_TRIP =>
            timer <= (others => '0');
            if fault_ack = '0' then
              ack_low <= '1';           -- a stuck-high ack button unlocks nothing
            elsif ack_low = '1' and clocks_ok = '1' then
              v_next := ST_ACK;
            end if;

          when ST_ACK =>
            if fault_ack = '0' or clocks_ok = '0' then
              v_next := ST_TRIP;
            elsif timer >= ACK_LEN - 1 then
              timer    <= (others => '0');
              fault_r  <= (others => '0');
              v_lfault := (others => '0');
              ack_low  <= '0';
              v_next   := ST_WAIT;
            else
              timer <= timer + 1;
            end if;

          when others =>
            v_trip(F_FSM) := '1';

        end case;

        -- supervision that applies whenever we are (heading) live
        if state = ST_POST or state = ST_ARM or state = ST_RUN then
          if wdgclk_ok = '0' then v_trip(F_WDGCLK)  := '1'; end if;
          if wdg_perm  = '0' then v_trip(F_WDGKILL) := '1'; end if;
        end if;
        if state_ok = '0' then
          v_trip(F_FSM) := '1';
        end if;

        if v_trip /= (v_trip'range => '0') then
          fault_r <= fault_r or v_trip;
          ack_low <= '0';
          v_next  := ST_TRIP;
        end if;

        lfault  <= v_lfault;
        state   <= v_next;
        state_n <= not v_next;
      end if;
    end if;
  end process p_fsm;

end architecture rtl;
