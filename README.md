# defi-vault-foundry

A shared savings pool that runs on Ethereum, built in Solidity and tested hard to show it's safe.

> **Status:** in progress. Items marked `TODO` get filled in with real results as I finish them. Nothing is claimed until it's done.

## What is this, in plain words?

Imagine a shared piggy bank. Many people drop tokens into one pool. Each person gets **shares**, like tickets that say "I own this much of the pool." When they want out, they hand back their shares and get their part of the pool, plus any yield the pool earned.

That's a **vault**. This one follows the **ERC-4626** standard, the common blueprint for vaults on Ethereum, so other apps know how to talk to it.

## Why does this project exist?

On a blockchain there is no "undo." If vault code has a bug, someone can drain the pool and the money is gone. Real DeFi vaults have lost millions this way.

So the goal here is not just "a vault that works." It's **a vault plus proof that it's hard to break.**

## What it does

- Deposit tokens and receive shares
- Redeem shares to get tokens back (plus yield)
- Blocks the "first depositor" trick, a known attack where someone manipulates the share price to steal from later users
- Deposit limit and an emergency pause (controlled by the owner)
- A fake yield source (`MockStrategy`) so I can test what happens when the pool earns money

## How I try to break it (the testing)

| Test type | What it means | What it checks |
|---|---|---|
| Unit tests | Normal "does it work?" checks | Each function behaves correctly, including edge cases like zero deposits or a full pool |
| Fuzz tests | Throw thousands of random inputs at it | Deposit then withdraw always returns the right amount, even with weird numbers |
| Invariant tests | Rules that must **always** be true, then try to break them | The pool can never owe more than it holds. Nobody can withdraw more than they own. |
| Slither | An automatic scanner that hunts for known bug patterns | Any warnings get reviewed and explained |

**Results:** `TODO` (coverage %, number of fuzz and invariant runs)

## Security

- **Threat model** (how an attacker might go after it and how I stopped them): [`docs/THREAT_MODEL.md`](docs/THREAT_MODEL.md) `TODO`
- **Bugs I found and fixed along the way:** [`docs/FINDINGS.md`](docs/FINDINGS.md) `TODO`

> **This code is not audited. It's a learning and portfolio project. Do not use it with real money.**

## Project structure

```
src/
  Vault.sol             # the vault itself
  MockStrategy.sol      # fake yield source, for testing only
  MockToken.sol         # test token
test/
  Vault.t.sol           # unit tests
  Vault.fuzz.t.sol      # fuzz tests
  Vault.invariant.t.sol # invariant tests
script/
  Deploy.s.sol          # deployment script
docs/
  THREAT_MODEL.md
  FINDINGS.md
```

## Run it yourself

You need [Foundry](https://book.getfoundry.sh/getting-started/installation) installed.

```bash
git clone https://github.com/BrianObonyo/defi-vault-foundry
cd defi-vault-foundry
forge install
forge build
forge test
```

Handy extras:

```bash
forge test -vvv                         # show detailed output
forge test --match-contract Invariant   # run only the invariant tests
forge coverage                          # see how much code the tests cover
slither .                               # run the bug scanner
```

## Live deployment

Deployed on `TODO` (e.g. Base Sepolia, a test network with fake money). Contracts are verified on the block explorer so anyone can read the code.

| Contract | Address |
|---|---|
| Vault | `TODO` |
| MockToken | `TODO` |

## Known limits (being honest)

- The yield is simulated, not from a real lending protocol
- Only one token type is supported
- The owner can pause and set the deposit limit, which is a trust trade-off
- Tests give strong confidence, not mathematical proof
- `TODO` add anything I discover while building

## Roadmap

- [ ] Core vault and unit tests
- [ ] Fuzz and invariant tests
- [ ] Slither review and threat model
- [ ] Testnet deployment and verification
- [ ] Stretch goal: a token-swap pool (AMM) with its own tests

## What I learned

`TODO` (2-3 honest paragraphs: what surprised me, what bug I almost shipped, what I'd do differently)

## License

Licensed under the [Apache License 2.0](LICENSE).
