# TLA+ model of the execution gap at a controller

`ExecGap.tla` models one RESUME intent validated and gated against a lagging replica of the controller state,
released, and executed by the controller scan as an unconditional command, a controller-local interlock or a
version-conditional command. The operator writes the line state up to `MaxToggles` times at any instant.
Switches break the assumptions of the paper: `Bypass` (C1/C2), `SplitRepl` (C3: the version reaches the replica one
step before its state), `VMod` (C4), `SplitScan` (C5); `Sampled` lets the replica skip intermediate updates, as a
polling bridge does, without breaking C3; and
`GripperWrites` adds a second owner (the gripper controller) whose state the gate reads on a replica.
The ground truth of a history violation is a counter of controller writes, not a version.

    ./run_tlc.sh        # on a host with Docker: TLC in eclipse-temurin:21-jre, writes results.csv and out/

`results.csv` is the input of `experiments/make_rev2_tables.py` (Table A.x of the paper). `tla2tools.jar` is
downloaded by the script (its SHA-256 is recorded in `tla2tools.sha256`); counterexample traces are written to `out/` (not versioned; rerun the script).
