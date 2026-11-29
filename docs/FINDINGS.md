# Findings

What I found while building and testing the vault, including the mistakes in my own test code. Written as I went, not cleaned up afterwards.

## Tool runs

| Tool | Result |
|---|---|
| `forge test` | 91 tests passing: 21 unit, 13 hardening, 20 fees, 27 fee timelock, 3 fuzz (1000 runs each; the fee fuzz also run at 10,000), and the invariant suite (6 invariants + a call-count check, 256 runs, depth 100) |
| `forge coverage` | 100% lines, statements, branches and functions on `src/` |
| Slither 0.11.6 (default detectors, `lib/` excluded) | 0 results. Two detector hits are annotated in the code with reasons (a zero check on a computed value, and a timestamp comparison against a 2-day delay), and one real finding (unindexed event addresses) was fixed |

Slither reporting nothing means the default detectors found no known patterns. It does not mean the contract is safe.

## Contract findings

### 1. `maxMint()` reverted with a very large deposit cap (Low, fixed)

**What:** ERC-4626 says `maxMint` must never revert. With `depositCap = type(uint256).max`, `maxMint` called `convertToShares` on a near-`uint256.max` amount, multiplied it by the virtual share offset, and overflowed.

**Impact:** Owner-configured only, not user-exploitable. But any integrator calling `maxMint` would get a revert, which breaks the standard's guarantee.

**How I found it:** Reviewing the ERC-4626 requirements against my overrides, then confirming with a throwaway test that reproduced the panic.

**Fix:** `MAX_DEPOSIT_CAP = type(uint128).max`. The constructor and `setDepositCap` revert with `DepositCapTooHigh` above it. At that bound the share math can't overflow.

**Tests added:** `test_SetCapAboveMaxReverts`, `test_ConstructorRejectsCapAboveMax`, `test_MaxMintDoesNotRevertAtMaxCap`, and `testFuzz_MaxFunctionsNeverRevert` (random caps, deposits and donations).

## Hardening added after the threat model

These closed gaps the threat model listed as "reasoned" or "residual". They are not bug fixes, since none of the gaps was exploitable in the tested configuration.

| Feature | Gap it closes | Tests |
|---|---|---|
| Reentrancy guard on all entry points | T4 was reasoned from OpenZeppelin's ordering, never tested | Hostile-token tests for deposit and redeem |
| Reject fee-on-transfer tokens | T8 was "unsupported by design" with silent dilution if misused | `test_FeeOnTransferDepositReverts` |
| Revert on zero-share deposits | T9: a dust deposit after a large donation could hand over tokens for nothing | `test_DepositThatMintsZeroSharesReverts`, `test_MintOfZeroSharesReverts` |
| `depositWithMinShares`, `redeemWithMinAssets` | T9: ERC-4626 has no slippage argument | Price-moves-against-depositor test, redeem limit test |
| `Ownable2Step`, renounce disabled | T5: a wrong address in `transferOwnership` would lose control | Five ownership tests |
| `mintWithMaxAssets`, `withdrawWithMaxShares` | T9: slippage protection only existed for deposit and redeem | Limit tests and a price-moves-against-the-minter test |
| Fee timelock: `proposeFee`, `executeFee`, `cancelFee`, instant `decreaseFee` | T11: the owner could raise the fee to 20% instantly | 27 timelock tests |
| Reentrancy guard on `settleFee`, `executeFee`, `decreaseFee` | T12: see below | Hostile-token test |

For each feature I also removed it from the contract and confirmed at least one test failed, then restored it.

## Performance fee: what building it taught me

The fee is the riskiest change in the repo because it touches the share-price math. These are the findings from building it, in the order they happened.

### 1. The invariant suite found a rounding effect in the fee (design finding, handled)

**What:** My "effective share price never decreases" invariant failed. The counterexample: a tiny deposit, a 15.01% fee, a large donation, then a 1 wei donation. The 1 wei donation crossed a rounding boundary, which minted exactly one extra whole fee share. That lowered the effective price by one share's worth.

**Why it happens:** Fee shares are whole numbers, rounded down so the recipient is never overpaid. Between boundaries the recipient is slightly under their exact fee; crossing a boundary releases that slack in one step.

**Impact:** Bounded by one fee share's worth per action, and in the vault's favor over time: cumulatively the recipient never gets more than the exact fee (the fuzz test checks this).

**How I handled it:** I did not delete the invariant. With a fee active it now allows exactly one share of slack, and with no fee it stays strict. A regression test (`test_FeeRoundingDipsEffectivePriceByAtMostOneShare`) reproduces the exact counterexample and asserts both that the dip is real and that it never exceeds one share. The earlier mutation check (breaking redeem rounding) still fails the invariant, because that error is about a million times larger than one share.

### 2. Mutation testing exposed a gap in my own tests

I broke the code in eleven ways. Ten were caught immediately. One survived: removing the baseline reset after a withdrawal. Without it, `lastTotalAssets` stays at its pre-withdrawal level, so the next yield isn't charged until the pool regrows past the old size, and the fee recipient is undercharged. I had a test for the same bug after a deposit but not after a withdrawal. I added `test_FeeIsChargedOnFullYieldAfterAWithdrawal`, and the mutation now fails it (the treasury gets 0 instead of 10 tokens).

### 3. A fixed tolerance in my fuzz test was wrong

The fuzz test first failed with the fee 370 wei short out of about 1e26. The cause: when yield is a billion times the deposit, one share is worth about 1,000 wei, and rounding down can lose up to one share. The right tolerance is one share's value, not a constant. Rounding down is the safe direction (no overcharge), and the test asserts the fee is never above the exact amount.

### 4. Slither flagged unindexed addresses in `FeeUpdated` (fixed)

A real, minor finding. The two recipient addresses are now `indexed` so they can be filtered off-chain.

## Fee timelock: what building it taught me

### 1. A public settlement function is dangerous in the middle of a deposit

To let anyone realize pending fee shares I added a public `settleFee()`. While designing it I worked through what happens if it runs during a deposit. A deposit pulls the tokens in first and mints the shares afterwards, so for a moment the vault holds the new tokens but the matching shares don't exist yet. `settleFee` compares total assets to the baseline, so it would see the deposited principal as yield and mint fee shares on it. A token with a transfer hook could call it at exactly that moment.

I put `settleFee`, `executeFee` and `decreaseFee` under the same reentrancy guard as deposits and withdrawals, and wrote a test where a hostile token calls `settleFee` mid-deposit. The guard stops it, the call fails with the guard's own error, and the fee recipient receives nothing. Removing the guard from `settleFee` makes the test fail, so the risk was real and not just theoretical.

The earlier owner-only `setFee` had no guard either. It was much harder to exploit (the owner would have to be reached by a token callback), but the same reasoning applies, so the replacement functions are all guarded.

### 2. Raising is delayed, lowering is instant

Anything that could hurt depositors (a higher fee, a new recipient) must be announced with `proposeFee` and wait two days. Lowering the fee skips the wait, because it can only help them. `decreaseFee` has no recipient argument and requires a strictly lower rate, so it can never be used to dodge the delay; both rules are tested.

Two behaviors are deliberate and documented:
- Proposing again replaces the old proposal **and restarts the clock**, so the owner can't swap in a different change under a delay announced for another one.
- A pending proposal **survives** an instant decrease and still executes as announced, unless the owner cancels it. It is public, so nothing is hidden.

### 3. Mutation testing: all twelve caught on the first run

I broke the timelock in twelve ways: no delay check, proposal not cleared on execute (replayable), no "nothing pending" check, decrease allowing an equal or higher fee, execute skipping the settle-first step, no guard on `settleFee`, `proposeFee` and `executeFee` open to anyone, cancel not clearing, re-proposing not restarting the timer, and the delay shortened. Every one failed at least one test. Unlike the fee round, nothing survived, which is worth saying plainly instead of implying it was hard-won.

### 4. Slither

The timestamp detector flagged the delay comparison in `executeFee`. It is annotated in the code: validators can move `block.timestamp` by seconds, and the delay is two days.

## Slither triage

`incorrect-equality` on `shares == 0` in `_deposit`: **false positive, annotated.** That detector targets equality checks on balances an attacker can manipulate. Here `shares` is a computed argument and comparing it to zero is the intended check. The suppression comment in `Vault.sol` records the reason.

## Design decisions

### Pause blocks deposits only, never withdrawals

A pause that also froze withdrawals could trap everyone's funds if the owner key were lost or compromised. So `maxDeposit` and `maxMint` return 0 while paused, and withdrawals stay open. Tested in `test_PauseDoesNotBlockWithdrawals`.

### Inflation attack protection comes from a decimals offset

`_decimalsOffset()` returns 6, which adds virtual shares and assets to the price math. `test_InflationAttackIsUnprofitable` runs the classic attack (1 wei deposit, large donation, victim deposits). With the offset the attacker loses money and the victim loses under 0.1%. With the offset set to 0 the same test fails: the victim gets back about 6.67 of every 10 tokens deposited. So the test is meaningful.

## Checks on my own tests

### Mutation checks

- **Invariants:** I made `previewRedeem` round up, in the user's favor. Two invariants failed (solvency and share price never decreases).
- **Hardening features:** I removed each one in turn (guard on deposit, guard on withdraw, fee-on-transfer check, zero-share check, slippage check, renounce protection). Every removal turned at least one test red.
- **Timelock:** twelve breakages, all caught on the first run (see above).
- **Fee code:** eleven breakages (previews ignoring pending fee, baseline not reset after deposit or withdrawal, fee on total assets instead of gain, no settlement before a fee change, wrong share formula, no max fee, no recipient check, both new slippage checks, an extra minted share). One survived at first (see above), and the test added for it now fails the mutation.

### Test-code bugs (not contract bugs)

- **`vm.prank` consumed by the wrong call.** `vm.prank` only applies to the very next call. In my pause handler, a `vault.paused()` read ran first and used up the prank, so every pause attempt reverted as unauthorized and pausing was never really tested. The per-action call table showed 100% reverts for that action, which is how I caught it. I hit the same mistake three more times: `vault.MAX_DEPOSIT_CAP()` and `handler.treasury()` inside expression arguments, and a constant read in a fuzz test. Rule now: read values into locals before pranking.
- **Underflow in the accounting invariant.** I wrote deposits minus withdrawals plus donations, which underflows once yield is withdrawn. The correct order is deposits plus donations minus withdrawals.
- **A reentrancy test that didn't test the guard.** My first redeem reentrancy test had the attacker redeem all of their shares, so the re-entrant call failed with `ExceededMaxRedeem` before ever reaching the guard. It passed the intent but not the proof. The fix: redeem only half, so the re-entry has shares to try to redeem and can only be stopped by the guard, and assert the exact guard error.

## Not covered

- No tests with rebasing tokens, or tokens that can blacklist or freeze the vault.
- Read-only reentrancy by integrators is not addressed.
- The fee timelock only protects depositors who notice. The `FeeProposed` event is the only warning, and nothing watches for it by default.
- Fee logic has only been exercised with a donation-style yield source. There is no real strategy, so losses and fee high-water marks are not modelled.
- A single owner key. For anything beyond a testnet it should be a multisig with a timelock.
- Slither default detectors only, no custom detectors.
- No formal verification and no external audit.
