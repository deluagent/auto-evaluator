// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "./AutoEvaluator.sol";
import "./interfaces/AggregatorV3Interface.sol";

/// @title PriceVerificationEvaluator
/// @notice Evaluates ACH jobs by comparing the deliverable (an ETH/USD price string)
///         against a Chainlink oracle price feed, within a configurable tolerance.
///
/// @dev Deliverable format: plain decimal string representing price with 8 decimals.
///      Example: "210000000000" = $2100.00000000.
///
/// Evaluation flow:
///   1. Parse the deliverable string into a uint256.
///   2. Fetch latest price from Chainlink ETH/USD feed.
///   3. Normalise both to the same decimal scale.
///   4. If abs(submitted - oracle) / oracle ≤ toleranceBps / 10000 → complete.
///      Otherwise → reject (slash provider).
contract PriceVerificationEvaluator is AutoEvaluator {
    // -------------------------------------------------------------------------
    // State
    // -------------------------------------------------------------------------

    AggregatorV3Interface public immutable priceFeed;

    /// @notice Tolerance in basis points (default 200 = 2%).
    uint256 public toleranceBps;

    /// @notice Maximum staleness allowed for the Chainlink answer (default 1 hour).
    uint256 public maxStaleness;

    // -------------------------------------------------------------------------
    // Events
    // -------------------------------------------------------------------------

    event ToleranceUpdated(uint256 oldBps, uint256 newBps);
    event MaxStalenessUpdated(uint256 oldStaleness, uint256 newStaleness);

    // -------------------------------------------------------------------------
    // Errors
    // -------------------------------------------------------------------------

    error StalePrice(uint256 updatedAt, uint256 blockTimestamp);
    error InvalidPrice(int256 price);
    error ToleranceTooHigh(uint256 bps);

    // -------------------------------------------------------------------------
    // Constructor
    // -------------------------------------------------------------------------

    /// @param _hub         AgentCommerceHub address.
    /// @param _priceFeed   Chainlink AggregatorV3 ETH/USD feed address.
    /// @param _toleranceBps Tolerance in basis points (e.g. 200 = 2%).
    constructor(address _hub, address _priceFeed, uint256 _toleranceBps) AutoEvaluator(_hub) {
        if (_priceFeed == address(0)) revert ZeroAddress();
        if (_toleranceBps > 10_000) revert ToleranceTooHigh(_toleranceBps);

        priceFeed = AggregatorV3Interface(_priceFeed);
        toleranceBps = _toleranceBps;
        maxStaleness = 3600; // 1 hour
    }

    // -------------------------------------------------------------------------
    // Admin
    // -------------------------------------------------------------------------

    /// @notice Update the tolerance (owner only).
    function setToleranceBps(uint256 newBps) external onlyOwner {
        if (newBps > 10_000) revert ToleranceTooHigh(newBps);
        emit ToleranceUpdated(toleranceBps, newBps);
        toleranceBps = newBps;
    }

    /// @notice Update max oracle staleness (owner only).
    function setMaxStaleness(uint256 newStaleness) external onlyOwner {
        emit MaxStalenessUpdated(maxStaleness, newStaleness);
        maxStaleness = newStaleness;
    }

    // -------------------------------------------------------------------------
    // validateDeliverable (override)
    // -------------------------------------------------------------------------

    /// @inheritdoc AutoEvaluator
    function validateDeliverable(string memory deliverable)
        public
        view
        override
        returns (bool ok, string memory reason)
    {
        // --- 1. Parse submitted price ---
        uint256 submittedPrice;
        {
            bytes memory b = bytes(deliverable);
            if (b.length == 0) {
                return (false, "empty deliverable");
            }
            for (uint256 i = 0; i < b.length; i++) {
                uint8 c = uint8(b[i]);
                if (c < 48 || c > 57) {
                    return (false, "deliverable contains non-digit characters");
                }
                submittedPrice = submittedPrice * 10 + (c - 48);
            }
        }

        // --- 2. Fetch Chainlink price ---
        (, int256 answer,, uint256 updatedAt,) = priceFeed.latestRoundData();

        if (block.timestamp - updatedAt > maxStaleness) {
            revert StalePrice(updatedAt, block.timestamp);
        }
        if (answer <= 0) {
            revert InvalidPrice(answer);
        }

        uint256 oraclePrice = uint256(answer);

        // --- 3. Normalise decimals ---
        // Both prices should share the same decimal base (8 decimals for Chainlink ETH/USD).
        // The deliverable is expected to match Chainlink's decimal scale.
        // If scales differ in future feeds, normalise here.
        uint8 feedDecimals = priceFeed.decimals();

        // We keep both in 8-decimal space; if feed has different decimals, scale submittedPrice.
        // submittedPrice is assumed to be in 8 decimals by convention.
        uint256 normalSubmitted = submittedPrice;
        uint256 normalOracle = oraclePrice;

        if (feedDecimals > 8) {
            // Scale submitted up to match feed
            normalSubmitted = submittedPrice * (10 ** uint256(feedDecimals - 8));
        } else if (feedDecimals < 8) {
            // Scale oracle up to 8 decimals
            normalOracle = oraclePrice * (10 ** uint256(8 - feedDecimals));
        }

        // --- 4. Tolerance check ---
        uint256 diff;
        if (normalSubmitted >= normalOracle) {
            diff = normalSubmitted - normalOracle;
        } else {
            diff = normalOracle - normalSubmitted;
        }

        // diff / normalOracle ≤ toleranceBps / 10000
        // → diff * 10000 ≤ normalOracle * toleranceBps
        if (diff * 10_000 <= normalOracle * toleranceBps) {
            return (true, "price verified by oracle");
        } else {
            return (false, "price deviation too high");
        }
    }

    // -------------------------------------------------------------------------
    // View helpers
    // -------------------------------------------------------------------------

    /// @notice Returns the latest oracle price (raw, in feed's native decimals).
    function latestOraclePrice() external view returns (int256 price, uint8 decimals_, uint256 updatedAt) {
        (, price,, updatedAt,) = priceFeed.latestRoundData();
        decimals_ = priceFeed.decimals();
    }
}
