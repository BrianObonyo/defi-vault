# Threat model

Scope: `src/Vault.sol`. `src/MockToken.sol` is a test token with an open mint and is out of scope. It must never be used on a network where the token has value.

This is my own analysis, not an audit. "Tested" means a test in this repo exercises it. "Reasoned" means I argued it from the code or the ERC-4626 spec but haven't written a test, and I say so.

## What is being protected

1. **Depositors' tokens.** Nobody should be able to take more than their share.
2. **Share accounting.** Shares must always be backed by assets at a fair price.
3. **Ability to withdraw.** Users must be able to get their money out at any time.

## Who can do what

| Actor | Can | Cannot |
|---|---|---|
| Depositor | deposit, mint, withdraw, redeem, approve a spender for their shares | touch anyone else's shares without allowance |
| Owner | pause and unpause deposits, set the deposit cap, transfer or renounce ownership | move assets, mint shares, block withdrawals, change share price math |
| Anyone | send tokens directly to the vault (a donation) | take anything back out |
| Underlying token | whatever its own code allows | n/a (trusted, see below) |

The owner has no function that moves the vault's assets. That is by design and can be verified by reading `Vault.sol`.

## Trust assumptions

- The underlying token is a standard ERC-20: no fee-on-transfer, no rebasing, no transfer hooks, no blacklist or freeze that could target the vault.
- The owner key is not malicious. A compromised owner can still only pause deposits or change the cap, so the damage is limited (see T5).
- OpenZeppelin v5.1.0 `ERC4626`, `ERC20`, `Ownable` and `Pausable` behave as documented.

## Threats

| # | Threat | Mitigation | Evidence | Residual risk |
|---|---|---|---|---|
| T1 | **First-depositor share inflation.** Attacker deposits 1 wei, donates a large amount to inflate the share price, and a victim's deposit rounds down to near-zero shares. | `_decimalsOffset()` returns 6, adding virtual shares and assets to the price math. | Tested: `test_InflationAttackIsUnprofitable` (attacker loses, victim loses under 0.1%). Fails with offset 0. | The virtual holder absorbs part of any donation, so the victim can lose a small fraction. Bounded by the 0.1% in the test, but not zero. |
| T2 | **Rounding exploitation.** Repeated deposit/withdraw cycles that skim value through favorable rounding. | OpenZeppelin rounds in the vault's favor on every path. | Tested: fuzz round trip (`out <= in`, at most 1 wei lost), invariant `SharePriceNeverDecreases`, and a mutation check where flipping redeem rounding made two invariants fail. | Dust-level losses of 1 wei per round trip for users. |
| T3 | **Direct donation / accounting drift.** Tokens sent straight to the vault break the share math. | `totalAssets()` is the vault's actual token balance, so donations raise the share price for everyone instead of corrupting accounting. | Tested: invariants `TotalAssetsEqualsTokenBalance` and `AssetAccountingBalances` with donations in the action mix. | Anyone integrating the share price as an oracle can have it moved within one transaction by a donation. Don't use it as a price source. |
| T4 | **Reentrancy.** A token callback re-enters the vault mid-deposit or mid-withdraw. | OpenZeppelin orders deposits as transfer-in then mint, and withdrawals as burn then transfer-out. No ETH is handled. | Reasoned from the code. **Not tested** with a hostile token. | If the underlying has transfer hooks (ERC-777 style), this protection is not established. That is why it is excluded by the trust assumptions. No `ReentrancyGuard` is used. |
| T5 | **Malicious or compromised owner.** | The owner can only pause deposits and set the cap. No asset-moving or share-minting powers. | Tested: `test_OnlyOwnerCanPause`, `test_OnlyOwnerCanUnpause`, `test_OnlyOwnerCanSetCap`. | Owner can stop new deposits or set the cap to 0. Existing depositors are unaffected. Single-step `Ownable`: transferring to a wrong address loses control, and `renounceOwnership` permanently freezes the pause and cap settings. |
| T6 | **Pause traps funds.** | Pause only zeroes `maxDeposit` and `maxMint`. Withdrawals are never gated. | Tested: `test_PauseDoesNotBlockWithdrawals`. | None identified. |
| T7 | **Cap used to lock users in, or to break integrators.** | Lowering the cap never affects withdrawals. The cap is bounded at `uint128` max after a real bug was found where `maxMint` overflowed and reverted at a `uint256` cap. | Tested: `test_LoweringCapDoesNotAffectWithdrawals`, `test_SetCapAboveMaxReverts`, `test_MaxMintDoesNotRevertAtMaxCap`, `testFuzz_MaxFunctionsNeverRevert`. See `docs/FINDINGS.md`. | None identified. |
| T8 | **Non-standard underlying token** (fee-on-transfer, rebasing, blacklistable). | None. Unsupported by design. | n/a | A fee-on-transfer token would make the vault receive less than the shares it mints against, diluting everyone. A token that can blacklist the vault could block withdrawals. Reasoned, not tested. Only deploy against standard tokens. |
| T9 | **Front-running a deposit.** An attacker moves the share price just before a deposit lands. | Partly T1's offset. | Tested only for the donation case in T1. | The ERC-4626 interface has no minimum-shares argument, so a depositor can't set slippage on-chain. Integrators should compare against `previewDeposit`. A tiny deposit after a very large donation could mint 0 shares: reasoned, not tested. |
| T10 | **Cap-filling griefing.** An attacker deposits up to the cap so others can't. | None needed. | n/a | Costs the attacker locked capital, and they can withdraw any time. Temporary at worst. |

## Out of scope

- Any use with real funds. The code is unaudited.
- Upgrades: the vault is not upgradeable and has no proxy.
- Frontends, off-chain components, and key management.
- Chain-level risks (reorgs, sequencer downtime on an L2, chain halts).
- Gas griefing and MEV beyond the sandwich discussion in T9.

## What would raise confidence next

- A hostile-token test (reentrancy hook and fee-on-transfer) to turn T4 and T8 from reasoned into tested.
- A test for the zero-shares case in T9.
- Switching to `Ownable2Step` to close the wrong-address risk in T5.
- An independent review.
