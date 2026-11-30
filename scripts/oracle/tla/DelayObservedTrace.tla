--------------------------- MODULE DelayObservedTrace ---------------------------
EXTENDS DelayScheduling, DelayObservedRows

VARIABLE traceIndex

TraceInit == SchedulingInit /\ traceIndex = 0

Request(kind, frame) == [kind |-> kind, frame |-> frame, values |-> <<>>, confirmed |-> <<>>]
AdvanceRequest(f) == [kind |-> "advance", frame |-> f,
                      values |-> [p \in Players |-> ChosenInput(p, f)],
                      confirmed |-> [p \in Players |-> ActualAt(p, f)]]

Requests ==
    LET rollback == Mismatch
        first == IF rollback = NoFrame THEN cursor ELSE rollback
        pairCount == NextCursor - first
        headKind == IF rollback = NoFrame THEN "save" ELSE "load"
    IN [i \in 1..(2 * pairCount) |->
        LET f == first + ((i - 1) \div 2)
        IN IF i % 2 = 0 THEN AdvanceRequest(f)
           ELSE Request(IF i = 1 THEN headKind ELSE "save", f)]

ObservedAdvance(row) ==
    /\ row.pending = Mismatch
    /\ row.requests = Requests
    /\ row.confirmed = Frontier
    /\ row.advanced = MayAdvance
    /\ row.code = IF Requests = <<>> THEN "PREDICTION_STALL" ELSE "READY"
    /\ row.completion = IF Requests = <<>> THEN "none" ELSE IF MayAdvance THEN "OK" ELSE "PREDICTION_STALL"
    /\ row.cursor = NextCursor
    /\ Advance

TraceNext ==
    IF traceIndex = Len(Rows)
    THEN UNCHANGED <<SchedulingVars, traceIndex>>
    ELSE LET row == Rows[traceIndex + 1]
         IN /\ CASE row.kind = "submit" -> row.player = Local /\ Submit(row.frame, row.scheduled, row.value, row.accepted)
                 [] row.kind = "receive" -> Receive(row.player, row.frame, row.value, row.accepted)
                 [] row.kind = "advance_status" -> ObservedAdvance(row)
                 [] OTHER -> FALSE
            /\ traceIndex' = traceIndex + 1
=============================================================================
