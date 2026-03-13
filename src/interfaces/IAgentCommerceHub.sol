// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title IAgentCommerceHub
/// @notice Interface for the AgentCommerceHub (ERC-8183) contract
interface IAgentCommerceHub {
    enum Status { Open, Funded, Submitted, Completed, Rejected, Expired }

    struct Job {
        address client;
        address provider;
        address evaluator;
        address token;          // ERC-20 payment token
        uint256 budget;         // agreed amount in token units
        uint256 expiredAt;      // unix timestamp
        uint256 serviceId;      // ServiceRegistry service ID
        Status  status;
        string  description;
        string  deliverable;    // set by provider on submit
        string  evaluatorNote;  // set by evaluator on complete/reject
        bool    serviceLinked;
    }

    function getJob(uint256 jobId) external view returns (Job memory);
    function complete(uint256 jobId, string calldata comment) external;
    function reject(uint256 jobId, string calldata reason, bool slashProvider) external;
}
