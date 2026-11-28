----------------------- MODULE QueueObservedTrace -----------------------
EXTENDS InputQueue, QueueObservedRows

VARIABLE traceIndex

traceVars == <<vars, traceIndex>>

TraceInit ==
    /\ Init
    /\ traceIndex = 0

ObservedStep(row) ==
    LET sample == [frame |-> row.frame, value |-> row.value]
    IN IF row.accepted
       THEN AddInput(sample)
       ELSE /\ ~ENABLED AddInput(sample)
            /\ UNCHANGED vars

ConfirmedMatches(row) ==
    \A frame \in 0..MAX_FRAME:
        LET stored == inputs'[Mod(frame)]
        IN row.confirmed[frame + 1] = (IF stored.frame = frame THEN stored.value ELSE -1)

TraceNext ==
    IF traceIndex = Len(Rows)
    THEN UNCHANGED traceVars
    ELSE LET row == Rows[traceIndex + 1]
         IN /\ ObservedStep(row)
            /\ ConfirmedMatches(row)
            /\ traceIndex' = traceIndex + 1
=============================================================================
