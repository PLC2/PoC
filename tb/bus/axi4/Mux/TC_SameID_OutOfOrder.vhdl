-- =============================================================================
-- Authors:
--	Stefan Unrein (PLC2 Design GmbH)
--
-- Test case:   Same-ID ordering with an out-of-order subordinate
--
-- Description:
-- -------------------------------------
-- AXI requires that responses with the same ID return to a manager in order,
-- responses with different IDs may return in any order. The subordinate
-- collects requests for a short window and answers them in a legal AXI
-- reordering: different IDs in reverse order of arrival, equal IDs in arrival
-- order.
--
-- Phase 1 - same ID:
--   Every manager uses one fixed ID (ports 0/3 and 1/4 share an ID value) and
--   issues back-to-back writes and reads. All responses of a manager must
--   return in order.
-- Phase 2 - different IDs:
--   Every manager cycles through IDS_PER_MANAGER IDs in runs of SAME_ID_RUN
--   requests (0, 0, 1, 1, 2, 2, ...), so the subordinate sees same-ID and
--   different-ID requests of a manager within one window. Responses of
--   different IDs return out of order, responses of the same ID in order.
--
-- Checks:
--  * Phase 1 in the managers:
--    * reads:  ReadCheckData, data = address, so swapped responses are detected
--    * writes: the subordinate returns a BResp derived from the address, the
--              manager expects this BResp per write, so swapped B responses
--              are detected
--  * Phase 2: the managers check in FIFO order only, so they expect BResp OKAY
--    and read the data without check.
--  * Bus monitor (both phases), per manager port with tag = ID:
--    * reads:  RData = address of the oldest outstanding read with this RID
--    * writes: the B response is matched to its write on the subordinate side
--              (subordinate keeps same-ID order), this write must be the
--              oldest outstanding write with this BID on the manager port
--    * responses reach managers out of order across IDs (phase 2)
--    * all requests got a response
--  * write data arrives in AW order
--
-- The original axi4_Mux gave every transaction a new output ID, so the
-- subordinate could legally swap two transactions with the same input ID.
--
-- License:
-- =============================================================================
-- Copyright 2026 The PoC-Library Authors
--
-- Licensed under the Apache License, Version 2.0 (the "License");
-- you may not use this file except in compliance with the License.
-- You may obtain a copy of the License at
--
--        http://www.apache.org/licenses/LICENSE-2.0
--
-- Unless required by applicable law or agreed to in writing, software
-- distributed under the License is distributed on an "AS IS" BASIS,
-- WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
-- See the License for the specific language governing permissions and
-- limitations under the License.
-- =============================================================================

library IEEE;
use     IEEE.std_logic_1164.all;
use     IEEE.numeric_std.all;

library PoC;
use     PoC.axi4_Full.all;

library OSVVM;
context OSVVM.OsvvmContext;
use     OSVVM.ScoreboardPkg_slv.all;

library OSVVM_AXI4;
context OSVVM_AXI4.Axi4Context;

architecture SameID_OutOfOrder of TestControl is
	function TestNameOf(PerID : positive) return string is
	begin
		if PerID = 1 then
			return "TC_SameID_OutOfOrder";
		end if;
		return "TC_SameID_OutOfOrder_PerID" & to_string(PerID);
	end function;

	constant TestName        : string   := TestNameOf(NUM_OUTSTANDING_PER_ID);
	constant PORTS           : positive := AXI4_Manager_Transaction'length;
	constant TRANSFERS       : positive := 16;                 -- per manager, direction and phase
	constant TOTAL           : positive := PORTS * TRANSFERS;  -- per direction and phase
	constant PHASES          : positive := 2;
	constant IDS_PER_MANAGER : positive := 4;                  -- phase 2
	constant SAME_ID_RUN     : positive := 2;                  -- phase 2: consecutive requests per ID

	-- Address: 4096 * Manager + 2048 * (Phase - 1) + 16 * Index
	constant PHASE2_BIT : natural := 11;

	signal TestDone : integer_barrier := 1;

	-- bus monitor
	alias In_M2S  is <<signal ^.In_M2S  : T_AXI4_Bus_M2S_VECTOR>>;
	alias In_S2M  is <<signal ^.In_S2M  : T_AXI4_Bus_S2M_VECTOR>>;
	alias Out_M2S is <<signal ^.Out_M2S : T_AXI4_Bus_M2S>>;
	alias Out_S2M is <<signal ^.Out_S2M : T_AXI4_Bus_S2M>>;

	signal ReadOrderSB   : ScoreboardIdArrayType(0 to PORTS - 1);  -- per manager port, tag = ARID
	signal WriteOrderSB  : ScoreboardIdArrayType(0 to PORTS - 1);  -- per manager port, tag = AWID
	signal OutWriteSB    : ScoreboardIDType;                         -- subordinate side, tag = output AWID
	signal ReadReorders  : natural := 0;  -- reads answered before an older read of the same manager
	signal WriteReorders : natural := 0;  -- writes answered before an older write of the same manager

	-- BResp per write, derived from the address: OKAY, SLVERR, DECERR (phase 1), OKAY (phase 2)
	function RespCode(Address : std_logic_vector) return natural is
		constant CODES : integer_vector(0 to 2) := (0, 2, 3);
	begin
		if Address(PHASE2_BIT) = '1' then
			return 0;
		end if;
		return CODES((to_integer(unsigned(Address)) / 16) mod 3);
	end function;

	function ManagerAddress(Manager : natural; Phase : positive; Index : natural) return std_logic_vector is
	begin
		return std_logic_vector(to_unsigned(4096 * Manager + 2048 * (Phase - 1) + 16 * Index, AXI_ADDR_WIDTH));
	end function;

	-- request number within a manager: {phase, index}
	function SeqOf(Address : std_logic_vector) return natural is
	begin
		return (to_integer(unsigned(Address)) mod 4096) / 16;
	end function;

	function Tag(ID : std_logic_vector) return string is
	begin
		return to_string(to_integer(unsigned(ID)));
	end function;

begin

	------------------------------------------------------------
	-- ControlProc
	------------------------------------------------------------
	ControlProc : process
		constant TIMEOUT : time := 2 ms;
	begin
		SetTestName(TestName);
		TranscriptOpen;
		SetTranscriptMirror(TRUE);
		SetLogEnable(PASSED, FALSE);
		SetLogEnable(INFO, FALSE);

		wait until Reset = '0';
		ClearAlerts;

		WaitForBarrier(TestDone, TIMEOUT);
		AlertIf(now >= TIMEOUT, "Test finished due to timeout");

		Log("Responses reaching a manager out of order: reads " & to_string(ReadReorders) &
		    ", writes " & to_string(WriteReorders), ALWAYS);
		AffirmIf(ReadReorders  > 0, "Read responses of different IDs reached a manager out of order");
		AffirmIf(WriteReorders > 0, "Write responses of different IDs reached a manager out of order");
		for p in 0 to PORTS - 1 loop
			AffirmIf(IsEmpty(ReadOrderSB(p)),  "Manager " & to_string(p) & ": all reads answered");
			AffirmIf(IsEmpty(WriteOrderSB(p)), "Manager " & to_string(p) & ": all writes answered");
		end loop;
		AffirmIf(IsEmpty(OutWriteSB), "Subordinate: all writes answered");
		AlertIf(GetAffirmCount < 5 * TOTAL, "Test is not Self-Checking");

		wait for 1 us;
		EndOfTestReports(ReportAll => TRUE, Timeout => now >= TIMEOUT);
		TranscriptClose;
		std.env.stop;
		wait;
	end process;

	------------------------------------------------------------
	-- Managers
	--  phase 1: one fixed ID per manager, back-to-back requests
	--  phase 2: IDS_PER_MANAGER IDs per manager, in runs of SAME_ID_RUN
	------------------------------------------------------------
	Manager_gen : for i in 0 to PORTS - 1 generate
	begin
		ManagerProc : process
			constant ID : natural := i mod 3;
			variable Data : std_logic_vector(AXI_DATA_WIDTH - 1 downto 0);
		begin
			wait until Reset = '0';
			SetModelOptions(AXI4_Manager_Transaction(i), WRITE_RESPONSE_VALID_TIME_OUT, 20000);
			SetModelOptions(AXI4_Manager_Transaction(i), READ_DATA_VALID_TIME_OUT,      20000);
			SetModelOptions(AXI4_Manager_Transaction(i), WRITE_ADDRESS_READY_TIME_OUT,  20000);
			SetModelOptions(AXI4_Manager_Transaction(i), WRITE_DATA_READY_TIME_OUT,     20000);
			SetModelOptions(AXI4_Manager_Transaction(i), READ_ADDRESS_READY_TIME_OUT,   20000);
			WaitForClock(AXI4_Manager_Transaction(i), 2);

			-- Phase 1: same ID, responses in order
			SetAxi4Options(AXI4_Manager_Transaction(i), AWID, ID);
			SetAxi4Options(AXI4_Manager_Transaction(i), ARID, ID);
			for j in 0 to TRANSFERS - 1 loop
				SetAxi4Options(AXI4_Manager_Transaction(i), BRESP, RespCode(ManagerAddress(i, 1, j)));  -- expected BResp
				WriteAsync(AXI4_Manager_Transaction(i), ManagerAddress(i, 1, j), ManagerAddress(i, 1, j));
			end loop;
			for j in 0 to TRANSFERS - 1 loop
				ReadAddressAsync(AXI4_Manager_Transaction(i), ManagerAddress(i, 1, j));
			end loop;
			for j in 0 to TRANSFERS - 1 loop
				ReadCheckData(AXI4_Manager_Transaction(i), ManagerAddress(i, 1, j));
			end loop;
			WaitForTransaction(AXI4_Manager_Transaction(i));

			-- Phase 2: different IDs, responses out of order across IDs (checked by the bus monitor)
			SetAxi4Options(AXI4_Manager_Transaction(i), BRESP, 0);
			for j in 0 to TRANSFERS - 1 loop
				SetAxi4Options(AXI4_Manager_Transaction(i), AWID, (j / SAME_ID_RUN) mod IDS_PER_MANAGER);
				WriteAsync(AXI4_Manager_Transaction(i), ManagerAddress(i, 2, j), ManagerAddress(i, 2, j));
			end loop;
			for j in 0 to TRANSFERS - 1 loop
				SetAxi4Options(AXI4_Manager_Transaction(i), ARID, (j / SAME_ID_RUN) mod IDS_PER_MANAGER);
				ReadAddressAsync(AXI4_Manager_Transaction(i), ManagerAddress(i, 2, j));
			end loop;
			for j in 0 to TRANSFERS - 1 loop
				ReadData(AXI4_Manager_Transaction(i), Data);
			end loop;
			WaitForTransaction(AXI4_Manager_Transaction(i));

			WaitForBarrier(TestDone);
			wait;
		end process;
	end generate;

	------------------------------------------------------------
	-- Subordinate: answers in a legal AXI reordering
	------------------------------------------------------------
	ResponderProc : process
		constant WINDOW      : positive := 24;  -- cycles to collect requests
		constant MAX_COLLECT : positive := 64;

		type T_Addr_Vector is array (natural range <>) of std_logic_vector(AXI_ADDR_WIDTH - 1 downto 0);

		variable RAddr, WAddr       : T_Addr_Vector(0 to MAX_COLLECT - 1);
		variable ReadIds, WriteIds  : integer_vector(0 to MAX_COLLECT - 1);
		variable Order              : integer_vector(0 to MAX_COLLECT - 1);
		variable nR, nW             : natural;
		variable Address            : std_logic_vector(AXI_ADDR_WIDTH - 1 downto 0);
		variable Data               : std_logic_vector(AXI_DATA_WIDTH - 1 downto 0);
		variable Available          : boolean;
		variable IdValue            : integer;
		variable ReadsDone          : natural := 0;
		variable WritesDone         : natural := 0;
		variable Reordered          : natural := 0;

		-- different IDs: reverse order of first arrival; equal IDs: arrival order
		procedure BuildOrder(Ids : integer_vector; n : natural; variable Ord : out integer_vector) is
			variable First : integer_vector(0 to MAX_COLLECT - 1);
			variable nF    : natural := 0;
			variable Pos   : natural := 0;
			variable Seen  : boolean;
		begin
			for k in 0 to n - 1 loop
				Seen := false;
				for f in 0 to nF - 1 loop
					if First(f) = Ids(k) then
						Seen := true;
					end if;
				end loop;
				if not Seen then
					First(nF) := Ids(k);
					nF        := nF + 1;
				end if;
			end loop;
			for f in nF - 1 downto 0 loop
				for k in 0 to n - 1 loop
					if Ids(k) = First(f) then
						Ord(Pos) := k;
						Pos      := Pos + 1;
					end if;
				end loop;
			end loop;
		end procedure;
	begin
		wait until Reset = '0';
		WaitForClock(AXI4_Subordinate_Transaction, 2);

		while (ReadsDone < PHASES * TOTAL) or (WritesDone < PHASES * TOTAL) loop
			nR := 0;
			nW := 0;
			for c in 1 to WINDOW loop
				TryGetWriteAddress(AXI4_Subordinate_Transaction, Address, Available);
				if Available then
					GetAxi4Options(AXI4_Subordinate_Transaction, AWID, IdValue);
					WAddr(nW)    := Address;
					WriteIds(nW) := IdValue;
					nW           := nW + 1;
				end if;
				TryGetReadAddress(AXI4_Subordinate_Transaction, Address, Available);
				if Available then
					GetAxi4Options(AXI4_Subordinate_Transaction, ARID, IdValue);
					RAddr(nR)   := Address;
					ReadIds(nR) := IdValue;
					nR          := nR + 1;
				end if;
				WaitForClock(AXI4_Subordinate_Transaction, 1);
			end loop;

			BuildOrder(ReadIds, nR, Order);
			for k in 0 to nR - 1 loop
				if Order(k) /= k then
					Reordered := Reordered + 1;
				end if;
				SetAxi4Options(AXI4_Subordinate_Transaction, RID, ReadIds(Order(k)));
				SendReadDataAsync(AXI4_Subordinate_Transaction, RAddr(Order(k)));
			end loop;
			ReadsDone := ReadsDone + nR;

			BuildOrder(WriteIds, nW, Order);
			for k in 0 to nW - 1 loop
				if Order(k) /= k then
					Reordered := Reordered + 1;
				end if;
				SetAxi4Options(AXI4_Subordinate_Transaction, BID,   WriteIds(Order(k)));
				SetAxi4Options(AXI4_Subordinate_Transaction, BRESP, RespCode(WAddr(Order(k))));
				GetWriteData(AXI4_Subordinate_Transaction, Data);   -- write data in AW order
				AffirmIfEqual(Data, WAddr(k), "Write data in AW order");
			end loop;
			WritesDone := WritesDone + nW;
		end loop;

		Log("Responses sent out of arrival order: " & to_string(Reordered), ALWAYS);
		AffirmIf(Reordered > 0, "Subordinate reordered responses");

		WaitForClock(AXI4_Subordinate_Transaction, 100);
		WaitForBarrier(TestDone);
		wait;
	end process;

	------------------------------------------------------------
	-- Bus monitor: AXI ordering per manager port and ID
	------------------------------------------------------------
	MonitorProc : process
		type T_Pending is array (0 to PORTS - 1) of boolean_vector(0 to 4096 / 16 - 1);

		variable ReadPending  : T_Pending := (others => (others => false));  -- outstanding requests by SeqOf
		variable WritePending : T_Pending := (others => (others => false));
		variable Address      : std_logic_vector(AXI_ADDR_WIDTH - 1 downto 0);
		variable Hits         : natural;

		-- response for Seq while an older request of the same manager is outstanding
		impure function Overtakes(Pending : boolean_vector; Seq : natural) return boolean is
		begin
			for s in 0 to Seq - 1 loop
				if Pending(s) then
					return true;
				end if;
			end loop;
			return false;
		end function;
	begin
		ReadOrderSB  <= NewID("Read order",  X => (0, PORTS - 1));
		WriteOrderSB <= NewID("Write order", X => (0, PORTS - 1));
		OutWriteSB   <= NewID("Subordinate write order");
		wait until Reset = '0';

		loop
			wait until rising_edge(Clock);

			for p in 0 to PORTS - 1 loop
				-- requests
				if (In_M2S(p).AWValid and In_S2M(p).AWReady) = '1' then
					Push(WriteOrderSB(p), Tag(In_M2S(p).AWID), In_M2S(p).AWAddr);
					WritePending(p)(SeqOf(In_M2S(p).AWAddr)) := true;
				end if;
				if (In_M2S(p).ARValid and In_S2M(p).ARReady) = '1' then
					Push(ReadOrderSB(p), Tag(In_M2S(p).ARID), In_M2S(p).ARAddr);
					ReadPending(p)(SeqOf(In_M2S(p).ARAddr)) := true;
				end if;

				-- read responses: RData = address
				if (In_S2M(p).RValid and In_M2S(p).RReady) = '1' then
					Check(ReadOrderSB(p), Tag(In_S2M(p).RID), In_S2M(p).RData);
					if Overtakes(ReadPending(p), SeqOf(In_S2M(p).RData)) then
						ReadReorders <= ReadReorders + 1;
					end if;
					ReadPending(p)(SeqOf(In_S2M(p).RData)) := false;
				end if;
			end loop;

			-- write responses: the subordinate keeps same-ID order on the output ID,
			-- this identifies the write of a B response
			if (Out_M2S.AWValid and Out_S2M.AWReady) = '1' then
				Push(OutWriteSB, Tag(Out_M2S.AWID), Out_M2S.AWAddr);
			end if;

			if (Out_S2M.BValid and Out_M2S.BReady) = '1' then
				Address := Pop(OutWriteSB, Tag(Out_S2M.BID));
				Hits    := 0;
				for p in 0 to PORTS - 1 loop
					if (In_S2M(p).BValid and In_M2S(p).BReady) = '1' then
						Hits := Hits + 1;
						Check(WriteOrderSB(p), Tag(In_S2M(p).BID), Address);
						if Overtakes(WritePending(p), SeqOf(Address)) then
							WriteReorders <= WriteReorders + 1;
						end if;
						WritePending(p)(SeqOf(Address)) := false;
					end if;
				end loop;
				AffirmIfEqual(Hits, 1, "B response forwarded to one manager");
			else
				for p in 0 to PORTS - 1 loop
					AlertIf((In_S2M(p).BValid and In_M2S(p).BReady) = '1',
					        "Manager " & to_string(p) & ": B response without subordinate response");
				end loop;
			end if;
		end loop;
	end process;

end architecture;

configuration TC_SameID_OutOfOrder of axi4_Mux_TestHarness is
	for Harness
		for TestControl_inst : TestControl
			use entity work.TestControl(SameID_OutOfOrder);
		end for;
	end for;
end configuration;
