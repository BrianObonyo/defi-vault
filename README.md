# defi-vault

A shared savings pool that runs on Ethereum.

People put tokens into the pool, get shares that track their slice of it, and cash those shares in later for their part of the pool plus whatever it earned. The pool is a smart contract, so the rules are enforced by code instead of a bank. It follows ERC-4626, the standard vault interface on Ethereum, which means other apps can plug into it.

Built with Solidity and Foundry on top of OpenZeppelin v5. Status: in progress, and `TODO` marks what isn't done yet.

Author: [Brian Obonyo](https://github.com/BrianObonyo)

## Why I built it

Code that holds a shared pool of money has to be right before it ships, because a deployed contract can't be quietly patched. Vault bugs like share inflation, rounding errors and reentrancy have drained real funds. So most of this repo is testing and documentation rather than features: I wanted to show how I know the pool is safe, not just that it works.

## How the pool works

- **Deposit:** put in tokens, receive shares.
- **Withdraw / redeem:** hand shares back, get tokens back.
- **Yield:** when the pool earns, each share is worth more, so depositors earn without the share count changing
- **Performance fee:** the owner can charge up to 20% of the yield, and only the yield, never deposits. It is taken by minting shares to a fee recipient, so no tokens ever leave the vault. Pending fee shares are built into every price calculation, so previews, limits and slippage checks stay accurate. Anything that could hurt depositors (a higher fee, a new recipient) must be announced with `proposeFee` and wait 2 days before `executeFee`, so depositors have time to leave, and the proposal expires 7 days after it becomes executable so an old announcement can't be sprung later. Lowering the fee is instant. Earlier yield always settles at the old rate, so a change is never applied retroactively
- **Deposit cap:** the owner sets a maximum for total assets in the pool. Deposits past it revert. The cap itself is bounded at `uint128` max so the share math can never overflow
- **Pause:** the owner can stop new deposits and mints. Withdrawals always stay open, so a pause can't trap anyone's funds
- **First-depositor protection:** the vault uses a decimals offset (virtual shares), which stops an early depositor from inflating the share price to steal from later ones. A test covers this, and it fails if the offset is removed
- **Zero-share protection:** a deposit that would mint no shares reverts instead of taking tokens for nothing
- **Slippage limits:** `depositWithMinShares`, `mintWithMaxAssets`, `withdrawWithMaxShares` and `redeemWithMinAssets` revert if the price moved against you, since ERC-4626 has no slippage argument of its own
- **Reentrancy guard:** every deposit, mint, withdraw and redeem is guarded, and tested against a hostile token that calls back mid-transfer
- **Unsupported tokens are rejected:** a fee-on-transfer token makes the deposit revert instead of silently diluting everyone
- **Rescue for stray tokens:** the owner can return tokens sent to the vault by mistake, but never the underlying asset. It checks the token address and then checks again after the transfer that total assets didn't drop, which stops tokens that have a second address for the same balance
- **Safer ownership:** two-step handover (`Ownable2Step`) and renouncing is disabled, so a typo can't lose control of the vault

## How it fits together

One picture of the whole vault: who does what, what gets checked, and where the money and shares move. Solid arrows are actions. Dotted arrows are indirect effects. Yellow boxes are checks, red boxes are reverts.

```mermaid
flowchart TB
    DEP(["Depositor"])
    OWN(["Owner"])
    ANY(["Anyone"])
    TREAS(["Fee recipient"])

    subgraph VAULT["Vault contract (ERC-4626)"]
        GUARD["Reentrancy guard wraps every deposit, mint, withdraw, redeem and fee operation"]

        subgraph DEPOSITPATH["Deposit and mint path"]
            P{"Paused?"}
            C{"Within deposit cap?"}
            Z{"Mints at least 1 share?"}
            FEE1["Settle pending fee: mint fee shares to recipient"]
            PULL["Pull tokens from depositor"]
            MINT["Mint shares"]
            F{"Vault received exactly the amount asked?"}
        end

        POOL[("Pool: all tokens held by the vault (totalAssets)")]
        PRICE["Share price = (totalAssets + 1) / (totalSupply + 10^6)"]

        subgraph WITHDRAWPATH["Withdraw and redeem path"]
            A{"Enough shares or allowance?"}
            FEE2["Settle pending fee: mint fee shares to recipient"]
            BURN["Burn shares"]
            SEND["Send tokens to receiver"]
        end

        subgraph ADMIN["Owner controls"]
            PAUSE["pause / unpause"]
            CAP["setDepositCap (max uint128)"]
            PROPOSE["proposeFee: announce a new rate or recipient (max 20%)"]
            EXEC["executeFee: only after the 2 day wait and within 7 days after that, settles old gains first"]
            DECR["decreaseFee: instant, can only lower the fee"]
            SETTLE["settleFee: anyone can trigger fee settlement"]
            RESCUE["rescueToken: return stray tokens, never the asset (re-checked after the transfer)"]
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
    Z -->|"Yes"| FEE1
    FEE1 --> PULL
    PULL -->|"tokens in"| POOL
    PULL --> MINT
    MINT --> F
    F -->|"No"| R5
    F -->|"Yes: 2. shares"| DEP

    DEP -->|"3. redeem or withdraw"| A
    A -->|"No"| R3
    A -->|"Yes"| FEE2
    FEE2 --> BURN
    BURN --> SEND
    POOL -->|"tokens out"| SEND
    SEND -->|"4. tokens (plus yield)"| DEP

    ANY -.->|"donation or yield: tokens sent directly"| POOL
    POOL -.->|"yield: price rises, fee takes its cut as shares"| PRICE
    PRICE -.->|"sets how many shares or tokens you get"| MINT
    PRICE -.->|"sets how many shares or tokens you get"| SEND

    OWN -->|"admin only"| PAUSE
    OWN -->|"admin only"| CAP
    OWN -->|"admin only"| PROPOSE
    PROPOSE -->|"wait 2 days"| EXEC
    OWN -->|"admin only"| DECR
    OWN -->|"admin only"| RESCUE
    ANY -->|"public"| SETTLE
    OWN -->|"admin only"| HAND
    FEE1 -.->|"fee shares"| TREAS
    FEE2 -.->|"fee shares"| TREAS
    EXEC -.->|"sets rate for"| FEE1
    EXEC -.->|"sets rate for"| FEE2
    DECR -.->|"lowers rate for"| FEE1
    DECR -.->|"lowers rate for"| FEE2
    SETTLE -.->|"mints pending fee shares"| TREAS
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
    class DEP,OWN,ANY,TREAS actor
    class NOTE,GUARD note
```

## Testing

- **Unit tests** (`test/Vault.t.sol`): deposit and redeem, yield, deposit cap, pause, access control, and the inflation attack
- **Hardening tests** (`test/Vault.hardening.t.sol`): two-step ownership, zero-share and slippage protection, reentrancy through a hostile token, and fee-on-transfer rejection. The hostile tokens live in `test/mocks/`
- **Fee tests** (`test/Vault.fees.t.sol`): the fee is taken on yield only, never on principal, never retroactively, previews match real results while a fee is pending, settling a fee never changes anyone's share value, plus a fuzz test that the recipient gets at most the exact fee
- **Fee timelock tests** (`test/Vault.timelock.t.sol`): a change can't be executed early, can only be executed once, re-proposing restarts the clock, an instant decrease can never raise the fee, only the owner can act, and a hostile token can't call `settleFee` in the middle of a deposit
- **Rescue tests** (`test/Vault.rescue.t.sol`): stray tokens come back, the asset never does (including donated asset and a dual-entry token whose second address passes the address check), and a hostile token can't re-enter during a rescue
- **ERC-4626 compliance** (`test/Vault.compliance.t.sol`): the independent [a16z property suite](https://github.com/a16z/erc4626-tests), which I did not write, run twice (fee off, and a 10% fee on) with zero rounding tolerance. It is a git submodule, not copied, because it is AGPL-3.0 and this repo is Apache-2.0
- **Fuzz tests** (`test/Vault.fuzz.t.sol`): deposit/redeem round trips, late-depositor behaviour, and `max*` functions never reverting, across random inputs
- **Invariant tests** (`test/Vault.invariant.t.sol`, handler in `test/handlers/`): random sequences of deposits, mints, withdrawals, redemptions, donations, cap changes, fee changes (raised through the real propose-wait-execute path) and pause toggles, checking that these always hold: accounting matches the tokens held, the vault is solvent (counting fee shares owed), share balances add up to total supply, the fee never exceeds its maximum, and the effective share price never decreases
- **Static analysis:** Slither 0.11.6 with default detectors reports 0 results. Two detector hits are annotated in the code with reasons, and one real finding was fixed (details in `docs/FINDINGS.md`)

Results: 163 tests passing (21 unit, 14 hardening, 21 fee, 34 fee timelock, 11 rescue, 3 fuzz at 1000 runs each, 6 invariants at 256 runs of depth 100 plus a call-count check that confirms every action actually executes, and 52 ERC-4626 compliance tests). I also ran the invariants at 1,000 runs of depth 150, the fuzz tests at 50,000 runs and the compliance suite at 10,000 runs per test, with no failures in the vault. Coverage is 100% on `src/` (lines, statements, branches, functions).

I also checked the tests by breaking the code on purpose. Flipping redeem rounding made two invariants fail, removing each hardening feature made at least one test fail, and breakages of the fee, timelock, expiry and rescue code were each caught (37 in total). One of them initially slipped through, which exposed a missing test that I then added. The invariant suite also found a rounding effect in the fee that I had not predicted; both are written up in `docs/FINDINGS.md`, along with the bug hunt that found a missing proposal expiry and a fee-recipient edge case.

## Security

- Threat model: [`docs/THREAT_MODEL.md`](docs/THREAT_MODEL.md)
- Bugs found along the way and how I fixed them: [`docs/FINDINGS.md`](docs/FINDINGS.md)

This code has not been audited. Don't use it with real funds.

## Structure

```
src/
  Vault.sol            # ERC-4626 vault: timelocked fee, cap, pause, guards, slippage entry points
  MockToken.sol        # test token with an open mint (testnet use only)
test/
  Vault.t.sol
  Vault.hardening.t.sol
  Vault.fees.t.sol
  Vault.timelock.t.sol
  Vault.rescue.t.sol
  Vault.compliance.t.sol
  Vault.fuzz.t.sol
  Vault.invariant.t.sol
  handlers/VaultHandler.sol
  mocks/ReentrantToken.sol
  mocks/FeeOnTransferToken.sol
  mocks/DualEntryToken.sol
  mocks/ComplianceToken.sol
script/
  Deploy.s.sol
  Demo.s.sol
docs/
  DEPLOYMENT.md
  FINDINGS.md
  THREAT_MODEL.md
.env.example          # template for deployment settings (the real .env is gitignored)
.github/workflows/
  test.yml             # build and test on every push and PR
```

## Usage

Requires [Foundry](https://book.getfoundry.sh/getting-started/installation).

```bash
git clone --recurse-submodules https://github.com/BrianObonyo/defi-vault
cd defi-vault
forge build
forge test
```

The dependencies live in `lib/` as git submodules. If you are setting the repo up from scratch instead of cloning it:

```bash
forge install foundry-rs/forge-std OpenZeppelin/openzeppelin-contracts@v5.1.0 a16z/erc4626-tests@v0.1.1
```

```bash
forge test -vvv                         # verbose output
forge coverage                          # coverage report
forge fmt --check                       # formatting check
```

## Deployment

Not deployed to a public testnet yet. The deploy and demo scripts have been rehearsed end to end on a local chain, including the fee timelock and its expiry against a real chain clock. The step-by-step guide for Base Sepolia is in [`docs/DEPLOYMENT.md`](docs/DEPLOYMENT.md).

Once deployed, the contracts will be verified on the block explorer:

| Contract | Address |
|---|---|
| Vault | `TODO` |
| MockToken | `TODO` |

## Limitations

- Yield is simulated by sending tokens straight to the vault, with no real strategy integration. Losses and high-water-mark fees are not modelled
- Single asset. Standard ERC-20s only: rebasing tokens and tokens that can blacklist the vault are not supported and not tested
- The owner can pause deposits, change the cap, and propose fee changes, which is a trust assumption. The 2-day fee delay only helps depositors who notice: the `FeeProposed` event is the only warning, so someone has to watch for it. For anything beyond a testnet the owner should be a multisig
- The effective share price can dip by at most one fee share's worth when a fee rounding boundary is crossed (see `docs/FINDINGS.md`)
- Testing gives confidence, not a formal proof
- `TODO` anything else I find

## Roadmap

- [x] Core vault and unit tests
- [x] Fuzz and invariant tests
- [x] Slither and coverage
- [x] Threat model
- [x] Hardening: reentrancy guard, fee-on-transfer rejection, zero-share and slippage protection, two-step ownership
- [x] Performance fee with fee-aware previews and slippage variants for all four flows
- [x] Timelocked fee changes with an instant decrease and a proposal expiry
- [x] Independent ERC-4626 compliance suite and a bug hunt (heavy fuzzing, manual review)
- [x] `rescueToken` with a dual-entry-token defense
- [ ] Testnet deployment and verification
- [ ] Stretch: constant-product AMM with its own invariant suite

## Notes

`TODO` (what surprised me, what bug I nearly shipped, what I'd change)

## License

Apache License 2.0. See [LICENSE](LICENSE).
