# defi-vault

A shared savings pool that runs on Ethereum.

People put tokens into the pool, get shares that track their slice of it, and cash those shares in later for their part of the pool plus whatever it earned. The pool is a smart contract, so the rules are enforced by code instead of a bank. It follows ERC-4626, the standard vault interface on Ethereum, which means other apps can plug into it.

Built with Solidity and Foundry on top of OpenZeppelin v5. Status: in progress, and `TODO` marks what isn't done yet.

## Why I built it

Code that holds a shared pool of money has to be right before it ships, because a deployed contract can't be quietly patched. Vault bugs like share inflation, rounding errors and reentrancy have drained real funds. So most of this repo is testing and documentation rather than features: I wanted to show how I know the pool is safe, not just that it works.

## How the pool works

- **Deposit:** put in tokens, receive shares
- **Withdraw / redeem:** hand shares back, get tokens back
- **Yield:** when the pool earns, each share is worth more, so depositors earn without the share count changing
- **Deposit cap:** the owner sets a maximum for total assets in the pool. Deposits past it revert. The cap itself is bounded at `uint128` max so the share math can never overflow
- **Pause:** the owner can stop new deposits and mints. Withdrawals always stay open, so a pause can't trap anyone's funds
- **First-depositor protection:** the vault uses a decimals offset (virtual shares), which stops an early depositor from inflating the share price to steal from later ones. A test covers this, and it fails if the offset is removed

## Testing

- **Unit tests** (`test/Vault.t.sol`): deposit and redeem, yield, deposit cap, pause, access control, and the inflation attack
- **Fuzz tests** (`test/Vault.fuzz.t.sol`): deposit/redeem round trips and late-depositor behaviour across random inputs
- **Invariant tests** (`test/Vault.invariant.t.sol`, handler in `test/handlers/`): random sequences of deposits, mints, withdrawals, redemptions, donations, cap changes and pause toggles, checking that these always hold: accounting matches the tokens held, the vault is solvent, share balances add up to total supply, and the share price never decreases
- **Static analysis:** Slither 0.11.6 with default detectors reports 0 results (details and limits in `docs/FINDINGS.md`)

Results: 30 tests passing (21 unit, 3 fuzz at 1000 runs each, 5 invariants at 256 runs of depth 100, plus a call-count check that confirms every action actually executes). Coverage is 100% on `src/` (lines, statements, branches, functions). I also checked the invariants by deliberately breaking the vault's redeem rounding: two invariants failed, as they should.

## Security

- Threat model: [`docs/THREAT_MODEL.md`](docs/THREAT_MODEL.md)
- Bugs found along the way and how I fixed them: [`docs/FINDINGS.md`](docs/FINDINGS.md)

This code has not been audited. Don't use it with real funds.

## Structure

```
src/
  Vault.sol        # ERC-4626 vault with deposit cap and pause
  MockToken.sol    # test token with an open mint (testnet use only)
test/
  Vault.t.sol
  Vault.fuzz.t.sol
  Vault.invariant.t.sol
  handlers/VaultHandler.sol
script/
  Deploy.s.sol
docs/
  FINDINGS.md
  THREAT_MODEL.md
.github/workflows/
  test.yml         # build and test on every push and PR
```

## Usage

Requires [Foundry](https://book.getfoundry.sh/getting-started/installation).

```bash
git clone https://github.com/BrianObonyo/defi-vault
cd defi-vault
forge install --shallow --no-git foundry-rs/forge-std@v1.9.6
forge install --shallow --no-git OpenZeppelin/openzeppelin-contracts@v5.0.2
forge build
forge test
```

```bash
forge test -vvv                         # verbose output
forge coverage                          # coverage report
forge fmt --check                       # formatting check
```

## Deployment

Deployed to `TODO` (e.g. Base Sepolia) and verified on the block explorer.

| Contract | Address |
|---|---|
| Vault | `TODO` |
| MockToken | `TODO` |

## Limitations

- Yield is simulated by sending tokens straight to the vault, with no real strategy integration
- Single asset, and it assumes a standard ERC-20 (no fee-on-transfer, rebasing, or transfer hooks)
- The owner can pause deposits and change the cap, which is a trust assumption. Ownership is single-step `Ownable`, not two-step
- Testing gives confidence, not a formal proof
- `TODO` anything else I find

## Roadmap

- [x] Core vault and unit tests
- [x] Fuzz tests
- [x] Invariant tests
- [x] Slither and coverage
- [x] Threat model
- [ ] Testnet deployment and verification
- [ ] Stretch: constant-product AMM with its own invariant suite

## Notes

`TODO` (what surprised me, what bug I nearly shipped, what I'd change)

## License

Apache License 2.0. See [LICENSE](LICENSE).
