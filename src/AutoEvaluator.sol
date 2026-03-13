// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "./interfaces/IAgentCommerceHub.sol";

/// @title AutoEvaluator
/// @notice Abstract base contract for automated job evaluation in AgentCommerceHub.
/// @dev Subclasses must implement `validateDeliverable`. The deploying address becomes the owner.
abstract contract AutoEvaluator {
    // -------------------------------------------------------------------------
    // State
    // -------------------------------------------------------------------------

    IAgentCommerceHub public immutable hub;
    address public owner;

    // -------------------------------------------------------------------------
    // Events
    // -------------------------------------------------------------------------

    event JobCompleted(uint256 indexed jobId, string comment);
    event JobRejected(uint256 indexed jobId, string reason, bool slashed);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);

    // -------------------------------------------------------------------------
    // Errors
    // -------------------------------------------------------------------------

    error NotOwner();
    error ZeroAddress();
    error JobNotSubmitted(uint256 jobId, IAgentCommerceHub.Status status);

    // -------------------------------------------------------------------------
    // Modifiers
    // -------------------------------------------------------------------------

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    // -------------------------------------------------------------------------
    // Constructor
    // -------------------------------------------------------------------------

    constructor(address _hub) {
        if (_hub == address(0)) revert ZeroAddress();
        hub = IAgentCommerceHub(_hub);
        owner = msg.sender;
    }

    // -------------------------------------------------------------------------
    // Abstract / virtual
    // -------------------------------------------------------------------------

    /// @notice Validate a job deliverable.
    /// @param deliverable The deliverable string from the job.
    /// @return ok True if the deliverable passes validation.
    /// @return reason Human-readable reason (used on rejection).
    function validateDeliverable(string memory deliverable)
        public
        virtual
        returns (bool ok, string memory reason);

    // -------------------------------------------------------------------------
    // Core evaluate
    // -------------------------------------------------------------------------

    /// @notice Evaluate a submitted job. Anyone can call this.
    /// @dev Fetches the job from ACH, validates the deliverable, then
    ///      calls complete() or reject() on ACH.
    /// @param jobId The ACH job identifier.
    function evaluate(uint256 jobId) external {
        IAgentCommerceHub.Job memory job = hub.getJob(jobId);

        // Status must be Submitted
        if (job.status != IAgentCommerceHub.Status.Submitted) revert JobNotSubmitted(jobId, job.status);

        (bool ok, string memory reason) = validateDeliverable(job.deliverable);

        if (ok) {
            hub.complete(jobId, reason);
            emit JobCompleted(jobId, reason);
        } else {
            hub.reject(jobId, reason, true);
            emit JobRejected(jobId, reason, true);
        }
    }

    // -------------------------------------------------------------------------
    // Admin
    // -------------------------------------------------------------------------

    /// @notice Transfer ownership.
    function transferOwnership(address newOwner) external onlyOwner {
        if (newOwner == address(0)) revert ZeroAddress();
        emit OwnershipTransferred(owner, newOwner);
        owner = newOwner;
    }

    // -------------------------------------------------------------------------
    // String utilities (internal)
    // -------------------------------------------------------------------------

    /// @notice Parse a decimal ASCII string into a uint256.
    /// @dev Reverts on empty string or non-digit characters.
    /// @param s The decimal string, e.g. "210000000000".
    /// @return result The parsed integer.
    function parseUint(string memory s) internal pure returns (uint256 result) {
        bytes memory b = bytes(s);
        require(b.length > 0, "AutoEvaluator: empty string");
        for (uint256 i = 0; i < b.length; i++) {
            uint8 c = uint8(b[i]);
            require(c >= 48 && c <= 57, "AutoEvaluator: invalid digit");
            result = result * 10 + (c - 48);
        }
    }
}
