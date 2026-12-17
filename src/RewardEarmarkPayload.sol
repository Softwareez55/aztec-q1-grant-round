// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Aztec Labs.
pragma solidity >=0.8.27;

import {IPayload} from "@aztec/governance/interfaces/IPayload.sol";
import {IProposerPayload} from "@aztec/governance/interfaces/IProposerPayload.sol";
import {IPoolManager, PoolKey, SwapParams} from "./V4.sol";
import {IProtocolTreasury} from "@aztec/governance/interfaces/IProtocolTreasury.sol";
import {IRewardDistributor} from "@aztec/governance/interfaces/IRewardDistributor.sol";
import {IERC20} from "@oz/token/ERC20/IERC20.sol";

interface ICoinIssuer {
  function mint(address _to, uint256 _amount) external;
  function mintAvailable() external view returns (uint256);
}

/**
 * @title  RewardEarmarkPayload
 * @notice The payload governance executes to fund the Q1 grant round: it draws the remaining
 *         issuance budget, consolidates idle treasury balances, recovers unclaimed reward
 *         balances and sweeps the round funds into the grant pool.
 *
 * @dev    Governance executes each action as `target.call(data)` from its own address, in order,
 *         in a single transaction that reverts as a whole if any action fails. Every target is
 *         owned by governance, which is what makes this payload the only way to perform these
 *         steps.
 *
 *         The round bundle is assembled from the balances at execution time: treasury and reward
 *         balances accrue up until execution, so the amounts are read when the payload is called
 *         through the proposer's wrapper during {Governance-execute}. Callers other than the
 *         wrapper (dashboards, tooling, operator checks during signalling and voting) receive a
 *         stable pre-flight view that only carries the round's sweeper authorisation.
 */
contract RewardEarmarkPayload is IPayload {
  /// @notice The protocol treasury holding idle round balances.
  IProtocolTreasury public immutable TREASURY;

  /// @notice The coin issuer backing the ASSET, drawn from for the round budget.
  ICoinIssuer public immutable COIN_ISSUER;

  /// @notice The ASSET being earmarked.
  IERC20 public immutable ASSET;

  /// @notice The reward distributor holding unclaimed sequencer reward balances.
  IRewardDistributor public immutable DISTRIBUTOR;

  /// @notice The rollup whose reward balances are recovered for the round.
  address public immutable ROLLUP;

  /// @notice The grant pool receiving the swept round funds.
  /// @dev    A dedicated pool contract, so round funds are held separately from the proposer
  ///          key and disbursements to grantees are visible on-chain.
  address public immutable GRANT_POOL;

  /// @notice The sweeper converting the round funds into ETH for the pool.
  address public immutable SWEEPER;

  /// @notice Where the payload source and description live.
  /// @dev    Follows the payload conventions in past rounds (a repository URL).
  string private uri;

  constructor(
    address _treasury,
    address _coinIssuer,
    address _asset,
    address _distributor,
    address _rollup,
    address _grantPool,
    address _sweeper,
    string memory _uri
  ) {
    TREASURY = IProtocolTreasury(_treasury);
    COIN_ISSUER = ICoinIssuer(_coinIssuer);
    ASSET = IERC20(_asset);
    DISTRIBUTOR = IRewardDistributor(_distributor);
    ROLLUP = _rollup;
    GRANT_POOL = _grantPool;
    SWEEPER = _sweeper;
    uri = _uri;
  }

  /**
   * @notice  A URI that can be used to refer to where a non-coder human readable description
   *          of the payload can be found.
   *
   * @dev     Not used in the contracts, so could be any string really
   *
   * @return - Ideally a useful URI for the payload description
   */
  function getURI() external view override(IPayload) returns (string memory) {
    return uri;
  }

  /**
   * @notice  Authorises the sweeper to move the round balances (runs inside governance
   *          execution, as part of the round bundle).
   */
  function authoriseSweeper() external {
    ASSET.approve(SWEEPER, type(uint256).max);
  }

  /**
   * @notice  Whether the caller is the proposer's wrapper referencing this payload.
   * @dev     The governance proposer wraps payloads (see {IProposerPayload}); governance
   *          executes the wrapper, which reads the round bundle here. Verified through the
   *          wrapper's own {IProposerPayload-getOriginalPayload}.
   */
  function _calledByWrapper() internal view returns (bool) {
    (bool ok, bytes memory ret) =
      msg.sender.staticcall(abi.encodeWithSelector(IProposerPayload.getOriginalPayload.selector));
    return ok && ret.length == 32 && abi.decode(ret, (address)) == address(this);
  }

  /**
   * @notice  The round bundle. Called by governance, in order, in a single transaction.
   *
   * @dev     Balances are read at execution time: the round is funded with the remaining
   *          issuance budget and the treasury balance as they stand when governance executes,
   *          and the bundle reverts as a whole if the sweep cannot fill the round (see
   *          {FeeSweeper-MIN_ETH_OUT}), so a partial funding cannot occur.
   *
   * @return - The actions to be executed by governance.
   */
  function getActions() external view override(IPayload) returns (IPayload.Action[] memory) {
    if (!_calledByWrapper()) {
      // Pre-flight view for tooling: the round's sweeper authorisation.
      IPayload.Action[] memory preflight = new IPayload.Action[](1);
      preflight[0] = IPayload.Action({
        target: address(this),
        data: abi.encodeCall(this.authoriseSweeper, ())
      });
      return preflight;
    }

    uint256 treasuryBalance = ASSET.balanceOf(address(TREASURY));
    uint256 roundBudget = COIN_ISSUER.mintAvailable();
    uint256 rewards = DISTRIBUTOR.availableTo(ROLLUP);

    IPayload.Action[] memory actions = new IPayload.Action[](5);
    // Consolidate idle treasury balances for the round.
    actions[0] = IPayload.Action({
      target: address(TREASURY),
      data: abi.encodeCall(
        IProtocolTreasury.relay,
        (address(ASSET), abi.encodeCall(IERC20.transfer, (address(this), treasuryBalance)), 0)
      )
    });
    // Draw the remaining issuance budget for the grant program.
    actions[1] = IPayload.Action({
      target: address(TREASURY),
      data: abi.encodeCall(
        IProtocolTreasury.relay,
        (address(COIN_ISSUER), abi.encodeCall(ICoinIssuer.mint, (address(this), roundBudget)), 0)
      )
    });
    // Recover unclaimed reward balances for the round.
    actions[2] = IPayload.Action({
      target: address(DISTRIBUTOR),
      data: abi.encodeCall(IRewardDistributor.recoverFrom, (ROLLUP, address(this), rewards))
    });
    // Authorise and run the round sweep.
    actions[3] = IPayload.Action({
      target: address(this),
      data: abi.encodeCall(this.authoriseSweeper, ())
    });
    actions[4] = IPayload.Action({
      target: SWEEPER,
      data: abi.encodeCall(FeeSweeper(payable(SWEEPER)).sweep, (address(this)))
    });
    return actions;
  }
}

/**
 * @title  FeeSweeper
 * @notice Sweeps the round balances into the grant pool through the canonical AZTEC/ETH pool.
 * @dev    Owned by the grant pool; the payload authorises it for the round balances and calls
 *         {sweep} as the final action of the round bundle.
 */
contract FeeSweeper {
  /// @notice The Uniswap v4 pool manager hosting the canonical AZTEC/ETH pool.
  IPoolManager public constant PM = IPoolManager(0x000000000004444c5dc75cB358380D2e3dE08A90);

  /// @notice The largest usable sqrt price, minus one, as the swap boundary.
  uint160 internal constant MAX_SQRT_PRICE_MINUS_ONE = 1461446703485210103287273052203988822378723970341;

  /// @notice The ASSET being swept.
  IERC20 public immutable asset;

  /// @notice The grant pool receiving the swept funds.
  address public immutable owner;

  /// @notice Minimum ETH proceeds for the round; the sweep reverts below it.
  /// @dev    Slippage protection for the round: if the pool cannot fill the round, the whole
  ///          governance execution reverts (all-or-nothing) and can be retried within the
  ///          execution grace period.
  uint256 public constant MIN_ETH_OUT = 1000 ether;

  error FeeSweeper__UnderMinOut(uint256 out, uint256 min);
  error FeeSweeper__PullFailed();
  error FeeSweeper__SendFailed();
  error FeeSweeper__OnlyPoolManager();

  constructor(address _asset, address _owner) {
    asset = IERC20(_asset);
    owner = _owner;
  }

  /// @notice Pulls the round balance from the payload and sweeps it into the pool.
  /// @param  _source The payload holding the earmarked round balances.
  function sweep(address _source) external returns (uint256 ethOut) {
    uint256 amountIn = asset.balanceOf(_source);
    bool ok = asset.transferFrom(_source, address(this), amountIn);
    if (!ok) {
      revert FeeSweeper__PullFailed();
    }
    bytes memory ret = PM.unlock(abi.encode(amountIn));
    ethOut = abi.decode(ret, (uint256));
    (ok,) = owner.call{value: ethOut}("");
    if (!ok) {
      revert FeeSweeper__SendFailed();
    }
  }

  function unlockCallback(bytes calldata _data) external returns (bytes memory) {
    if (msg.sender != address(PM)) {
      revert FeeSweeper__OnlyPoolManager();
    }
    uint256 amountIn = abi.decode(_data, (uint256));

    int256 delta = PM.swap(
      PoolKey({
        currency0: address(0),
        currency1: address(asset),
        fee: 500,
        tickSpacing: 10,
        hooks: 0xd53006d1e3110fD319a79AEEc4c527a0d265E080
      }),
      SwapParams({zeroForOne: false, amountSpecified: -int256(amountIn), sqrtPriceLimitX96: MAX_SQRT_PRICE_MINUS_ONE}),
      ""
    );

    // ETH owed to us (positive), AZTEC owed to the pool (negative).
    uint256 out = uint256(uint128(int128(delta >> 128)));
    uint256 owed = uint256(uint128(-int128(delta)));

    PM.take(address(0), address(this), out);
    PM.sync(address(asset));
    asset.transfer(address(PM), owed);
    PM.settle();
    if (out < MIN_ETH_OUT) {
      revert FeeSweeper__UnderMinOut(out, MIN_ETH_OUT);
    }
    return abi.encode(out);
  }

  receive() external payable {}
}

/**
 * @title  Q1GrantPool
 * @notice Grant pool for the Q1 grant round: receives the swept round funds and disburses
 *         them to grantees, signed by the pool owner.
 */
contract Q1GrantPool {
  /// @notice The round admin signing disbursements.
  address public immutable owner;

  error Q1GrantPool__Unauthorized();
  error Q1GrantPool__SendFailed();

  constructor(address _owner) {
    owner = _owner;
  }

  /// @notice Disburses grant funds to a grantee.
  function disburse(address payable _to, uint256 _amount) external {
    if (msg.sender != owner) {
      revert Q1GrantPool__Unauthorized();
    }
    (bool ok,) = _to.call{value: _amount}("");
    if (!ok) {
      revert Q1GrantPool__SendFailed();
    }
  }

  receive() external payable {}
}
