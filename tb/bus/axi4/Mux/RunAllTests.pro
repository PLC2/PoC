# =============================================================================
# Authors:
#	Adrian Weiland, Jonas Schreiner
#
# License:
# =============================================================================
# Copyright 2025-2026 The PoC-Library Authors
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#		http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
# =============================================================================

TestSuite PoC.bus.axi4.Mux

library tb_axi4_Mux

analyze axi4_Mux_TestController.vhdl
analyze axi4_Mux_TestHarness.vhdl

# Test cases
RunTest TC_SimpleReadWrite.vhdl [generic TRANSACTIONS 1]
RunTest TC_SimpleReadWrite_multiID.vhdl
RunTest TC_SimpleReadWrite_multiID_randDelay.vhdl

# Same-ID ordering with an out-of-order subordinate
analyze TC_SameID_OutOfOrder.vhdl
TestName TC_SameID_OutOfOrder
simulate TC_SameID_OutOfOrder
TestName TC_SameID_OutOfOrder_PerID4
simulate TC_SameID_OutOfOrder [generic NUM_OUTSTANDING_PER_ID 4]

# Same-ID ordering with an out-of-order subordinate and random delays (long running)
analyze TC_SameID_OutOfOrder_randDelay.vhdl
TestName TC_SameID_OutOfOrder_randDelay
simulate TC_SameID_OutOfOrder_randDelay
TestName TC_SameID_OutOfOrder_randDelay_PerID4
simulate TC_SameID_OutOfOrder_randDelay [generic NUM_OUTSTANDING_PER_ID 4]
#
# Same-ID ordering with an out-of-order subordinate, random delays and write bursts of 16 beats
analyze TC_SameID_OutOfOrder_Burst.vhdl
TestName TC_SameID_OutOfOrder_Burst
simulate TC_SameID_OutOfOrder_Burst
TestName TC_SameID_OutOfOrder_Burst_PerID4
simulate TC_SameID_OutOfOrder_Burst [generic NUM_OUTSTANDING_PER_ID 4]
