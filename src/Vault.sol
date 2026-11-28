// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC4626} from "@openzeppelin/contracts/token/ERC20/extensions/ERC4626.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/// @title Vault
/// @notice ERC-4626 vault: a shared pool of one token. Depositors receive shares that track their
///         slice of the pool and redeem them later for their part of the assets.
/// @dev Built on OpenZeppelin's ERC4626.
///      - Inflation (first-depositor) attack mitigation: a decimals offset adds virtual shares and
///        virtual assets to the share price math, which makes donation-based price manipulation
///        unprofitable.
///      - Pausing blocks new deposits and mints only. Withdrawals and redemptions always stay open,
///        so a pause can never trap user funds.
///      - Every deposit, mint, withdraw and redeem runs under a reentrancy guard.
///      - Deposits that would mint zero shares revert, and deposits revert if the vault receives a
///        different amount than requested (fee-on-transfer tokens are rejected, not mispriced).
///      - Ownership transfers are two-step and renouncing ownership is disabled.
///      - Assumes a standard ERC-20 underlying. Rebasing tokens and tokens that can blacklist the
///        vault are not supported.
contract Vault is ERC4626, Ownable2Step, Pausable, ReentrancyGuard {
    /// @notice Upper bound for the deposit cap. Keeps share conversion math far from uint256
    ///         overflow, so maxMint() can never revert as ERC-4626 requires.
    uint256 public constant MAX_DEPOSIT_CAP = type(uint128).max;

    /// @notice Maximum total assets the vault accepts. Deposits that would push it past this revert.
    uint256 public depositCap;

    event DepositCapUpdated(uint256 oldCap, uint256 newCap);

    error DepositCapTooHigh(uint256 cap, uint256 maxCap);
    error ZeroShares();
    error UnsupportedAsset(uint256 expectedReceived, uint256 actualReceived);
    error InsufficientShares(uint256 actual, uint256 minimum);
    error InsufficientAssets(uint256 actual, uint256 minimum);
    error RenounceDisabled();

    constructor(
        IERC20 asset_,
        string memory name_,
        string memory symbol_,
        address owner_,
        uint256 depositCap_
    ) ERC20(name_, symbol_) ERC4626(asset_) Ownable(owner_) {
        if (depositCap_ > MAX_DEPOSIT_CAP) {
            revert DepositCapTooHigh(depositCap_, MAX_DEPOSIT_CAP);
        }
        depositCap = depositCap_;
        emit DepositCapUpdated(0, depositCap_);
    }

    // ---------------------------------------------------------------------
    // Slippage-protected entry points
    // ---------------------------------------------------------------------

    /// @notice Like deposit(), but reverts if fewer than `minShares` are minted. ERC-4626 has no
    ///         slippage argument, so this protects against the share price moving before inclusion.
    function depositWithMinShares(uint256 assets, address receiver, uint256 minShares)
        external
        returns (uint256 shares)
    {
        shares = deposit(assets, receiver);
        if (shares < minShares) revert InsufficientShares(shares, minShares);
    }

    /// @notice Like redeem(), but reverts if fewer than `minAssets` are paid out.
    function redeemWithMinAssets(
        uint256 shares,
        address receiver,
        address shareOwner,
        uint256 minAssets
    ) external returns (uint256 assets) {
        assets = redeem(shares, receiver, shareOwner);
        if (assets < minAssets) revert InsufficientAssets(assets, minAssets);
    }

    // ---------------------------------------------------------------------
    // Admin
    // ---------------------------------------------------------------------

    /// @notice Stop accepting new deposits and mints. Withdrawals stay open.
    function pause() external onlyOwner {
        _pause();
    }

    /// @notice Resume deposits and mints.
    function unpause() external onlyOwner {
        _unpause();
    }

    /// @notice Change the deposit cap. Lowering it below current assets does not affect existing
    ///         depositors; it only blocks new deposits until assets fall under the cap.
    function setDepositCap(uint256 newCap) external onlyOwner {
        if (newCap > MAX_DEPOSIT_CAP) revert DepositCapTooHigh(newCap, MAX_DEPOSIT_CAP);
        emit DepositCapUpdated(depositCap, newCap);
        depositCap = newCap;
    }

    /// @notice Disabled. Renouncing would permanently freeze pause and cap settings.
    function renounceOwnership() public view override onlyOwner {
        revert RenounceDisabled();
    }

    // ---------------------------------------------------------------------
    // ERC-4626 limits
    // ---------------------------------------------------------------------

    /// @inheritdoc ERC4626
    /// @dev ERC4626's deposit() reverts if assets > maxDeposit(), so returning 0 while paused or
    ///      at the cap is what enforces both rules.
    function maxDeposit(address) public view override returns (uint256) {
        if (paused()) return 0;
        uint256 assets = totalAssets();
        return assets >= depositCap ? 0 : depositCap - assets;
    }

    /// @inheritdoc ERC4626
    /// @dev Rounds down, so previewMint(maxMint) never needs more assets than maxDeposit.
    function maxMint(address receiver) public view override returns (uint256) {
        return convertToShares(maxDeposit(receiver));
    }

    // ---------------------------------------------------------------------
    // Internals
    // ---------------------------------------------------------------------

    /// @dev Shared by deposit() and mint().
    function _deposit(address caller, address receiver, uint256 assets, uint256 shares)
        internal
        override
        nonReentrant
    {
        // `shares` is a computed argument, not an attacker-influenced balance, and comparing it
        // to zero is the point of this check, so the strict-equality warning does not apply.
        // slither-disable-next-line incorrect-equality
        if (shares == 0) revert ZeroShares();

        IERC20 token = IERC20(asset());
        uint256 balanceBefore = token.balanceOf(address(this));
        super._deposit(caller, receiver, assets, shares);
        uint256 received = token.balanceOf(address(this)) - balanceBefore;
        if (received != assets) revert UnsupportedAsset(assets, received);
    }

    /// @dev Shared by withdraw() and redeem().
    function _withdraw(
        address caller,
        address receiver,
        address shareOwner,
        uint256 assets,
        uint256 shares
    ) internal override nonReentrant {
        super._withdraw(caller, receiver, shareOwner, assets, shares);
    }

    /// @dev Virtual share offset (10 ** 6). See the contract-level note on inflation attacks.
    function _decimalsOffset() internal pure override returns (uint8) {
        return 6;
    }
}
