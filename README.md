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
- **Zero-share protection:** a deposit that would mint no shares reverts instead of taking tokens for nothing
- **Slippage limits:** `depositWithMinShares` and `redeemWithMinAssets` revert if the price moved against you, since ERC-4626 has no slippage argument of its own
- **Reentrancy guard:** every deposit, mint, withdraw and redeem is guarded, and tested against a hostile token that calls back mid-transfer
- **Unsupported tokens are rejected:** a fee-on-transfer token makes the deposit revert instead of silently diluting everyone
- **Safer ownership:** two-step handover (`Ownable2Step`) and renouncing is disabled, so a typo can't lose control of the vault

## How it fits together

One picture of the whole vault: who does what, what gets checked, and where the money and shares move. Solid arrows are actions. Dotted arrows are indirect effects. Yellow boxes are checks, red boxes are reverts.

```mermaid
flowchart TB
    DEP(["Depositor"])
    OWN(["Owner"])
    ANY(["Anyone"])

    subgraph VAULT["Vault contract (ERC-4626)"]
        GUARD["Reentrancy guard wraps every deposit, mint, withdraw and redeem"]

        subgraph DEPOSITPATH["Deposit and mint path"]
            P{"Paused?"}
            C{"Within deposit cap?"}
            Z{"Mints at least 1 share?"}
            PULL["Pull tokens from depositor"]
            MINT["Mint shares"]
            F{"Vault received exactly the amount asked?"}
        end

        POOL[("Pool: all tokens held by the vault (totalAssets)")]
        PRICE["Share price = (totalAssets + 1) / (totalSupply + 10^6)"]

        subgraph WITHDRAWPATH["Withdraw and redeem path"]
            A{"Enough shares or allowance?"}
            BURN["Burn shares"]
            SEND["Send tokens to receiver"]
        end

        subgraph ADMIN["Owner controls"]
            PAUSE["pause / unpause"]
            CAP["setDepositCap (max uint128)"]
            HAND["transferOwnership, then new owner must acceptOwnership (renounce disabled)"]
        end
    end

    R1["Revert"]
    R2["Revert"]
    R3["Revert"]
    R4["Revert: ZeroShares"]
    R5["Revert: fee-on-transfer token rejected"]
    NOTE["Withdrawals never check pause or cap, so funds can never be trapped"]

    DEP -->|"1. deposit or mint"| P
    P -->|"Yes"| R1
    P -->|"No"| C
    C -->|"No"| R2
    C -->|"Yes"| Z
    Z -->|"No"| R4
    Z -->|"Yes"| PULL
    PULL -->|"tokens in"| POOL
    PULL --> MINT
    MINT --> F
    F -->|"No"| R5
    F -->|"Yes: 2. shares"| DEP

    DEP -->|"3. redeem or withdraw"| A
    A -->|"No"| R3
    A -->|"Yes"| BURN
    BURN --> SEND
    POOL -->|"tokens out"| SEND
    SEND -->|"4. tokens (plus yield)"| DEP

    ANY -.->|"donation or yield: tokens sent directly"| POOL
    POOL -.->|"more assets, same shares: price rises"| PRICE
    PRICE -.->|"sets how many shares or tokens you get"| MINT
    PRICE -.->|"sets how many shares or tokens you get"| SEND

    OWN -->|"admin only"| PAUSE
    OWN -->|"admin only"| CAP
    OWN -->|"admin only"| HAND
    PAUSE -.->|"blocks"| P
    CAP -.->|"limits"| C
    NOTE -.-> A
    GUARD -.-> P
    GUARD -.-> A

    classDef check fill:#fff4c2,stroke:#b58900,color:#000
    classDef revert fill:#fde0e0,stroke:#c0392b,color:#000
    classDef actor fill:#dbeafe,stroke:#2563eb,color:#000
    classDef note fill:#e8f5e9,stroke:#2e7d32,color:#000
    class P,C,Z,F,A check
    class R1,R2,R3,R4,R5 revert
    class DEP,OWN,ANY actor
    class NOTE,GUARD note
```

## Testing

- **Unit tests** (`test/Vault.t.sol`): deposit and redeem, yield, deposit cap, pause, access control, and the inflation attack
- **Hardening tests** (`test/Vault.hardening.t.sol`): two-step ownership, zero-share and slippage protection, reentrancy through a hostile token, and fee-on-transfer rejection. The hostile tokens live in `test/mocks/`
- **Fuzz tests** (`test/Vault.fuzz.t.sol`): deposit/redeem round trips, late-depositor behaviour, and `max*` functions never reverting, across random inputs
- **Invariant tests** (`test/Vault.invariant.t.sol`, handler in `test/handlers/`): random sequences of deposits, mints, withdrawals, redemptions, donations, cap changes and pause toggles, checking that these always hold: accounting matches the tokens held, the vault is solvent, share balances add up to total supply, and the share price never decreases
- **Static analysis:** Slither 0.11.6 with default detectors reports 0 results. One false positive is annotated in the code (details in `docs/FINDINGS.md`)

Results: 43 tests passing (21 unit, 13 hardening, 3 fuzz at 1000 runs each, 5 invariants at 256 runs of depth 100, plus a call-count check that confirms every action actually executes). Coverage is 100% on `src/` (lines, statements, branches, functions).

I also checked the tests by breaking the code on purpose: flipping redeem rounding made two invariants fail, and removing each hardening feature in turn made at least one test fail.

## Security

- Threat model: [`docs/THREAT_MODEL.md`](docs/THREAT_MODEL.md)
- Bugs found along the way and how I fixed them: [`docs/FINDINGS.md`](docs/FINDINGS.md)

This code has not been audited. Don't use it with real funds.

## Structure

```
src/
  Vault.sol            # ERC-4626 vault: cap, pause, guards, slippage entry points
  MockToken.sol        # test token with an open mint (testnet use only)
test/
  Vault.t.sol
  Vault.hardening.t.sol
  Vault.fuzz.t.sol
  Vault.invariant.t.sol
  handlers/VaultHandler.sol
  mocks/ReentrantToken.sol
  mocks/FeeOnTransferToken.sol
script/
  Deploy.s.sol
docs/
  FINDINGS.md
  THREAT_MODEL.md
.github/workflows/
  test.yml             # build and test on every push and PR
```

## Usage

Requires [Foundry](https://book.getfoundry.sh/getting-started/installation).

```bash
git clone --recurse-submodules https://github.com/BrianObonyo/defi-vault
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
- Single asset. Standard ERC-20s only: rebasing tokens and tokens that can blacklist the vault are not supported and not tested
- The owner can pause deposits and change the cap, which is a trust assumption. For anything beyond a testnet the owner should be a multisig behind a timelock
- `mint` and `withdraw` have no slippage-protected variants
- Testing gives confidence, not a formal proof
- `TODO` anything else I find

## Roadmap

- [x] Core vault and unit tests
- [x] Fuzz and invariant tests
- [x] Slither and coverage
- [x] Threat model
- [x] Hardening: reentrancy guard, fee-on-transfer rejection, zero-share and slippage protection, two-step ownership
- [ ] Testnet deployment and verification
- [ ] Stretch: constant-product AMM with its own invariant suite

## Notes

`TODO` (what surprised me, what bug I nearly shipped, what I'd change)

## License

Apache License 2.0. See [LICENSE](LICENSE).
