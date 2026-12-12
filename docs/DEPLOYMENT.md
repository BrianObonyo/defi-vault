# Deployment guide

How to deploy `defi-vault` to a test network and leave a verifiable trail of real transactions.

Written by Brian Obonyo (https://github.com/BrianObonyo).

> **Testnet only.** `MockToken` has an open mint and the vault is unaudited. Never use either with real funds.

## What has and hasn't been verified

| Step | Status |
|---|---|
| `Deploy.s.sol` and `Demo.s.sol` end to end | Rehearsed on a local anvil chain (section 1): deploy, deposit with a slippage limit, redeem half, then state read back independently with `cast` |
| Fee timelock and proposal expiry against a real chain clock | Rehearsed on anvil with time travel: executing early reverts, executing after 2 days succeeds, executing 9 days later reverts as expired |
| Deploying to Base Sepolia | **Not yet done.** It needs a funded wallet |
| Explorer verification command | **Not tested by me.** The flags follow the current Etherscan V2 approach (see section 3), but check the output |
| Faucet availability | Changes often. Try another provider if one is down |

## 1. Rehearse locally first (free, no wallet needed)

Open two terminals in the repo folder.

Terminal 1, a local test chain:
```bash
anvil
```

Terminal 2, using anvil's built-in **public** test key (it holds no real value, and everyone knows it, so never use it anywhere real):
```bash
export RPC_URL=http://127.0.0.1:8545
export KEY=0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80

forge script script/Deploy.s.sol --rpc-url $RPC_URL --private-key $KEY --broadcast
# copy the two printed addresses, then:
export TOKEN=0x...   # MockToken address
export VAULT=0x...   # Vault address
forge script script/Demo.s.sol --rpc-url $RPC_URL --private-key $KEY --broadcast
```

Expected demo output for the default 100 tokens: 100 tokens deposited, `1e26` shares received, half the shares redeemed for 50 tokens back, vault `totalAssets` 50 tokens.

**Why 1e26 shares for 100 tokens?** The vault protects against share-inflation attacks with a 6-digit decimals offset, so the share token has 24 decimals (18 + 6). The number looks huge but is correct: 100 tokens at 24 decimals is `1e26`.

## 2. Deploy to Base Sepolia

Network facts: chain ID `84532`, public RPC `https://sepolia.base.org`, explorer `https://sepolia.basescan.org`.

**Safety:** use a brand-new wallet that only ever holds test funds. Never paste a private key, a password, or your API key into a chat, an issue, or a commit.

1. **Create an encrypted keystore account.** Make a fresh account (MetaMask's "add account" works), then import its key interactively so it is stored encrypted and never appears in a command or file:
   ```bash
   cast wallet import deployer --interactive
   cast wallet address --account deployer
   ```
2. **Get test ETH** from a Base Sepolia faucet (Base's docs list current providers, including the Coinbase Developer Platform faucet). Then check it arrived:
   ```bash
   cast balance $(cast wallet address --account deployer) --rpc-url https://sepolia.base.org --ether
   ```
3. **Create `.env`** from the template and fill it in. `.env` is gitignored.
   ```bash
   cp .env.example .env
   # edit .env, then:
   source .env
   ```
4. **Dry run**, which spends nothing:
   ```bash
   forge script script/Deploy.s.sol --rpc-url $RPC_URL --account deployer
   ```
5. **Deploy**, and verify the source on the explorer in the same command:
   ```bash
   forge script script/Deploy.s.sol \
     --rpc-url $RPC_URL --account deployer --broadcast --slow \
     --verify --verifier etherscan \
     --verifier-url "https://api.etherscan.io/v2/api?chainid=84532" \
     --etherscan-api-key $ETHERSCAN_API_KEY
   ```
   The script prints the `MockToken` and `Vault` addresses. Put them in `.env` as `TOKEN` and `VAULT`.
6. **Run the demo** to put real activity on chain:
   ```bash
   source .env
   forge script script/Demo.s.sol --rpc-url $RPC_URL --account deployer --broadcast --slow
   ```

## 3. If verification fails

The deploy can succeed even when verification doesn't. Retry on its own, with the constructor arguments:
```bash
forge verify-contract $VAULT src/Vault.sol:Vault \
  --chain 84532 --verifier etherscan \
  --verifier-url "https://api.etherscan.io/v2/api?chainid=84532" \
  --etherscan-api-key $ETHERSCAN_API_KEY \
  --constructor-args $(cast abi-encode "constructor(address,string,string,address,uint256)" \
      $TOKEN "Vault Share" "vMOCK" $(cast wallet address --account deployer) 1000000000000000000000000) \
  --watch

forge verify-contract $TOKEN src/MockToken.sol:MockToken \
  --chain 84532 --verifier etherscan \
  --verifier-url "https://api.etherscan.io/v2/api?chainid=84532" \
  --etherscan-api-key $ETHERSCAN_API_KEY \
  --constructor-args $(cast abi-encode "constructor(string,string)" "Mock Token" "MOCK") \
  --watch
```
If the explorer route keeps failing, `--verifier sourcify` is an alternative. The cap in the example is the script's default of 1,000,000e18; change it if you set `DEPOSIT_CAP`.

## 4. After deploying

1. Fill the addresses into the README's Deployment table, linked as `https://sepolia.basescan.org/address/<address>`.
2. Link the demo transactions from the explorer (the deposit and the redeem). A reviewer can open them and see real activity.
3. Tick the roadmap item.

## 5. Notes

- **The fee starts at zero.** Turning it on needs `proposeFee`, a 2-day wait, then `executeFee`. For a testnet demo you can leave it off, or run the real flow and wait. Locally you can skip the wait with `cast rpc evm_increaseTime 172801` followed by `cast rpc evm_mine`.
- **The owner is the deployer.** Ownership transfer is two-step (`transferOwnership`, then the new owner calls `acceptOwnership`).
- **Re-running Deploy creates a new vault.** Contracts can't be redeployed in place. Record the addresses of the one you keep.
