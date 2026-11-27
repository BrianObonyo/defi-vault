# Findings

What I found while building and testing the vault, including the mistakes in my own test code. Written as I went, not cleaned up afterwards.

## Tool runs

| Tool | Result |
|---|---|
| `forge test` | 30 tests passing (21 unit, 3 fuzz at 1000 runs, 5 invariants + a call-count check at 256 runs, depth 100) |
| `forge coverage` | 100% lines, statements, branches and functions on `src/` |
| Slither 0.11.6 (default detectors, `lib/` excluded) | 0 results |

Slither reporting nothing is expected for a thin layer on top of OpenZeppelin. It means the default detectors found no known patterns. It does not mean the contract is safe.

## Contract findings

### 1. `maxMint()` reverted with a very large deposit cap (Low, fixed)

**What:** ERC-4626 says `maxMint` must never revert. With `depositCap = type(uint256).max`, `maxMint` called `convertToShares` on a near-`uint256.max` amount, multiplied it by the virtual share offset, and overflowed.

**Impact:** Owner-configured only, not user-exploitable. But any integrator calling `maxMint` would get a revert, which breaks the standard's guarantee.

**How I found it:** Reviewing the ERC-4626 requirements against my overrides, then confirming with a throwaway test that reproduced the panic.

**Fix:** `MAX_DEPOSIT_CAP = type(uint128).max`. The constructor and `setDepositCap` revert with `DepositCapTooHigh` above it. At that bound the share math can't overflow.

**Tests added:** `test_SetCapAboveMaxReverts`, `test_ConstructorRejectsCapAboveMax`, `test_MaxMintDoesNotRevertAtMaxCap`, and `testFuzz_MaxFunctionsNeverRevert` (random caps, deposits and donations).

## Design decisions

### Pause blocks deposits only, never withdrawals

A pause that also froze withdrawals could trap everyone's funds if the owner key were lost or compromised. So `maxDeposit` and `maxMint` return 0 while paused, and withdrawals stay open. Tested in `test_PauseDoesNotBlockWithdrawals`.

### Inflation attack protection comes from a decimals offset

`_decimalsOffset()` returns 6, which adds virtual shares and assets to the price math. `test_InflationAttackIsUnprofitable` runs the classic attack (1 wei deposit, large donation, victim deposits). With the offset the attacker loses money and the victim loses under 0.1%. With the offset set to 0 the same test fails: the victim gets back about 6.67 of every 10 tokens deposited. So the test is meaningful.

## Checks on my own tests

### Mutation check on the invariants

I deliberately made `previewRedeem` round up, in the user's favor. Two invariants failed (solvency and share price never decreases). I then reverted the change. This is how I know the invariants can actually catch a rounding bug.

### Test-code bugs (not contract bugs)

- **`vm.prank` consumed by the wrong call.** `vm.prank` only applies to the very next call. In my pause handler, a `vault.paused()` read ran first and used up the prank, so every pause attempt reverted as unauthorized and pausing was never really tested. The per-action call table showed 100% reverts for that action, which is how I caught it. I hit the same mistake twice more with `vault.MAX_DEPOSIT_CAP()` inside expression arguments. Rule now: read values into locals before pranking.
- **Underflow in the accounting invariant.** I wrote deposits minus withdrawals plus donations, which underflows once yield is withdrawn. The correct order is deposits plus donations minus withdrawals.

## Not covered

- No tests against hostile or non-standard tokens (reentrancy hooks, fee-on-transfer, rebasing). The vault assumes a standard ERC-20.
- Single-owner `Ownable`, not two-step. A wrong address in `transferOwnership` would lose control of pause and cap.
- Slither default detectors only, no custom detectors.
- No formal verification and no external audit.
