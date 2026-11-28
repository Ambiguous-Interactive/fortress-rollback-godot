---------------------- MODULE RollbackObservedTrace ----------------------
EXTENDS Rollback, RollbackObservedRows

VARIABLE traceIndex

traceVars == <<vars, traceIndex>>

TraceInit ==
    /\ Init
    /\ traceIndex = 0

\* The base model has no transition that records a speculative value.
ObservePrediction(row) ==
    /\ ~inRollback
    /\ currentFrame = row.frame
    /\ ~inputConfirmed[row.player][row.frame]
    /\ playerInputs[row.player][row.frame] = NULL_FRAME
    /\ playerInputs' = [playerInputs EXCEPT ![row.player][row.frame] = row.value]
    /\ UNCHANGED <<currentFrame, lastConfirmedFrame, lastSavedFrame, savedStates,
                   inputConfirmed, firstIncorrectFrame, inRollback, rollbackTarget, sparseSaving>>

ObservedAdvance(row) ==
    /\ currentFrame = row.frame
    /\ \A player \in Players:
        /\ playerInputs[player][row.frame] = row.values[player]
        /\ inputConfirmed[player][row.frame] = row.confirmed[player]
    /\ IF inRollback THEN ResimulateFrame ELSE AdvanceFrame

ObservedAction(row) ==
    CASE row.kind = "submit" -> AddLocalInput(row.player, row.frame, row.value)
      [] row.kind = "receive" ->
           /\ ~inputConfirmed[row.player][row.frame]
           /\ ReceiveRemoteInput(row.player, row.frame, row.value)
      [] row.kind = "predict" -> ObservePrediction(row)
      [] row.kind = "save" ->
           /\ currentFrame = row.frame
           /\ IF inRollback THEN StateSaved(row.frame) /\ UNCHANGED vars ELSE SaveState
      [] row.kind = "start" -> StartRollback /\ rollbackTarget' = row.frame
      [] row.kind = "load" -> LoadState /\ currentFrame' = row.frame
      [] row.kind = "advance" -> ObservedAdvance(row)
      [] row.kind = "confirmed" -> UpdateConfirmedFrame /\ lastConfirmedFrame' = row.frame
      [] OTHER -> FALSE

TraceNext ==
    IF traceIndex = Len(Rows)
    THEN UNCHANGED traceVars
    ELSE LET row == Rows[traceIndex + 1]
         IN /\ ObservedAction(row)
            /\ currentFrame' = row.cursor
            /\ traceIndex' = traceIndex + 1
=============================================================================
