---------------------------- MODULE ExecGap ----------------------------
(***************************************************************************)
(* The execution gap of LD1 (XAIR) at a controller that owns the line      *)
(* state.  One RESUME intent is validated and gated against a replica of   *)
(* the controller state in the context store, released, and executed by    *)
(* the controller scan as an unconditional command, a controller-local     *)
(* interlock, or a version-conditional command (VCC).  The operator pauses *)
(* and resumes the line at any time; the replica lags the controller       *)
(* through a FIFO of state updates of arbitrary delay.                     *)
(*                                                                         *)
(* Assumption switches (TRUE = the assumption is violated):                *)
(*   Bypass    a writer changes the line state without advancing the       *)
(*             version (violates C1/C2)                                    *)
(*   VMod      versions are counted modulo VMod (VMod small violates C4)   *)
(*   SplitScan the scan checks in one step and acts in a later one         *)
(*             (violates C5)                                               *)
(*   SplitRepl the replica receives a version before the state it belongs  *)
(*             to (violates C3)                                            *)
(*   Sampled   the replica may skip intermediate updates, as a bridge that *)
(*             polls the controller does (within C3)                       *)
(***************************************************************************)
EXTENDS Naturals, Sequences

CONSTANTS CmdMode,      \* "plain", "interlock" or "vcc"
          GateMode,     \* "predicate" (predicate-only gate) or "version" (read-set version gate)
          MaxToggles,   \* bound on operator writes (finite model)
          Bypass, VMod, SplitScan, SplitRepl, Sampled,
          GripperWrites \* bound on writes of a second owner (the gripper controller); 0 = one owner

VARIABLES ctrl, cver,      \* controller-owned line state and its version
          store, sver,     \* replica in the context store
          q,               \* replication FIFO controller -> store
          pc, obs, wit,    \* intent: lifecycle, version observed at validation, version carried by the command
          checked,         \* SplitScan: the check outcome of the scan, before the action
          eff,             \* effect record: [done |-> BOOLEAN, st, ver, idx]
          toggles,         \* number of controller writes so far (also the index of the last write)
          sidx, widx,      \* index of the write the replica holds; index observed by the gate (ground truth)
          grip, sgrip, gq, gw, \* gripper state at its own controller, its replica, replication FIFO, writes so far
          ps               \* SplitRepl: state still to be applied to the replica after its version ("" = none)

vars == <<ctrl, cver, store, sver, q, pc, obs, wit, checked, eff, toggles, sidx, widx, grip, sgrip, gq, gw, ps>>
gvars == <<grip, sgrip, gq, gw>>

Flip(s) == IF s = "RUN" THEN "PAUSED" ELSE "RUN"

Init == /\ ctrl = "RUN" /\ cver = 0 /\ store = "RUN" /\ sver = 0 /\ q = <<>>
        /\ pc = "idle" /\ obs = 0 /\ wit = 0 /\ checked = FALSE
        /\ eff = [done |-> FALSE, st |-> "RUN", ver |-> 0, idx |-> 0, gr |-> "OPEN"] /\ toggles = 0
        /\ sidx = 0 /\ widx = 0
        /\ grip = "OPEN" /\ sgrip = "OPEN" /\ gq = <<>> /\ gw = 0 /\ ps = ""

\* operator write applied by the controller: the version advances (C1, C2)
Toggle == /\ toggles < MaxToggles
          /\ ctrl' = Flip(ctrl) /\ cver' = (cver + 1) % VMod
          /\ q' = Append(q, <<ctrl', cver', toggles + 1>>) /\ toggles' = toggles + 1
          /\ UNCHANGED <<store, sver, pc, obs, wit, checked, eff, sidx, widx>> /\ UNCHANGED gvars /\ ps' = ps

\* a writer that bypasses the controller's versioning (C1 violated)
BypassWrite == /\ Bypass /\ toggles < MaxToggles
               /\ ctrl' = Flip(ctrl) /\ q' = Append(q, <<ctrl', cver, toggles + 1>>) /\ toggles' = toggles + 1
               /\ UNCHANGED <<cver, store, sver, pc, obs, wit, checked, eff, sidx, widx>> /\ UNCHANGED gvars /\ ps' = ps

\* replication: state and version travel together (C3)
Replicate == /\ q /= <<>> /\ ~SplitRepl
             /\ store' = Head(q)[1] /\ sver' = Head(q)[2] /\ sidx' = Head(q)[3] /\ q' = Tail(q)
             /\ UNCHANGED <<ctrl, cver, pc, obs, wit, checked, eff, toggles, widx>> /\ UNCHANGED gvars /\ ps' = ps

\* C3 violated: the version reaches the replica one step before the state it belongs to
ReplVersion == /\ q /= <<>> /\ SplitRepl /\ ps = ""
               /\ sver' = Head(q)[2] /\ sidx' = Head(q)[3] /\ ps' = Head(q)[1] /\ q' = Tail(q)
               /\ UNCHANGED <<ctrl, cver, store, pc, obs, wit, checked, eff, toggles, widx>> /\ UNCHANGED gvars
ReplState == /\ ps /= "" /\ store' = ps /\ ps' = ""
             /\ UNCHANGED <<ctrl, cver, sver, q, pc, obs, wit, checked, eff, toggles, sidx, widx>> /\ UNCHANGED gvars

\* a polling bridge: an intermediate update is never seen by the replica (state and version still together)
Skip == /\ Sampled /\ Len(q) >= 2 /\ q' = Tail(q)
        /\ UNCHANGED <<ctrl, cver, store, sver, pc, obs, wit, checked, eff, toggles, sidx, widx>> /\ UNCHANGED gvars /\ ps' = ps

Validate == /\ pc = "idle"
            /\ IF store = "RUN" THEN pc' = "validated" /\ obs' = sver ELSE pc' = "withheld" /\ obs' = obs
            /\ UNCHANGED <<ctrl, cver, store, sver, q, wit, checked, eff, toggles, sidx, widx>> /\ UNCHANGED gvars /\ ps' = ps

\* the last check on the replica (optimistic gate); the VCC carries the version read here
Gate == /\ pc = "validated"
        /\ LET ok == store = "RUN" /\ sgrip = "OPEN" /\ (GateMode = "version" => sver = obs)
           IN IF ok THEN pc' = "released" /\ wit' = sver /\ widx' = sidx ELSE pc' = "withheld" /\ wit' = wit /\ widx' = widx
        /\ UNCHANGED <<ctrl, cver, store, sver, q, obs, checked, eff, toggles, sidx>> /\ UNCHANGED gvars /\ ps' = ps

Admit(s, v) == CASE CmdMode = "plain"     -> TRUE
                 [] CmdMode = "interlock" -> s = "RUN"
                 [] CmdMode = "vcc"       -> v = wit

\* one scan checks and acts (C5)
Scan == /\ pc = "released" /\ ~SplitScan
        /\ IF Admit(ctrl, cver)
              THEN pc' = "done" /\ eff' = [done |-> TRUE, st |-> ctrl, ver |-> cver, idx |-> toggles, gr |-> grip]
              ELSE pc' = "refused" /\ eff' = eff
        /\ UNCHANGED <<ctrl, cver, store, sver, q, obs, wit, checked, toggles, sidx, widx>> /\ UNCHANGED gvars /\ ps' = ps

\* C5 violated: the check and the action fall in different steps
ScanCheck == /\ pc = "released" /\ SplitScan
             /\ IF Admit(ctrl, cver) THEN pc' = "checked" ELSE pc' = "refused"
             /\ UNCHANGED <<ctrl, cver, store, sver, q, obs, wit, checked, eff, toggles, sidx, widx>> /\ UNCHANGED gvars /\ ps' = ps
ScanAct == /\ pc = "checked"
           /\ pc' = "done" /\ eff' = [done |-> TRUE, st |-> ctrl, ver |-> cver, idx |-> toggles, gr |-> grip]
           /\ UNCHANGED <<ctrl, cver, store, sver, q, obs, wit, checked, toggles, sidx, widx>> /\ UNCHANGED gvars /\ ps' = ps

\* the second owner: the gripper controller changes its state; the store holds a lagging replica of it
GripperToggle == /\ gw < GripperWrites
                 /\ grip' = (IF grip = "OPEN" THEN "CLOSED" ELSE "OPEN") /\ gq' = Append(gq, grip') /\ gw' = gw + 1
                 /\ UNCHANGED <<ctrl, cver, store, sver, q, pc, obs, wit, checked, eff, toggles, sidx, widx, sgrip, ps>>
GripperReplicate == /\ gq /= <<>> /\ sgrip' = Head(gq) /\ gq' = Tail(gq)
                    /\ UNCHANGED <<ctrl, cver, store, sver, q, pc, obs, wit, checked, eff, toggles, sidx, widx, grip, gw, ps>>

Next == GripperToggle \/ GripperReplicate \/ Toggle \/ BypassWrite \/ Replicate \/ ReplVersion \/ ReplState \/ Skip \/ Validate \/ Gate \/ Scan \/ ScanCheck \/ ScanAct

Spec == Init /\ [][Next]_vars

TypeOK == /\ ctrl \in {"RUN", "PAUSED"} /\ store \in {"RUN", "PAUSED"}
          /\ pc \in {"idle", "validated", "withheld", "released", "checked", "done", "refused"}

\* non-vacuity: violated (with a trace) iff the command can execute at all
NoEffect == ~eff.done

\* stale effect: the command acted while the controller's own line state was PAUSED
NoStaleEffect == eff.done => eff.st = "RUN"

\* with two owners: the effect also needs the gripper OPEN at its own controller (state the line controller does not own)
NoStaleEffectBothOwners == eff.done => (eff.st = "RUN" /\ eff.gr = "OPEN")

\* history violation (ground truth independent of versions): the command acted after a controller write later than
\* the one the gate observed in the replica, i.e. the state changed (and possibly changed back) in between
NoHistoryViolation == eff.done => eff.idx = widx
=============================================================================
