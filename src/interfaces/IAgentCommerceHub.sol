// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title IAgentCommerceHub
/// @notice Interface for the AgentCommerceHub (ERC-8183) contract
interface IAgentCommerceHub {
    struct Job {
        address client;
        address provider;
        address evaluator;
        uint8 status; // 0=Open,1=Funded,2=Submitted,3=Completed,4=Rejected,5=Expired
        uint256 budget;
        uint256 expiresAt;
        string description;
        string deliverable;
        address hook;
        uint256 serviceId;
    }

    function getJob(uint256 jobId) external view returns (Job memory);
    function complete(uint256 jobId, string calldata comment) external;
    function reject(uint256 jobId, string calldata reason, bool slashProvider) external;
}
