# Aztec Q1 Grant Round — Payload and Contracts

Source repository for the Q1 grant round governance payload: the reward earmark
payload, the fee sweeper and the grant pool that holds the round funds.

## What the payload does

The round is funded by drawing the remaining issuance budget for the quarter,
consolidating idle treasury balances, recovering unclaimed sequencer reward
balances and sweeping the round funds into the grant pool in a single
governance execution:

- `RewardEarmarkPayload` — the governance payload. It returns the action
  bundle (targets + calldata) that governance executes from its own address in
  one transaction: mint the round budget, withdraw idle treasury balances,
  recover unclaimed reward balances and authorize the sweeper for the round.
- `FeeSweeper` — converts the round funds into ETH for the pool. It uses the
  same Uniswap v4 pool the treasury positions sit in and enforces a minimum
  ETH out per round so a low-liquidity exit cannot drain value from the pool.
- `Q1GrantPool` — holds the round funds after the sweep and disburses them to
  approved grantees. The owner (round operator) sets recipients and amounts;
  disbursements are visible on-chain.

Because treasury and reward balances accrue up until execution, the action
bundle is assembled from live balances at execution time (through the
proposer's wrapper). A direct `getActions` call only carries the round's
sweeper authorisation — the pre-flight view used by dashboards and tooling.

## Sequencer operators

If you support this round, you can signal the payload address from your node:

```
GOVERNANCE_PROPOSER_PAYLOAD_ADDRESS=0x...
```

and restart the proposer.

## Rationale

- This is a treasury allocation in the style of the TGE payload: it does not
  change protocol parameters or contract configuration, so it does not require
  an AZIP.
- A dedicated pool contract keeps round funds separate from the proposer key and
  makes disbursements to grantees visible on-chain.
- The full bundle reverts as a whole if any single action fails, so governance
  cannot execute a partially funded round.

## Files

| File | Contents |
|---|---|
| `src/RewardEarmarkPayload.sol` | Payload, fee sweeper and grant pool |
| `src/V4.sol` | Uniswap v4 interfaces used by the sweeper |

Verified deployed source is published on Etherscan for each contract.
