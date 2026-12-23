----------------------- MODULE QueueFreezeObservedTrace -----------------------
EXTENDS InputQueue, QueueFreezeObservedRows

VARIABLE traceIndex

traceVars == <<vars, traceIndex>>

TraceInit ==
    /\ Init
    /\ traceIndex = 0

ObservedStep(row) ==
    CASE row.kind = "add" ->
            IF row.accepted
            THEN AddInput([frame |-> row.frame, value |-> row.value])
            ELSE /\ ~ENABLED AddInput([frame |-> row.frame, value |-> row.value])
                 /\ UNCHANGED vars
      [] row.kind = "freeze_at" ->
            IF row.accepted
            THEN IF frozen
                 THEN UNCHANGED vars
                 ELSE FreezeAt(row.frame)
            ELSE /\ ~ENABLED FreezeAt(row.frame)
                 /\ UNCHANGED vars
      [] row.kind = "reset" ->
            /\ row.accepted
            /\ IF firstIncorrectFrame = NULL_FRAME
               THEN UNCHANGED vars
               ELSE ResetPrediction
      [] row.kind = "delay" ->
            IF row.accepted
            THEN SetFrameDelay(row.value)
            ELSE /\ ~ENABLED SetFrameDelay(row.value)
                 /\ UNCHANGED vars
      [] row.kind = "read" ->
            UNCHANGED vars
      [] OTHER -> FALSE

ReadMatches(row) ==
    IF row.kind /= "read"
    THEN TRUE
    ELSE
        /\ row.accepted
        /\ row.output_frame = row.frame
        /\ IF frozen /\ row.frame > freezeFrame
           THEN /\ row.status = "disconnected"
                /\ row.value = lastConfirmedInput.value
           ELSE /\ HasConfirmedInputAt(row.frame)
                /\ row.status = "confirmed"
                /\ row.value = ConfirmedInputAt(row.frame).value

ObservedChecks(row) ==
    /\ row.delay = frameDelay'
    /\ ReadMatches(row)

TraceNext ==
    IF traceIndex = Len(Rows)
    THEN UNCHANGED traceVars
    ELSE LET row == Rows[traceIndex + 1]
         IN /\ ObservedStep(row)
            /\ ObservedChecks(row)
            /\ traceIndex' = traceIndex + 1
=============================================================================
