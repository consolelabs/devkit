// goal-claim.qnt: the same-slug claim in lib/goal/goal-registry.sh, as a model.
//
// Two sessions in two worktrees share one registry and one slug. `claim` runs under
// .claim.lock, so each claim is one atomic step here. The model checks the contract
// SPEC-036 states for the registry: one writer per <slug>.goal record.
//
// `record` is the worktree that owns <slug>.goal ("none" when absent). `holders` is every
// session that was told CLAIMED and has not released. A session that still believes it
// holds the claim while the record names another worktree has been taken over.
//
// The guard line carries `@negctl:<Inv>` tags: `lib/prove/run.sh negctl` deletes it in a
// temp copy and the checker must then find a counterexample that names the invariant.
// Deleting it gives back the pre-fix code, where a second worktree's claim overwrote the first.
//
// Out of scope: glob-overlap between different slugs (tested in tests/test-goal-registry-race.sh)
// and `release` by a session that does not own the record (the model lets only the owner release).
module goal_claim {
  pure val SESSIONS = Set("A", "B")

  var record: str
  var holders: Set[str]

  action init = all {
    record' = "none",
    holders' = Set(),
  }

  // goal-registry.sh claim <slug>: refuse a record owned by another worktree, else write it.
  action claim(w) = all {
    record == "none" or record == w, // @negctl:NoTakeover @negctl:AtMostOneHolder
    record' = w,
    holders' = holders.union(Set(w)),
  }

  // goal-registry.sh release <slug>, run by the owning session.
  action release(w) = all {
    record == w,
    record' = "none",
    holders' = holders.exclude(Set(w)),
  }

  action step = nondet w = SESSIONS.oneOf() any { claim(w), release(w) }

  // Every session told CLAIMED still owns the record.
  val NoTakeover = holders.forall(w => record == w)
  // At most one session believes it holds the slug.
  val AtMostOneHolder = holders.size() <= 1

  // Reachability witnesses: each session can really get the claim (the invariants are not vacuous).
  val ClaimHeldByA = record == "A"
  val ClaimHeldByB = record == "B"
}
