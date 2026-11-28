# Threat model

Scope: `src/Vault.sol`. `src/MockToken.sol` is a test token with an open mint and is out of scope. It must never be used on a network where the token has value.

This is my own analysis, not an audit. "Tested" means a test in this repo exercises it, and for the hardening features I also removed the feature to confirm a test fails. "Reasoned" means I argued it from the code or the ERC-4626 spec but haven't written a test, and I say so.

## What is being protected

1. **Depositors' tokens.** Nobody should be able to take more than their share.
2. **Share accounting.** Shares must always be backed by assets at a fair price.
3. **Ability to withdraw.** Users must be able to get their money out at any time.

## Who can do what

| Actor | Can | Cannot |
|---|---|---|
| Depositor | deposit, mint, withdraw, redeem, approve a spender for their shares | touch anyone else's shares without allowance |
| Owner | pause and unpause deposits, set the deposit cap, start a two-step ownership transfer | move assets, mint shares, block withdrawals, change share price math, renounce ownership |
| Anyone | send tokens directly to the vault (a donation) | take anything back out |
| Underlying token | whatever its own code allows | n/a (trusted within the limits below) |

The owner has no function that moves the vault's assets. That is by design and can be verified by reading `Vault.sol`.

## Trust assumptions

- The underlying token is a standard ERC-20 with no rebasing and no blacklist or freeze that could target the vault. Fee-on-transfer tokens are rejected by the vault (T8), and transfer hooks are covered by the reentrancy guard (T4).
- The owner key is not malicious. A compromised owner can still only pause deposits or change the cap, so the damage is limited (T5).
- OpenZeppelin v5.1.0 `ERC4626`, `ERC20`, `Ownable2Step`, `Pausable` and `ReentrancyGuard` behave as documented.

## Threats

| # | Threat | Mitigation | Evidence | Residual risk |
|---|---|---|---|---|
| T1 | **First-depositor share inflation.** Attacker deposits 1 wei, donates a large amount to inflate the share price, and a victim's deposit rounds down to near-zero shares. | `_decimalsOffset()` returns 6, adding virtual shares and assets to the price math. Deposits that would mint zero shares revert (T9). | Tested: `test_InflationAttackIsUnprofitable` (attacker loses, victim loses under 0.1%). Fails with offset 0. | The virtual holder absorbs part of any donation, so the victim can lose a small fraction. Bounded by the 0.1% in the test, but not zero. |
| T2 | **Rounding exploitation.** Repeated deposit/withdraw cycles that skim value through favorable rounding. | OpenZeppelin rounds in the vault's favor on every path. | Tested: fuzz round trip (`out <= in`, at most 1 wei lost), invariant `SharePriceNeverDecreases`, and a mutation check where flipping redeem rounding made two invariants fail. | Dust-level losses of 1 wei per round trip for users. |
| T3 | **Direct donation / accounting drift.** Tokens sent straight to the vault break the share math. | `totalAssets()` is the vault's actual token balance, so donations raise the share price for everyone instead of corrupting accounting. | Tested: invariants `TotalAssetsEqualsTokenBalance` and `AssetAccountingBalances` with donations in the action mix. | Anyone integrating the share price as an oracle can have it moved within one transaction by a donation. Don't use it as a price source. |
| T4 | **Reentrancy.** A token callback re-enters the vault mid-deposit or mid-withdraw. | `nonReentrant` on the shared `_deposit` and `_withdraw` internals, which covers deposit, mint, withdraw and redeem. OpenZeppelin's transfer-then-mint and burn-then-transfer ordering is a second layer. | Tested with a hostile token that calls back mid-transfer: `test_ReentrancyDuringDepositIsBlocked` and `test_ReentrancyDuringRedeemIsBlocked`. Both assert the failure is the guard's own error. Removing the guard from either path makes them fail. | The guard is per vault and doesn't cover view functions. An integrator that reads this vault's share price in the middle of its own callback could see a transient state (read-only reentrancy). Reasoned, not tested. |
| T5 | **Malicious or compromised owner, or lost ownership.** | The owner can only pause deposits and set the cap, with no asset-moving or share-minting powers. Ownership uses `Ownable2Step`, so a transfer to a wrong address never takes effect until that address accepts. `renounceOwnership` is disabled so pause and cap can't be frozen. | Tested: `test_OnlyOwnerCanPause`, `test_OnlyOwnerCanUnpause`, `test_OnlyOwnerCanSetCap`, `test_OwnershipTransferNeedsAcceptance`, `test_OnlyPendingOwnerCanAccept`, `test_TransferToWrongAddressIsRecoverable`, `test_OldOwnerLosesPowersAfterHandover`, `test_RenounceOwnershipIsDisabled`. | Owner can still stop new deposits or set the cap to 0. Existing depositors are unaffected. A single key is still a single point of failure: for real use the owner should be a multisig, ideally behind a timelock. |
| T6 | **Pause traps funds.** | Pause only zeroes `maxDeposit` and `maxMint`. Withdrawals are never gated. | Tested: `test_PauseDoesNotBlockWithdrawals`. | None identified. |
| T7 | **Cap used to lock users in, or to break integrators.** | Lowering the cap never affects withdrawals. The cap is bounded at `uint128` max after a real bug was found where `maxMint` overflowed and reverted at a `uint256` cap. | Tested: `test_LoweringCapDoesNotAffectWithdrawals`, `test_SetCapAboveMaxReverts`, `test_MaxMintDoesNotRevertAtMaxCap`, `testFuzz_MaxFunctionsNeverRevert`. See `docs/FINDINGS.md`. | None identified. |
| T8 | **Non-standard underlying token.** A fee-on-transfer token makes the vault receive less than the shares it mints against, diluting everyone. | Every deposit compares the vault's balance before and after and reverts with `UnsupportedAsset` if the amount received differs from the amount requested. | Tested with a 1% fee token: `test_FeeOnTransferDepositReverts`. Removing the check makes it fail. | Still unsupported and untested: rebasing tokens (balances change outside transfers) and tokens that can blacklist or freeze the vault, which could block withdrawals. A token that charges a fee only on outgoing transfers would not be caught by the deposit check (reasoned). Only deploy against standard tokens. |
| T9 | **Front-running or price movement around a deposit,** and dust deposits that mint nothing. | Deposits that would mint zero shares revert with `ZeroShares`. `depositWithMinShares` and `redeemWithMinAssets` revert if the result is below the caller's minimum. | Tested: `test_DepositThatMintsZeroSharesReverts`, `test_MintOfZeroSharesReverts`, `test_DepositWithMinSharesRevertsWhenPriceMovesAgainstDepositor`, `test_RedeemWithMinAssets`. Removing either check makes the matching test fail. | The plain ERC-4626 `deposit` and `redeem` still have no slippage argument, so protection only applies to callers who use the new functions. `mint` and `withdraw` have no protected variants. |
| T10 | **Cap-filling griefing.** An attacker deposits up to the cap so others can't. | None needed. | n/a | Costs the attacker locked capital, and they can withdraw any time. Temporary at worst. |

## Out of scope

- Any use with real funds. The code is unaudited.
- Upgrades: the vault is not upgradeable and has no proxy.
- Frontends, off-chain components, and key management.
- Chain-level risks (reorgs, sequencer downtime on an L2, chain halts).
- Gas griefing and MEV beyond the sandwich discussion in T9.

## What would raise confidence next

- Tests for rebasing and blacklisting tokens (T8).
- Slippage-protected variants for `mint` and `withdraw` (T9).
- A multisig and timelock owner for any deployment beyond a testnet (T5).
- A test or documented warning for read-only reentrancy by integrators (T4).
- An independent review.
