-- =============================================================================
-- Authors:
--
-- Test case:   Same-ID ordering with an out-of-order subordinate
--
-- Description:
-- -------------------------------------
-- AXI requires that responses with the same ID return to a manager in order.
-- Every manager uses one fixed ID (ports 0/3 and 1/4 share an ID value) and
-- issues back-to-back writes and reads. The subordinate collects requests for
-- a short window and answers them in a legal AXI reordering: different IDs in
-- reverse order of arrival, equal IDs in arrival order.
--
-- Checks:
--  * reads:  ReadCheckData, data = address, so swapped responses are detected
--  * writes: the subordinate returns a BResp derived from the address, the
--            manager expects this BResp per write, so swapped B responses are
--            detected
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

library OSVVM;
context OSVVM.OsvvmContext;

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

	constant TestName     : string   := TestNameOf(NUM_OUTSTANDING_PER_ID);
	constant PORTS        : positive := AXI4_Manager_Transaction'length;
	constant TRANSFERS    : positive := 16;                 -- per manager and direction
	constant TOTAL        : positive := PORTS * TRANSFERS;

	signal TestDone : integer_barrier := 1;

	-- BResp per write, derived from the address: OKAY, SLVERR, DECERR
	function RespCode(Address : std_logic_vector) return natural is
		constant CODES : integer_vector(0 to 2) := (0, 2, 3);
	begin
		return CODES((to_integer(unsigned(Address)) / 16) mod 3);
	end function;

	function ManagerAddress(Manager : natural; Index : natural) return std_logic_vector is
	begin
		return std_logic_vector(to_unsigned(4096 * Manager + 16 * Index, AXI_ADDR_WIDTH));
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
		AlertIf(GetAffirmCount < 3 * TOTAL, "Test is not Self-Checking");

		wait for 1 us;
		EndOfTestReports(ReportAll => TRUE, Timeout => now >= TIMEOUT);
		TranscriptClose;
		std.env.stop;
		wait;
	end process;

	------------------------------------------------------------
	-- Managers: one fixed ID per manager, back-to-back requests
	------------------------------------------------------------
	Manager_gen : for i in 0 to PORTS - 1 generate
	begin
		ManagerProc : process
			constant ID : natural := i mod 3;
		begin
			wait until Reset = '0';
			SetModelOptions(AXI4_Manager_Transaction(i), WRITE_RESPONSE_VALID_TIME_OUT, 20000);
			SetModelOptions(AXI4_Manager_Transaction(i), READ_DATA_VALID_TIME_OUT,      20000);
			SetModelOptions(AXI4_Manager_Transaction(i), WRITE_ADDRESS_READY_TIME_OUT,  20000);
			SetModelOptions(AXI4_Manager_Transaction(i), WRITE_DATA_READY_TIME_OUT,     20000);
			SetModelOptions(AXI4_Manager_Transaction(i), READ_ADDRESS_READY_TIME_OUT,   20000);
			SetAxi4Options(AXI4_Manager_Transaction(i), AWID, ID);
			SetAxi4Options(AXI4_Manager_Transaction(i), ARID, ID);
			WaitForClock(AXI4_Manager_Transaction(i), 2);

			for j in 0 to TRANSFERS - 1 loop
				SetAxi4Options(AXI4_Manager_Transaction(i), BRESP, RespCode(ManagerAddress(i, j)));  -- expected BResp
				WriteAsync(AXI4_Manager_Transaction(i), ManagerAddress(i, j), ManagerAddress(i, j));
			end loop;
			for j in 0 to TRANSFERS - 1 loop
				ReadAddressAsync(AXI4_Manager_Transaction(i), ManagerAddress(i, j));
			end loop;
			for j in 0 to TRANSFERS - 1 loop
				ReadCheckData(AXI4_Manager_Transaction(i), ManagerAddress(i, j));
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

		variable RAddr, WAddr : T_Addr_Vector(0 to MAX_COLLECT - 1);
		variable ReadIds, WriteIds     : integer_vector(0 to MAX_COLLECT - 1);
		variable Order        : integer_vector(0 to MAX_COLLECT - 1);
		variable nR, nW       : natural;
		variable Address      : std_logic_vector(AXI_ADDR_WIDTH - 1 downto 0);
		variable Data         : std_logic_vector(AXI_DATA_WIDTH - 1 downto 0);
		variable Available    : boolean;
		variable IdValue      : integer;
		variable ReadsDone    : natural := 0;
		variable WritesDone   : natural := 0;
		variable Reordered    : natural := 0;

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

		while (ReadsDone < TOTAL) or (WritesDone < TOTAL) loop
			nR := 0;
			nW := 0;
			for c in 1 to WINDOW loop
				TryGetWriteAddress(AXI4_Subordinate_Transaction, Address, Available);
				if Available then
					GetAxi4Options(AXI4_Subordinate_Transaction, AWID, IdValue);
					WAddr(nW) := Address;
					WriteIds(nW)   := IdValue;
					nW        := nW + 1;
				end if;
				TryGetReadAddress(AXI4_Subordinate_Transaction, Address, Available);
				if Available then
					GetAxi4Options(AXI4_Subordinate_Transaction, ARID, IdValue);
					RAddr(nR) := Address;
					ReadIds(nR)   := IdValue;
					nR        := nR + 1;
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

end architecture;

configuration TC_SameID_OutOfOrder of axi4_Mux_TestHarness is
	for Harness
		for TestControl_inst : TestControl
			use entity work.TestControl(SameID_OutOfOrder);
		end for;
	end for;
end configuration;
