---- MODULE PacingObservedTrace ----
EXTENDS TimeSync, Sequences, PacingObservedRows

CONSTANTS MIN_RECOMMENDATION, COOLDOWN

VARIABLES traceIndex, frame, active, nextWait

Fold == INSTANCE FrameAdvantageAggregation WITH
    NUM_ENDPOINTS <- NUM_PEERS,
    MULTI_HANDLE_COUNT <- 2,
    NULL_REC <- 0,
    avg <- averageAdvantage,
    connectedCount <- [p \in Peers |-> IF p \in active THEN IF p = 1 THEN 2 ELSE 1 ELSE 0],
    lastRecommendation <- 0

Handles == << <<2, 3>>, <<4>> >>
ZeroWindow == [p \in Peers |-> [slot \in WindowIndex |-> 0]]

\* TLA+ \div floors negative quotients. The runtime truncates toward zero.
SignedAverage(localSlots, remoteSlots) ==
    LET delta == SumWindow(remoteSlots) - SumWindow(localSlots)
        divisor == 2 * WINDOW_SIZE
    IN IF delta < 0 THEN -((-delta) \div divisor) ELSE delta \div divisor

Snapshot == [frame |-> frame, active |-> active, average |-> averageAdvantage,
             sampled |-> [p \in Peers |-> IF currentFrame[p] = NULL_FRAME THEN -1 ELSE currentFrame[p]],
             local |-> localWindow, remote |-> remoteWindow]

Observed(row, snapshot, aggregate, advice, dropped) ==
    /\ row.frame = snapshot.frame
    /\ row.aggregate = aggregate
    /\ row.diagnostic_aggregate = aggregate
    /\ row.advice = advice
    /\ row.dropped = dropped
    /\ \A p \in Peers:
        LET peer == row.peers[p]
        IN /\ peer.handles = Handles[p]
           /\ peer.active = (p \in snapshot.active)
           /\ peer.average = snapshot.average[p]
           /\ peer.sample_frame = snapshot.sampled[p]
           /\ \A slot \in WindowIndex:
                /\ peer.local_window[slot + 1] = snapshot.local[p][slot]
                /\ peer.remote_window[slot + 1] = snapshot.remote[p][slot]

TraceInit ==
    /\ traceIndex = 0
    /\ frame = 0
    /\ active = Peers
    /\ nextWait = 0
    /\ localWindow = ZeroWindow
    /\ remoteWindow = ZeroWindow
    /\ currentFrame = [p \in Peers |-> NULL_FRAME]
    /\ averageAdvantage = [p \in Peers |-> 0]
    /\ Rows[1].kind = "initial"
    /\ Rows[1].target = 0
    /\ Observed(Rows[1], Snapshot, 0, <<>>, <<>>)

Sample(windows, estimates) ==
    LET slot == frame % WINDOW_SIZE
    IN [p \in Peers |-> IF p \in active THEN [windows[p] EXCEPT ![slot] = estimates[p]] ELSE windows[p]]

\* Advice uses the windows that existed before this step submits its samples.
Step(row) ==
    LET aggregate == Fold!Aggregate
        recommends == frame > nextWait /\ aggregate >= MIN_RECOMMENDATION
        advice == IF recommends THEN <<aggregate>> ELSE <<>>
    IN /\ row.kind = "step"
       /\ row.target = 0
       /\ frame < MAX_FRAME
       /\ frame' = frame + 1
       /\ active' = active
       /\ nextWait' = IF recommends THEN frame + COOLDOWN ELSE nextWait
       /\ localWindow' = Sample(localWindow, [p \in Peers |-> row.peers[p].local])
       /\ remoteWindow' = Sample(remoteWindow, [p \in Peers |-> row.peers[p].remote])
       /\ currentFrame' = [p \in Peers |-> IF p \in active THEN frame ELSE currentFrame[p]]
       /\ averageAdvantage' = [p \in Peers |-> SignedAverage(localWindow'[p], remoteWindow'[p])]
       /\ Observed(row, Snapshot', aggregate, advice, <<>>)

Depart(row) ==
    /\ row.kind = "depart"
    /\ row.target \in active
    /\ active' = active \ {row.target}
    /\ UNCHANGED <<frame, nextWait, vars>>
    /\ Observed(row, Snapshot', Fold!Aggregate', <<>>, <<row.target>>)

TraceNext ==
    IF traceIndex = Len(Rows) - 1 THEN UNCHANGED <<traceIndex, frame, active, nextWait, vars>>
    ELSE /\ traceIndex' = traceIndex + 1
         /\ LET row == Rows[traceIndex + 2] IN Step(row) \/ Depart(row)

TraceInvariant ==
    /\ SafetyInvariant
    /\ Fold!FoldMatchesMaxSemantic
    /\ active \subseteq Peers
    /\ frame \in 0..MAX_FRAME
    /\ nextWait \in 0..(MAX_FRAME + COOLDOWN)
    /\ \A p \in Peers: averageAdvantage[p] = SignedAverage(localWindow[p], remoteWindow[p])
====
