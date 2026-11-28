// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {Vault} from "../../src/Vault.sol";
import {MockToken} from "../../src/MockToken.sol";

/// @dev Drives the vault with random but valid actions during invariant runs and keeps ghost
///      variables (independent bookkeeping) that the invariants compare against the vault.
contract VaultHandler is Test {
    uint256 internal constant OFFSET = 1e6; // 10 ** Vault._decimalsOffset()

    Vault public immutable vault;
    MockToken public immutable token;
    address public immutable owner;
    address public immutable treasury;

    address[] public actors;

    uint256 public ghostDeposited;
    uint256 public ghostWithdrawn;
    uint256 public ghostDonated;
    bool public priceDecreased;

    mapping(bytes32 => uint256) public calls;

    constructor(Vault vault_, MockToken token_, address owner_, uint256 actorCount) {
        vault = vault_;
        token = token_;
        owner = owner_;
        treasury = makeAddr("treasury");

        for (uint256 i = 0; i < actorCount; i++) {
            address actor = makeAddr(string.concat("actor", vm.toString(i)));
            actors.push(actor);
            token.mint(actor, 1e24);
            vm.prank(actor);
            token.approve(address(vault), type(uint256).max);
        }
    }

    function actorsLength() external view returns (uint256) {
        return actors.length;
    }

    /// Effective share price is (totalAssets + 1) / (supply + pendingFeeShares + 10**offset). It
    /// counts fee shares that are owed but not minted yet, so settling a fee must not move it, and
    /// rounding always favors the vault, so no action may ever lower it.
    ///
    /// One exception, found by this very invariant: fee shares are whole numbers rounded down, so
    /// when a fee is active an action can release the recipient's rounding slack and mint one extra
    /// fee share. That can lower the effective price by at most one share's worth. We allow exactly
    /// one share of slack when a fee is active, and none when it is not. See docs/FINDINGS.md.
    modifier trackPrice() {
        uint256 a0 = vault.totalAssets();
        uint256 s0 = vault.totalSupply() + vault.pendingFeeShares();
        bool feeOn = vault.feeBps() > 0;
        _;
        feeOn = feeOn || vault.feeBps() > 0;
        uint256 a1 = vault.totalAssets();
        uint256 s1 = vault.totalSupply() + vault.pendingFeeShares();
        uint256 slack = feeOn ? 1 : 0;
        if ((a1 + 1) * (s0 + OFFSET) < (a0 + 1) * (s1 + OFFSET - slack)) priceDecreased = true;
    }

    function deposit(uint256 actorSeed, uint256 amount) external trackPrice {
        address actor = actors[actorSeed % actors.length];
        amount = bound(amount, 0, _min(token.balanceOf(actor), vault.maxDeposit(actor)));
        if (amount == 0 || vault.previewDeposit(amount) == 0) return; // zero-share deposits revert

        vm.prank(actor);
        vault.deposit(amount, actor);
        ghostDeposited += amount;
        calls["deposit"]++;
    }

    function mint(uint256 actorSeed, uint256 shares) external trackPrice {
        address actor = actors[actorSeed % actors.length];
        uint256 affordable = vault.convertToShares(token.balanceOf(actor));
        shares = bound(shares, 0, _min(vault.maxMint(actor), affordable));
        if (shares == 0) return;

        vm.prank(actor);
        uint256 assets = vault.mint(shares, actor);
        ghostDeposited += assets;
        calls["mint"]++;
    }

    function withdraw(uint256 actorSeed, uint256 assets) external trackPrice {
        address actor = actors[actorSeed % actors.length];
        assets = bound(assets, 0, vault.maxWithdraw(actor));
        if (assets == 0) return;

        vm.prank(actor);
        vault.withdraw(assets, actor, actor);
        ghostWithdrawn += assets;
        calls["withdraw"]++;
    }

    function redeem(uint256 actorSeed, uint256 shares) external trackPrice {
        address actor = actors[actorSeed % actors.length];
        shares = bound(shares, 0, vault.maxRedeem(actor));
        if (shares == 0) return;

        vm.prank(actor);
        uint256 assets = vault.redeem(shares, actor, actor);
        ghostWithdrawn += assets;
        calls["redeem"]++;
    }

    /// Yield, or a donation attack: tokens sent straight to the vault.
    function donate(uint256 amount) external trackPrice {
        amount = bound(amount, 0, 1e24);
        token.mint(address(vault), amount);
        ghostDonated += amount;
        calls["donate"]++;
    }

    function setCap(uint256 newCap) external {
        newCap = bound(newCap, 0, 1e27);
        vm.prank(owner);
        vault.setDepositCap(newCap);
        calls["setCap"]++;
    }

    /// Owner changes the fee rate at random. Past yield must settle at the old rate without
    /// moving the effective share price.
    function setFee(uint256 newFeeBps) external trackPrice {
        newFeeBps = bound(newFeeBps, 0, vault.MAX_FEE_BPS());
        vm.prank(owner);
        vault.setFee(newFeeBps, treasury);
        calls["setFee"]++;
    }

    function togglePause() external {
        // Read state BEFORE pranking: vm.prank only applies to the very next call.
        bool isPaused = vault.paused();
        vm.prank(owner);
        if (isPaused) vault.unpause();
        else vault.pause();
        calls["togglePause"]++;
    }

    function _min(uint256 a, uint256 b) internal pure returns (uint256) {
        return a < b ? a : b;
    }
}
