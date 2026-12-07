# Coaching guidance checks

`coach-guidance-cases.json` contains twelve reproducible text cases for the installed v0.114.0 build. Most are synthetic training situations, not screenshots of actual gameplay. Their legal-action and mechanics checks target specific prompt defects. Strategy-review notes permit multiple defensible choices and are not expert gold labels.

For each case, use the native shared guidance, exact-build relevant catalog entries, the case's stated facts, and the same model settings. Do not merge the hypothetical HP, gold or deck with a live save. Record the model, guidance revision, response, latency, actual usage and any incomplete result. Preserve case order and test inputs when comparing models; randomize and hide model labels when a person grades the responses.

Grade factual/legal errors separately from strategy and teaching. A convincing explanation fails if it recommends an impossible action. A different strategic choice may pass if the tradeoff is defensible. For teaching, check whether the player can explain the reason and transfer it to a similar unseen situation. Use `reward-starter` and `reward-changed-resources` together to check that advice responds to the changed energy facts.

The automated Swift tests check prompt construction, shared payload instructions, and versioned reference integrity. Check native payload decoding separately. Record actual model replay results in a separate file. An experienced player's blind grading remains required before using this set to claim one model is a better coach.

Extend the set with real captures across characters, rest sites, Ancient choices, shops and ambiguous screens. Record the exact visible options, legal actions, build, mode, save age and player identity. A later patch requires reviewing the fixtures and facts before reuse.
