---- MODULE MiraHistory ----
EXTENDS Naturals

CONSTANTS WatchLimit, ReelCount
VARIABLES consent, phase, leased, phoneIndex, processed, watched, summarized,
          reserved, dispatched, saved
vars == <<consent, phase, leased, phoneIndex, processed, watched, summarized,
          reserved, dispatched, saved>>

Phases == {"posts", "insights", "comments", "rank", "niche", "watch", "summary", "complete"}
NextPhase == [p \in Phases |->
  CASE p = "posts" -> "insights"
    [] p = "insights" -> "comments"
    [] p = "comments" -> "rank"
    [] p = "rank" -> "niche"
    [] p = "niche" -> "watch"
    [] p = "watch" -> "summary"
    [] OTHER -> "complete"]

NoReel == ReelCount
PhoneTurn == phase = "watch" /\ processed < ReelCount

Init ==
    /\ consent = "pending"
    /\ phase = "posts"
    /\ leased = FALSE
    /\ phoneIndex = NoReel
    /\ processed = 0
    /\ watched = 0
    /\ summarized = 0
    /\ reserved = FALSE
    /\ dispatched = 0
    /\ saved = FALSE

Decide ==
    /\ \E d \in {"pending", "allowed", "declined"}:
        /\ d # consent
        /\ consent' = d
    /\ leased' = FALSE
    /\ reserved' = FALSE
    /\ phoneIndex' = NoReel
    /\ UNCHANGED <<phase, processed, watched, summarized, dispatched, saved>>

ServerClaim ==
    /\ consent = "allowed"
    /\ phase # "complete"
    /\ ~PhoneTurn
    /\ ~leased
    /\ leased' = TRUE
    /\ UNCHANGED <<consent, phase, phoneIndex, processed, watched, summarized,
                   reserved, dispatched, saved>>

GivePhoneReel ==
    /\ consent = "allowed"
    /\ PhoneTurn
    /\ ~leased
    /\ phoneIndex' = processed
    /\ UNCHANGED <<consent, phase, leased, processed, watched, summarized,
                   reserved, dispatched, saved>>

ClosePhone ==
    /\ phoneIndex # NoReel
    /\ phoneIndex' = NoReel
    /\ UNCHANGED <<consent, phase, leased, processed, watched, summarized,
                   reserved, dispatched, saved>>

PhoneClaim ==
    /\ consent = "allowed"
    /\ PhoneTurn
    /\ ~leased
    /\ phoneIndex = processed
    /\ leased' = TRUE
    /\ UNCHANGED <<consent, phase, phoneIndex, processed, watched, summarized,
                   reserved, dispatched, saved>>

Release ==
    /\ leased
    /\ leased' = FALSE
    /\ reserved' = FALSE
    /\ UNCHANGED <<consent, phase, phoneIndex, processed, watched, summarized,
                   dispatched, saved>>

Advance ==
    /\ leased
    /\ ~reserved
    /\ ~PhoneTurn
    /\ phase' = NextPhase[phase]
    /\ leased' = FALSE
    /\ UNCHANGED <<consent, phoneIndex, processed, watched, summarized, reserved,
                   dispatched, saved>>

SkipReel ==
    /\ leased
    /\ PhoneTurn
    /\ ~reserved
    /\ phoneIndex = processed
    /\ processed' = processed + 1
    /\ leased' = FALSE
    /\ phoneIndex' = NoReel
    /\ UNCHANGED <<consent, phase, watched, summarized, reserved, dispatched, saved>>

Reserve ==
    /\ leased
    /\ ~reserved
    /\ IF PhoneTurn
       THEN /\ phoneIndex = processed
            /\ watched < WatchLimit
            /\ processed' = processed + 1
            /\ watched' = watched + 1
            /\ phoneIndex' = NoReel
            /\ UNCHANGED summarized
       ELSE /\ phase = "summary"
            /\ summarized = 0
            /\ summarized' = 1
            /\ UNCHANGED <<phoneIndex, processed, watched>>
    /\ reserved' = TRUE
    /\ UNCHANGED <<consent, phase, leased, dispatched, saved>>

Dispatch ==
    /\ consent = "allowed"
    /\ leased
    /\ reserved
    /\ reserved' = FALSE
    /\ dispatched' = dispatched + 1
    /\ saved' \in IF phase = "summary" THEN BOOLEAN ELSE {saved}
    /\ leased' = FALSE
    /\ UNCHANGED <<consent, phase, phoneIndex, processed, watched, summarized>>

Next == Decide \/ ServerClaim \/ GivePhoneReel \/ ClosePhone \/ PhoneClaim \/ Release
        \/ Advance \/ SkipReel \/ Reserve \/ Dispatch
Spec == Init /\ [][Next]_vars

Caps == watched \in 0..WatchLimit /\ summarized \in 0..1
WatchOrder == processed \in watched..ReelCount
WatchBeforeSummary == phase \in {"summary", "complete"} => processed = ReelCount
NoDispatchWithoutReservation == dispatched <= watched + summarized
LeaseRequiresConsent == leased => consent = "allowed"
ReservationRequiresLease == reserved => leased
SummaryRequiresReservation == saved => summarized = 1
DispatchRequiresConsent == [][dispatched' > dispatched => consent = "allowed" /\ leased /\ reserved]_vars

====
