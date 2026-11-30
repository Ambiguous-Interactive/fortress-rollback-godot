---------------------------- MODULE DelayScheduling ----------------------------
EXTENDS Integers, Sequences

CONSTANTS Delay, Window, MaxCursor, Bytes
VARIABLES cursor, submitted, actual, applied

SchedulingVars == <<cursor, submitted, actual, applied>>
Players == 1..3
Local == 1
Remote == Players \ {Local}
Neutral == 0
NoFrame == -1
Padding == [i \in 1..Delay |-> Neutral]

SchedulingInit ==
    /\ cursor = 0
    /\ submitted = <<>>
    /\ actual = [p \in Players |-> <<>>]
    /\ applied = <<>>

Staged == Len(submitted) > cursor
LastActual(p) == Len(actual[p]) - 1
ActualAt(p, f) == f <= LastActual(p)
Frontier == CHOOSE f \in {LastActual(p) : p \in Players} :
    \A p \in Players : f <= LastActual(p)

HasMismatch(f) == \E p \in Remote :
    IF ActualAt(p, f) THEN applied[f + 1][p] # actual[p][f + 1] ELSE FALSE

Mismatch == LET incorrect == {f \in 0..(cursor - 1) : HasMismatch(f)}
            IN IF incorrect = {} THEN NoFrame
               ELSE CHOOSE f \in incorrect : \A other \in incorrect : f <= other

Submit(frame, scheduled, value, accepted) ==
    /\ cursor < MaxCursor
    /\ frame = cursor
    /\ value \in Bytes
    /\ IF Staged
       THEN LET same == value = submitted[frame + 1]
            IN /\ accepted = same
               /\ scheduled = IF same THEN frame + Delay ELSE NoFrame
               /\ UNCHANGED SchedulingVars
       ELSE /\ accepted
            /\ scheduled = frame + Delay
            /\ submitted' = Append(submitted, value)
            /\ actual' = [actual EXCEPT ![Local] = Padding \o submitted']
            /\ UNCHANGED <<cursor, applied>>

ReceiptFrame(p) == IF Len(actual[p]) = 0 THEN Delay ELSE Len(actual[p])
Receive(p, frame, value, accepted) ==
    /\ p \in Remote
    /\ accepted
    /\ frame = ReceiptFrame(p)
    /\ frame <= cursor + Delay
    /\ frame >= cursor - Window
    /\ value \in Bytes
    /\ actual' = [actual EXCEPT ![p] = Append(IF @ = <<>> THEN Padding ELSE @, value)]
    /\ UNCHANGED <<cursor, submitted, applied>>

PredictionDepth == cursor - (IF Frontier < 0 THEN 0 ELSE Frontier)
MayAdvance == PredictionDepth < Window
ChosenInput(p, f) ==
    IF ActualAt(p, f) THEN actual[p][f + 1]
    ELSE IF Len(actual[p]) = 0 THEN Neutral ELSE actual[p][Len(actual[p])]

NextCursor == IF MayAdvance THEN cursor + 1 ELSE cursor

Advance ==
    /\ Staged
    /\ cursor < MaxCursor
    /\ cursor' = NextCursor
    /\ applied' = [i \in 1..cursor' |->
           IF i <= cursor /\ (Mismatch = NoFrame \/ i <= Mismatch)
           THEN applied[i]
           ELSE [p \in Players |-> ChosenInput(p, i - 1)]]
    /\ UNCHANGED <<submitted, actual>>

Safety ==
    /\ cursor \in 0..MaxCursor
    /\ PredictionDepth <= Window
    /\ Len(applied) = cursor
    /\ Len(submitted) \in cursor..(cursor + 1)
    /\ actual[Local] = IF Len(submitted) = 0 THEN <<>> ELSE Padding \o submitted
    /\ \A p \in Players :
        /\ LastActual(p) <= cursor + Delay
        /\ Len(actual[p]) > 0 => SubSeq(actual[p], 1, Delay) = Padding
    /\ \A f \in 0..(cursor - 1) : applied[f + 1][Local] = actual[Local][f + 1]
    /\ Mismatch = NoFrame \/ Mismatch \in (cursor - Window)..(cursor - 1)

\* Free ordering of submits, both remote receipts, retries and advance attempts.
\* The small exhaustive configuration selects one alternating sample per stamp/slot.
Sample(p, frame) == 1 + ((p + frame) % 2)
ReachableNext ==
    \/ Submit(cursor, cursor + Delay, Sample(Local, cursor), TRUE)
    \/ (Staged /\ Submit(cursor, NoFrame, 3 - submitted[cursor + 1], FALSE))
    \/ \E p \in Remote : LET f == ReceiptFrame(p) IN Receive(p, f, Sample(p, f), TRUE)
    \/ Advance
    \/ (cursor = MaxCursor /\ UNCHANGED SchedulingVars)
=============================================================================
