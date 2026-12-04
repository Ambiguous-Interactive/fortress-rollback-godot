# Native launch queue setup

At `4f04eafe`, the roadmap had 52 open issues and no issue priority or
milestone assignments. The release inventory precheck named the uncovered
P2P event and frame surface and printed another 705 diagnostics after its
output cap. Main Gate success and release acceptance are separate observations.

The GitHub read-back returned 55 open issues, 45 ranked tasks, and 23 milestone
issues. The three new issues each have an independent acceptance check and a
verified parent. The ready order is #669, #671, then #670.
[Launch queue](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/44)

| Walkthrough | Expected action |
| --- | --- |
| Main is red and the queue is ready | Investigate main before starting #669. |
| Main is green and an eligible PR exists | Resume that PR before picking another slice. |
| #669 gains an open prerequisite | Record the blocker and take #671. |
| An observation matches an existing issue | Add evidence there. |
| The ready list and milestone have no eligible tasks | Report the specific blockers or verified release evidence. |

The useful part of the sibling workflow is the ordered shortlist and
evidence handoff. GitHub already stores the Fortress task graph, so the
setup uses one ordered list on #44 and the milestone for scope. The first
three subsequent work sessions will record actual selection and handoff
results there. The walkthroughs cover the selection rules before that pilot.
