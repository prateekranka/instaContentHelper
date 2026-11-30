---- MODULE MiraHistory ----
EXTENDS Naturals

CONSTANT WatchLimit
VARIABLES consent, phase, leased, watched, summarized, reserved, dispatched, saved
vars == <<consent, phase, leased, watched, summarized, reserved, dispatched, saved>>

Phases == {"posts", "insights", "comments", "rank", "niche", "watch", "summary", "complete"}
NextPhase == [p \in Phases |->
  CASE p = "posts" -> "insights"
    [] p = "insights" -> "comments"
    [] p = "comments" -> "rank"
    [] p = "rank" -> "niche"
    [] p = "niche" -> "watch"
    [] p = "watch" -> "summary"
    [] OTHER -> "complete"]

Init ==
    /\ consent = "pending"
    /\ phase = "posts"
    /\ leased = FALSE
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
    /\ UNCHANGED <<phase, watched, summarized, dispatched, saved>>

Claim ==
    /\ consent = "allowed"
    /\ phase # "complete"
    /\ ~leased
    /\ leased' = TRUE
    /\ UNCHANGED <<consent, phase, watched, summarized, reserved, dispatched, saved>>

Release ==
    /\ leased
    /\ leased' = FALSE
    /\ reserved' = FALSE
    /\ UNCHANGED <<consent, phase, watched, summarized, dispatched, saved>>

Advance ==
    /\ leased
    /\ ~reserved
    /\ phase' = NextPhase[phase]
    /\ leased' = FALSE
    /\ UNCHANGED <<consent, watched, summarized, reserved, dispatched, saved>>

Reserve ==
    /\ leased
    /\ ~reserved
    /\ IF phase = "watch"
       THEN /\ watched < WatchLimit
            /\ watched' = watched + 1
            /\ UNCHANGED summarized
       ELSE /\ phase = "summary"
            /\ summarized = 0
            /\ summarized' = 1
            /\ UNCHANGED watched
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
    /\ UNCHANGED <<consent, phase, watched, summarized>>

Next == Decide \/ Claim \/ Release \/ Advance \/ Reserve \/ Dispatch
Spec == Init /\ [][Next]_vars

Caps == watched \in 0..WatchLimit /\ summarized \in 0..1
NoDispatchWithoutReservation == dispatched <= watched + summarized
LeaseRequiresConsent == leased => consent = "allowed"
ReservationRequiresLease == reserved => leased
SummaryRequiresReservation == saved => summarized = 1
DispatchRequiresConsent == [][dispatched' > dispatched => consent = "allowed" /\ leased /\ reserved]_vars

====
