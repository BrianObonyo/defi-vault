# Findings

What I found while building and testing the vault, including the mistakes in my own test code. Written as I went, not cleaned up afterwards.

## Tool runs

| Tool | Result |
|---|---|
| `forge test` | 43 tests passing: 21 unit, 13 hardening, 3 fuzz (1000 runs each), and the invariant suite (5 invariants + a call-count check, 256 runs, depth 100) |
| `forge coverage` | 100% lines, statements, branches and functions on `src/` |
| Slither 0.11.6 (default detectors, `lib/` excluded) | 0 results. One false positive was annotated in the code (see below) |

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

For each feature I also removed it from the contract and confirmed at least one test failed, then restored it.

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

### Test-code bugs (not contract bugs)

- **`vm.prank` consumed by the wrong call.** `vm.prank` only applies to the very next call. In my pause handler, a `vault.paused()` read ran first and used up the prank, so every pause attempt reverted as unauthorized and pausing was never really tested. The per-action call table showed 100% reverts for that action, which is how I caught it. I hit the same mistake twice more with `vault.MAX_DEPOSIT_CAP()` inside expression arguments. Rule now: read values into locals before pranking.
- **Underflow in the accounting invariant.** I wrote deposits minus withdrawals plus donations, which underflows once yield is withdrawn. The correct order is deposits plus donations minus withdrawals.
- **A reentrancy test that didn't test the guard.** My first redeem reentrancy test had the attacker redeem all of their shares, so the re-entrant call failed with `ExceededMaxRedeem` before ever reaching the guard. It passed the intent but not the proof. The fix: redeem only half, so the re-entry has shares to try to redeem and can only be stopped by the guard, and assert the exact guard error.

## Not covered

- No tests with rebasing tokens, or tokens that can blacklist or freeze the vault.
- Read-only reentrancy by integrators is not addressed.
- No slippage-protected variants of `mint` and `withdraw`.
- A single owner key. For anything beyond a testnet it should be a multisig with a timelock.
- Slither default detectors only, no custom detectors.
- No formal verification and no external audit.
