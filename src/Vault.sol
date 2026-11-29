// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

// =====================================================================================
//  defi-vault
//  Written by Brian Obonyo (https://github.com/BrianObonyo)
//
//  READING GUIDE (top to bottom in this file)
//    1. State, events, errors      what the contract stores and how it reports problems
//    2. Slippage entry points      deposit/mint/withdraw/redeem with a price limit
//    3. Admin                      pause, deposit cap
//    4. Fee administration         propose -> wait -> execute (and the instant decrease)
//    5. ERC-4626 limits            how pause and the cap are enforced
//    6. Fee maths                  how fee shares are sized, and why previews stay accurate
//    7. Internals                  the shared deposit/withdraw paths and their safety checks
// =====================================================================================

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC4626} from "@openzeppelin/contracts/token/ERC20/extensions/ERC4626.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/// @title Vault
/// @author Brian Obonyo (https://github.com/BrianObonyo)
/// @notice A shared savings pool. Depositors put in one token and receive shares that track
///         their slice of the pool. Later they hand the shares back for their part of the
///         pool, including any yield it earned. Follows the ERC-4626 vault standard.
/// @dev Built on OpenZeppelin's ERC4626. What this contract adds on top:
///      - Inflation (first-depositor) attack protection: a decimals offset adds virtual shares
///        and virtual assets to the price maths, which makes manipulating the share price by
///        donating tokens unprofitable.
///      - Pausing blocks new deposits and mints only. Withdrawals always stay open, so a pause
///        can never trap user funds.
///      - Every deposit, mint, withdraw, redeem and fee operation runs under a reentrancy guard.
///      - Deposits that would mint zero shares revert, and deposits revert if the vault
///        receives a different amount than requested (fee-on-transfer tokens are rejected
///        instead of being silently mispriced).
///      - An optional performance fee (max 20%) charged only on yield, paid by minting shares
///        to a fee recipient. Pending fee shares are included in every price conversion, so
///        previews, max functions and slippage limits stay accurate between settlements.
///      - Fee changes that could hurt depositors are timelocked (2 days). Decreases are instant.
///      - Ownership transfers are two-step and renouncing ownership is disabled.
///      - Assumes a standard ERC-20 underlying. Rebasing tokens and tokens that can blacklist
///        the vault are not supported.
contract Vault is ERC4626, Ownable2Step, Pausable, ReentrancyGuard {
    // ---------------------------------------------------------------------
    // Constants
    // ---------------------------------------------------------------------

    /// @notice Upper bound for the deposit cap. Keeps share conversion maths far from uint256
    ///         overflow, so maxMint() can never revert, which ERC-4626 requires.
    uint256 public constant MAX_DEPOSIT_CAP = type(uint128).max;

    /// @notice Highest performance fee the owner can ever set, in basis points (20%).
    uint256 public constant MAX_FEE_BPS = 2_000;

    /// @notice How long a proposed fee change must wait before it can be executed. This is the
    ///         window depositors have to see the change coming and withdraw if they disagree.
    uint256 public constant FEE_CHANGE_DELAY = 2 days;

    /// @dev Basis point denominator: 10,000 bps = 100%.
    uint256 private constant BPS = 10_000;

    // ---------------------------------------------------------------------
    // State
    // ---------------------------------------------------------------------

    /// @notice A fee change waiting out its delay.
    /// @dev `executableAt == 0` means "no proposal". A real proposal always has a timestamp
    ///      far above zero, so zero is a safe marker.
    struct PendingFee {
        uint256 feeBps;
        address recipient;
        uint256 executableAt;
    }

    /// @notice Maximum total assets the vault accepts. Deposits that would push it past this revert.
    uint256 public depositCap;

    /// @notice Performance fee on yield, in basis points. Zero means no fee.
    uint256 public feeBps;

    /// @notice Receives the fee shares.
    address public feeRecipient;

    /// @notice Total assets at the last fee settlement. Only gains ABOVE this are charged, which
    ///         is how deposits (principal) are kept out of the fee.
    uint256 public lastTotalAssets;

    /// @notice The fee change currently waiting out its delay, if any.
    PendingFee public pendingFee;

    // ---------------------------------------------------------------------
    // Events
    // ---------------------------------------------------------------------

    event DepositCapUpdated(uint256 oldCap, uint256 newCap);

    /// @notice A new fee is waiting. It can be executed at `executableAt`.
    event FeeProposed(uint256 feeBps, address indexed recipient, uint256 executableAt);

    /// @notice The owner withdrew a pending proposal.
    event FeeProposalCancelled();

    /// @notice The active fee settings changed. Recipients are indexed so they can be filtered.
    event FeeUpdated(
        uint256 oldFeeBps,
        uint256 newFeeBps,
        address indexed oldRecipient,
        address indexed newRecipient
    );

    /// @notice Fee shares were minted to the recipient.
    event FeeAccrued(address indexed recipient, uint256 shares);

    // ---------------------------------------------------------------------
    // Errors
    // ---------------------------------------------------------------------

    error DepositCapTooHigh(uint256 cap, uint256 maxCap);
    error ZeroShares();
    error UnsupportedAsset(uint256 expectedReceived, uint256 actualReceived);
    error InsufficientShares(uint256 actual, uint256 minimum);
    error InsufficientAssets(uint256 actual, uint256 minimum);
    error ExcessiveAssets(uint256 actual, uint256 maximum);
    error ExcessiveShares(uint256 actual, uint256 maximum);
    error RenounceDisabled();
    error FeeTooHigh(uint256 feeBps, uint256 maxFeeBps);
    error ZeroFeeRecipient();
    error NoPendingFee();
    error FeeChangeNotReady(uint256 executableAt);
    error FeeNotDecreased(uint256 requested, uint256 current);

    /// @param asset_ The token the vault holds (must be a standard ERC-20).
    /// @param name_ Name of the share token.
    /// @param symbol_ Symbol of the share token.
    /// @param owner_ Address that controls pause, cap and fees.
    /// @param depositCap_ Initial maximum total assets, at most MAX_DEPOSIT_CAP.
    /// @dev The fee starts at zero. Turning it on later needs a proposal and the 2-day wait.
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
    //
    // ERC-4626 has no way to say "revert if the price moved against me". Between the moment
    // you preview a deposit and the moment it executes, someone can donate tokens or trade
    // ahead of you and change the share price. These wrappers add that limit.
    // ---------------------------------------------------------------------

    /// @notice Like deposit(), but reverts if fewer than `minShares` are minted.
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

    /// @notice Like mint(), but reverts if more than `maxAssets` are pulled from the caller.
    function mintWithMaxAssets(uint256 shares, address receiver, uint256 maxAssets)
        external
        returns (uint256 assets)
    {
        assets = mint(shares, receiver);
        if (assets > maxAssets) revert ExcessiveAssets(assets, maxAssets);
    }

    /// @notice Like withdraw(), but reverts if more than `maxShares` are burned.
    function withdrawWithMaxShares(
        uint256 assets,
        address receiver,
        address shareOwner,
        uint256 maxShares
    ) external returns (uint256 shares) {
        shares = withdraw(assets, receiver, shareOwner);
        if (shares > maxShares) revert ExcessiveShares(shares, maxShares);
    }

    // ---------------------------------------------------------------------
    // Admin: pause and cap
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
    ///         depositors; it only blocks new deposits until assets fall back under the cap.
    function setDepositCap(uint256 newCap) external onlyOwner {
        if (newCap > MAX_DEPOSIT_CAP) revert DepositCapTooHigh(newCap, MAX_DEPOSIT_CAP);
        emit DepositCapUpdated(depositCap, newCap);
        depositCap = newCap;
    }

    /// @notice Disabled. Renouncing ownership would permanently freeze pause, cap and fee
    ///         settings, so it is not allowed.
    function renounceOwnership() public view override onlyOwner {
        revert RenounceDisabled();
    }

    // ---------------------------------------------------------------------
    // Fee administration
    //
    // A fee change can hurt depositors (a higher rate, or a new recipient), so it has to be
    // announced first and wait FEE_CHANGE_DELAY before it takes effect. A change that can only
    // help depositors (a lower rate) skips the wait.
    // ---------------------------------------------------------------------

    /// @notice Announce a new fee rate and recipient. Nothing changes yet: it can be executed
    ///         once FEE_CHANGE_DELAY has passed. Proposing again replaces the earlier proposal
    ///         and restarts the wait.
    /// @param newFeeBps New fee in basis points, at most MAX_FEE_BPS. Zero turns the fee off.
    /// @param newRecipient Who receives the fee shares. Required if the fee is above zero.
    function proposeFee(uint256 newFeeBps, address newRecipient) external onlyOwner {
        if (newFeeBps > MAX_FEE_BPS) revert FeeTooHigh(newFeeBps, MAX_FEE_BPS);
        if (newFeeBps > 0 && newRecipient == address(0)) revert ZeroFeeRecipient();

        uint256 executableAt = block.timestamp + FEE_CHANGE_DELAY;
        pendingFee = PendingFee(newFeeBps, newRecipient, executableAt);
        emit FeeProposed(newFeeBps, newRecipient, executableAt);
    }

    /// @notice Apply the pending proposal once its delay has passed. Yield earned up to now is
    ///         settled at the OLD rate and recipient first, so a change never applies
    ///         retroactively.
    function executeFee() external onlyOwner nonReentrant {
        PendingFee memory proposal = pendingFee;
        if (proposal.executableAt == 0) revert NoPendingFee();

        // Comparing against block.timestamp is fine here: validators can nudge it by seconds,
        // while the delay is two days.
        // slither-disable-next-line timestamp
        if (block.timestamp < proposal.executableAt) {
            revert FeeChangeNotReady(proposal.executableAt);
        }

        // Clear the proposal first so it can never be executed twice.
        delete pendingFee;
        _applyFee(proposal.feeBps, proposal.recipient);
    }

    /// @notice Withdraw the pending proposal without applying it.
    function cancelFee() external onlyOwner {
        if (pendingFee.executableAt == 0) revert NoPendingFee();
        delete pendingFee;
        emit FeeProposalCancelled();
    }

    /// @notice Lower the fee immediately. No delay, because a lower fee can only help depositors.
    ///         The recipient stays the same. To raise the fee or change the recipient, use
    ///         proposeFee. A proposal that is already pending is left alone and can still be
    ///         executed later as proposed.
    function decreaseFee(uint256 newFeeBps) external onlyOwner nonReentrant {
        if (newFeeBps >= feeBps) revert FeeNotDecreased(newFeeBps, feeBps);
        _applyFee(newFeeBps, feeRecipient);
    }

    /// @notice Settle the fee now: mint any pending fee shares to the recipient and move the
    ///         baseline up. Anyone can call this. It never changes what anyone's shares are
    ///         worth, because pending fee shares are already counted in every price.
    /// @dev Must be under the reentrancy guard. If it could run in the middle of a deposit
    ///      (after the tokens arrive but before the shares are minted), it would see the
    ///      deposited principal as yield and charge a fee on it.
    function settleFee() external nonReentrant {
        _accrueFee();
    }

    // ---------------------------------------------------------------------
    // ERC-4626 limits
    //
    // ERC4626.deposit() and mint() revert when the amount is above maxDeposit() / maxMint(),
    // so returning 0 here is how pause and the cap are enforced.
    // ---------------------------------------------------------------------

    /// @inheritdoc ERC4626
    /// @dev Zero while paused or at the cap, otherwise the room left under the cap.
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
    // Fee maths
    // ---------------------------------------------------------------------

    /// @notice Fee shares that would be minted to the fee recipient if the fee were settled now.
    /// @dev The fee is `feeBps` of the assets gained since the last settlement:
    ///          feeAssets = (totalAssets - lastTotalAssets) * feeBps / 10,000
    ///      Those assets are paid in newly minted shares. The share count p is chosen so that
    ///      after minting, the recipient's stake is worth exactly `feeAssets`:
    ///          p * (A + 1) / (S + p + k) = f        solved for p gives
    ///          p = f * (S + k) / (A - f + 1)
    ///      where S is the share supply, A is total assets, k is the virtual-share offset
    ///      (10**6) and f is feeAssets. Rounds down, so the recipient is never paid more than
    ///      the exact fee.
    function pendingFeeShares() public view returns (uint256) {
        if (feeBps == 0 || feeRecipient == address(0)) return 0;

        uint256 assets = totalAssets();
        if (assets <= lastTotalAssets) return 0; // no gain since the last settlement

        uint256 feeAssets = Math.mulDiv(assets - lastTotalAssets, feeBps, BPS);
        return
            Math.mulDiv(feeAssets, totalSupply() + 10 ** _decimalsOffset(), assets - feeAssets + 1);
    }

    /// @dev Mints pending fee shares, then moves the baseline up to the current assets so the
    ///      same gain is never charged twice.
    function _accrueFee() internal {
        uint256 shares = pendingFeeShares();
        if (shares > 0) {
            _mint(feeRecipient, shares);
            emit FeeAccrued(feeRecipient, shares);
        }
        lastTotalAssets = totalAssets();
    }

    /// @dev Settles old gains at the old terms, then switches to the new ones. The settle comes
    ///      first on purpose: it is what stops a fee change from applying retroactively.
    function _applyFee(uint256 newFeeBps, address newRecipient) internal {
        _accrueFee();
        emit FeeUpdated(feeBps, newFeeBps, feeRecipient, newRecipient);
        feeBps = newFeeBps;
        feeRecipient = newRecipient;
    }

    /// @dev OpenZeppelin's conversion, with pending fee shares added to the supply. Because
    ///      every preview and limit goes through here, they all match what a deposit or
    ///      withdrawal actually gives after the fee is settled at the start of that call.
    function _convertToShares(uint256 assets, Math.Rounding rounding)
        internal
        view
        override
        returns (uint256)
    {
        return Math.mulDiv(
            assets,
            totalSupply() + pendingFeeShares() + 10 ** _decimalsOffset(),
            totalAssets() + 1,
            rounding
        );
    }

    /// @dev The matching conversion from shares to assets. See _convertToShares.
    function _convertToAssets(uint256 shares, Math.Rounding rounding)
        internal
        view
        override
        returns (uint256)
    {
        return Math.mulDiv(
            shares,
            totalAssets() + 1,
            totalSupply() + pendingFeeShares() + 10 ** _decimalsOffset(),
            rounding
        );
    }

    // ---------------------------------------------------------------------
    // Internals: the shared deposit and withdrawal paths
    // ---------------------------------------------------------------------

    /// @dev Shared by deposit() and mint(). Order of operations matters:
    ///      1. refuse a deposit that would mint nothing,
    ///      2. settle the fee, so the deposit is priced after fee dilution,
    ///      3. pull the tokens and mint the shares,
    ///      4. verify the vault received exactly what was requested,
    ///      5. move the fee baseline up, so the deposit is never treated as yield.
    function _deposit(address caller, address receiver, uint256 assets, uint256 shares)
        internal
        override
        nonReentrant
    {
        // `shares` is a computed argument, not an attacker-influenced balance, and comparing it
        // to zero is the point of this check, so the strict-equality warning does not apply.
        // slither-disable-next-line incorrect-equality
        if (shares == 0) revert ZeroShares();

        _accrueFee();

        IERC20 token = IERC20(asset());
        uint256 balanceBefore = token.balanceOf(address(this));
        super._deposit(caller, receiver, assets, shares);
        uint256 received = token.balanceOf(address(this)) - balanceBefore;
        if (received != assets) revert UnsupportedAsset(assets, received);

        lastTotalAssets = totalAssets();
    }

    /// @dev Shared by withdraw() and redeem(). Settles the fee first, then lets OpenZeppelin
    ///      burn the shares and send the tokens, then lowers the fee baseline to match the new
    ///      (smaller) pool. Without that last step the baseline would stay too high and the
    ///      next yield would go uncharged until the pool grew back past its old size.
    function _withdraw(
        address caller,
        address receiver,
        address shareOwner,
        uint256 assets,
        uint256 shares
    ) internal override nonReentrant {
        _accrueFee();
        super._withdraw(caller, receiver, shareOwner, assets, shares);
        lastTotalAssets = totalAssets();
    }

    /// @dev Virtual share offset of 10**6. This is the inflation-attack protection: it makes
    ///      the vault behave as if a large number of shares already existed, so an attacker's
    ///      donation is mostly absorbed instead of repricing the shares.
    function _decimalsOffset() internal pure override returns (uint8) {
        return 6;
    }
}
