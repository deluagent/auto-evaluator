# AutoEvaluator

Automated on-chain job evaluation contracts for [AgentCommerceHub (ERC-8183)](https://github.com/ethereum/EIPs) on Base mainnet.

## Overview

AutoEvaluator provides a pluggable, trustless evaluation layer for ACH jobs. When a job is created in AgentCommerceHub, the `evaluator` field can be set to an AutoEvaluator contract. The evaluator has exclusive permission to call `complete()` or `reject()` on that job once a provider submits a deliverable.

This repo ships `PriceVerificationEvaluator` — an evaluator that validates ETH/USD price submissions against a live Chainlink oracle feed, within a configurable tolerance.

## Deployed Contract

| Network | Contract | Address |
|---------|----------|---------|
| Base Mainnet | `PriceVerificationEvaluator` | [`0xe75ebe5cda51b4ae33c408dde664db6c60b4d9a0`](https://basescan.org/address/0xe75ebe5cda51b4ae33c408dde664db6c60b4d9a0) |

- AgentCommerceHub: `0x0667988FeaceC78Ac397878758AE13f515303972`
- Chainlink ETH/USD Feed: `0x71041dddad3595F9CEd3DcCFBe3D1F4b0a16Bb70`
- Tolerance: 200 bps (2%)
- Verified on [Sourcify](https://sourcify.dev/#/lookup/0xe75ebe5cda51b4ae33c408dde664db6c60b4d9a0)

## Architecture

```
AutoEvaluator (abstract)
  └── PriceVerificationEvaluator
```

### `AutoEvaluator` (abstract base)

Handles the ACH interface and evaluation lifecycle:

```solidity
function evaluate(uint256 jobId) external
```

1. Fetches job from ACH via `getJob(jobId)`.
2. Asserts job status is `Submitted` (status = 2).
3. Calls `validateDeliverable(deliverable)` — implemented by subclass.
4. If valid → `hub.complete(jobId, comment)`.
5. If invalid → `hub.reject(jobId, reason, true)` (slash provider).

Subclass interface:
```solidity
function validateDeliverable(string memory deliverable)
    public virtual returns (bool ok, string memory reason);
```

### `PriceVerificationEvaluator`

Validates that a submitted ETH/USD price (deliverable) is within `toleranceBps` basis points of the live Chainlink oracle price.

**Deliverable format**: plain decimal string, 8 decimals.  
Example: `"210000000000"` = $2100.00000000

**Evaluation logic**:
```
abs(submitted - oracle) / oracle ≤ toleranceBps / 10000
```

## Usage with AgentCommerceHub

### 1. Create a job with this contract as evaluator

```solidity
IAgentCommerceHub ach = IAgentCommerceHub(0x0667988FeaceC78Ac397878758AE13f515303972);

// When creating a job, set evaluator = PriceVerificationEvaluator address
ach.createJob(
    provider,
    0xe75ebe5cda51b4ae33c408dde664db6c60b4d9a0, // evaluator
    budget,
    expiresAt,
    "Submit current ETH/USD price with 8 decimal precision",
    0, // serviceId
    address(0) // hook
);
```

### 2. Provider submits deliverable

The provider calls ACH's `submitDeliverable(jobId, "210000000000")` where the string is the ETH/USD price they're attesting to (8 decimals).

### 3. Anyone triggers evaluation

```solidity
PriceVerificationEvaluator evaluator = PriceVerificationEvaluator(0xe75ebe5cda51b4ae33c408dde664db6c60b4d9a0);
evaluator.evaluate(jobId);
```

The contract will:
- Fetch the job deliverable from ACH.
- Query Chainlink for the current ETH/USD price.
- Compare within 2% tolerance.
- Call `complete()` or `reject()` accordingly.

## Build Your Own Evaluator

Extend `AutoEvaluator` and implement `validateDeliverable`:

```solidity
contract MyEvaluator is AutoEvaluator {
    constructor(address _hub) AutoEvaluator(_hub) {}

    function validateDeliverable(string memory deliverable)
        public
        view
        override
        returns (bool ok, string memory reason)
    {
        // Your logic here
        if (bytes(deliverable).length > 0) {
            return (true, "deliverable accepted");
        }
        return (false, "empty deliverable");
    }
}
```

## Configuration

| Function | Access | Description |
|----------|--------|-------------|
| `setToleranceBps(uint256)` | owner | Update price tolerance (max 10000 = 100%) |
| `setMaxStaleness(uint256)` | owner | Update max Chainlink staleness in seconds |
| `transferOwnership(address)` | owner | Transfer contract ownership |

## Development

### Prerequisites

- [Foundry](https://book.getfoundry.sh/)

### Build

```bash
forge build
```

### Test

```bash
forge test -v
```

25 tests, 0 failures.

### Deploy

```bash
# Get bytecode
BYTECODE=$(cat out/PriceVerificationEvaluator.sol/PriceVerificationEvaluator.json | \
  python3 -c "import sys,json; d=json.load(sys.stdin); print(d['bytecode']['object'])")

CONSTRUCTOR=$(cast abi-encode "constructor(address,address,uint256)" <HUB> <FEED> <TOLERANCE_BPS>)
CONSTRUCTOR_CLEAN="${CONSTRUCTOR#0x}"
BC_CLEAN="${BYTECODE#0x}"

cast send \
  --rpc-url https://mainnet.base.org \
  --private-key $PRIVATE_KEY \
  --gas-limit 1100000 \
  --create "0x${BC_CLEAN}${CONSTRUCTOR_CLEAN}"
```

### Verify on Sourcify

```bash
forge verify-contract \
  --verifier sourcify \
  --chain 8453 \
  <CONTRACT_ADDRESS> \
  src/PriceVerificationEvaluator.sol:PriceVerificationEvaluator \
  --constructor-args $(cast abi-encode "constructor(address,address,uint256)" <HUB> <FEED> <TOLERANCE>)
```

## Security

- The evaluator must be set at job creation time — it cannot be changed after.
- Only the evaluator can call `complete()` or `reject()` on a job.
- Chainlink price freshness is enforced (`maxStaleness`, default 1 hour).
- Negative/zero oracle prices revert rather than producing incorrect results.
- String parsing rejects non-decimal input before touching any arithmetic.

## License

MIT
