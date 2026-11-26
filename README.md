# defi-vault-foundry (Decentralized Finance Vault)

A shared savings pool that runs on Ethereum.

People put tokens into the pool, get shares that track their slice of it, and cash those shares in later for their part of the pool plus whatever it earned. The pool is a smart contract, so the rules are enforced by code instead of a bank. It follows ERC-4626, the standard vault interface on Ethereum, which means other apps can plug into it.

Built with Solidity and Foundry. Status: in progress, and `TODO` marks what isn't done yet.

## Why I built it

Code that holds a shared pool of money has to be right before it ships, because a deployed contract can't be quietly patched. Vault bugs like share inflation, rounding errors and reentrancy have drained real funds. So most of this repo is testing and documentation rather than features: I wanted to show how I know the pool is safe, not just that it works.

## How the pool works

- **Deposit:** put in tokens, receive shares
- **Withdraw / redeem:** hand shares back, get tokens back
- **Yield:** when the pool earns, each share is worth more, so depositors earn without the share count changing
- **Safety rails:** owner-set deposit cap, emergency pause, and protection against the first-depositor attack (where an early depositor manipulates the share price to steal from later ones)
- **`MockStrategy`:** a simulated yield source so share price changes can be tested

## Testing

- **Unit tests:** each function, access control, edge cases (zero amounts, cap reached, paused)
- **Fuzz tests:** deposit/withdraw round trips and rounding across random inputs
- **Invariant tests:** rules that must hold after any sequence of actions, such as the pool always covering every outstanding share and no one redeeming more than they own
- **Static analysis:** Slither on every change, with findings triaged in `docs/FINDINGS.md`

Results: `TODO` (coverage, fuzz runs, invariant runs and depth)

## Security

- Threat model: [`docs/THREAT_MODEL.md`](docs/THREAT_MODEL.md) `TODO`
- Bugs found along the way and how I fixed them: [`docs/FINDINGS.md`](docs/FINDINGS.md) `TODO`

This code has not been audited. Don't use it with real funds.

## Structure

```
src/
  Vault.sol
  MockStrategy.sol
  MockToken.sol
test/
  Vault.t.sol
  Vault.fuzz.t.sol
  Vault.invariant.t.sol
script/
  Deploy.s.sol
docs/
  THREAT_MODEL.md
  FINDINGS.md
```

## Usage

Requires [Foundry](https://book.getfoundry.sh/getting-started/installation).

```bash
git clone https://github.com/BrianObonyo/defi-vault-foundry
cd defi-vault-foundry
forge install
forge build
forge test
```

```bash
forge test -vvv                         # verbose output
forge test --match-contract Invariant   # invariant tests only
forge coverage                          # coverage report
slither .                               # static analysis
```

## Deployment

Deployed to `TODO` (e.g. Base Sepolia) and verified on the block explorer.

| Contract | Address |
|---|---|
| Vault | `TODO` |
| MockToken | `TODO` |

## Limitations

- Yield is simulated, with no real strategy integration
- Single asset only
- The owner can pause and change the cap, which is a trust assumption
- Invariant testing gives confidence, not a formal proof
- `TODO` anything else I find

## Roadmap

- [ ] Core vault and unit tests
- [ ] Fuzz and invariant tests
- [ ] Slither triage and threat model
- [ ] Testnet deployment and verification
- [ ] Stretch: constant-product AMM with its own invariant suite

## Notes

`TODO` (what surprised me, what bug I nearly shipped, what I'd change)

## License

Apache License 2.0. See [LICENSE](LICENSE).
