// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../src/PriceVerificationEvaluator.sol";
import "../src/interfaces/IAgentCommerceHub.sol";
import "../src/interfaces/AggregatorV3Interface.sol";

// ---------------------------------------------------------------------------
// Mock ACH
// ---------------------------------------------------------------------------

contract MockACH {
    struct JobRecord {
        IAgentCommerceHub.Job job;
        bool exists;
    }

    mapping(uint256 => JobRecord) public jobs;

    // Track calls
    uint256 public lastCompletedJobId;
    string public lastCompleteComment;
    uint256 public lastRejectedJobId;
    string public lastRejectReason;
    bool public lastSlash;
    uint256 public completeCalls;
    uint256 public rejectCalls;

    function setJob(uint256 jobId, IAgentCommerceHub.Job memory job) external {
        jobs[jobId] = JobRecord({job: job, exists: true});
    }

    function getJob(uint256 jobId) external view returns (IAgentCommerceHub.Job memory) {
        require(jobs[jobId].exists, "MockACH: job not found");
        return jobs[jobId].job;
    }

    function complete(uint256 jobId, string calldata comment) external {
        require(jobs[jobId].exists, "MockACH: job not found");
        jobs[jobId].job.status = IAgentCommerceHub.Status.Completed;
        lastCompletedJobId = jobId;
        lastCompleteComment = comment;
        completeCalls++;
    }

    function reject(uint256 jobId, string calldata reason, bool slashProvider) external {
        require(jobs[jobId].exists, "MockACH: job not found");
        jobs[jobId].job.status = IAgentCommerceHub.Status.Rejected;
        lastRejectedJobId = jobId;
        lastRejectReason = reason;
        lastSlash = slashProvider;
        rejectCalls++;
    }
}

// ---------------------------------------------------------------------------
// Mock Chainlink feed
// ---------------------------------------------------------------------------

contract MockPriceFeed {
    int256 public price;
    uint8 public decimals_ = 8;
    uint256 public updatedAt;
    bool public shouldRevert;

    constructor(int256 _price) {
        price = _price;
        updatedAt = block.timestamp;
    }

    function setPrice(int256 _price) external {
        price = _price;
        updatedAt = block.timestamp;
    }

    function setDecimals(uint8 _decimals) external {
        decimals_ = _decimals;
    }

    function setUpdatedAt(uint256 _updatedAt) external {
        updatedAt = _updatedAt;
    }

    function setShouldRevert(bool _should) external {
        shouldRevert = _should;
    }

    function decimals() external view returns (uint8) {
        return decimals_;
    }

    function latestRoundData()
        external
        view
        returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt_, uint80 answeredInRound)
    {
        require(!shouldRevert, "MockPriceFeed: forced revert");
        return (1, price, block.timestamp, updatedAt, 1);
    }
}

// ---------------------------------------------------------------------------
// Test suite
// ---------------------------------------------------------------------------

contract PriceVerificationEvaluatorTest is Test {
    PriceVerificationEvaluator evaluator;
    MockACH ach;
    MockPriceFeed feed;

    address deployer = address(0xDEAD);
    address alice = address(0xA11CE);

    // ETH/USD = $2100.00000000 with 8 decimals → 210_000_000_000
    int256 constant ORACLE_PRICE = 210_000_000_000;

    // -------------------------------------------------------------------------
    // Helpers
    // -------------------------------------------------------------------------

    function _makeJob(uint8 status, string memory deliverable) internal view returns (IAgentCommerceHub.Job memory) {
        return IAgentCommerceHub.Job({
            client: alice,
            provider: alice,
            evaluator: address(evaluator),
            token: address(0),
            budget: 1 ether,
            expiredAt: block.timestamp + 1 days,
            serviceId: 0,
            status: IAgentCommerceHub.Status(status),
            description: "Test job",
            deliverable: deliverable,
            evaluatorNote: "",
            serviceLinked: false
        });
    }

    function _setJob(uint256 jobId, uint8 status, string memory deliverable) internal {
        ach.setJob(jobId, _makeJob(status, deliverable));
    }

    // -------------------------------------------------------------------------
    // Setup
    // -------------------------------------------------------------------------

    function setUp() public {
        vm.startPrank(deployer);
        ach = new MockACH();
        feed = new MockPriceFeed(ORACLE_PRICE);
        evaluator = new PriceVerificationEvaluator(address(ach), address(feed), 200);
        vm.stopPrank();
    }

    // -------------------------------------------------------------------------
    // Test 1: Deploy state
    // -------------------------------------------------------------------------

    function test_DeployState() public view {
        assertEq(address(evaluator.hub()), address(ach));
        assertEq(address(evaluator.priceFeed()), address(feed));
        assertEq(evaluator.toleranceBps(), 200);
        assertEq(evaluator.owner(), deployer);
        assertEq(evaluator.maxStaleness(), 3600);
    }

    // -------------------------------------------------------------------------
    // Test 2: Evaluate within tolerance → complete called
    // -------------------------------------------------------------------------

    function test_EvaluateWithinTolerance_Completes() public {
        // Exact match
        _setJob(1, 2, "210000000000");
        evaluator.evaluate(1);

        assertEq(ach.completeCalls(), 1);
        assertEq(ach.rejectCalls(), 0);
        assertEq(ach.lastCompletedJobId(), 1);
        assertEq(ach.lastCompleteComment(), "price verified by oracle");
    }

    // -------------------------------------------------------------------------
    // Test 3: Evaluate at upper bound of tolerance → complete called
    // -------------------------------------------------------------------------

    function test_EvaluateAtUpperBound_Completes() public {
        // 2% above oracle: 210_000_000_000 * 1.02 = 214_200_000_000
        _setJob(2, 2, "214200000000");
        evaluator.evaluate(2);

        assertEq(ach.completeCalls(), 1);
        assertEq(ach.rejectCalls(), 0);
    }

    // -------------------------------------------------------------------------
    // Test 4: Evaluate at lower bound of tolerance → complete called
    // -------------------------------------------------------------------------

    function test_EvaluateAtLowerBound_Completes() public {
        // 2% below oracle: 210_000_000_000 * 0.98 = 205_800_000_000
        _setJob(3, 2, "205800000000");
        evaluator.evaluate(3);

        assertEq(ach.completeCalls(), 1);
        assertEq(ach.rejectCalls(), 0);
    }

    // -------------------------------------------------------------------------
    // Test 5: Evaluate above tolerance → reject called with slash
    // -------------------------------------------------------------------------

    function test_EvaluateAboveTolerance_Rejects() public {
        // 3% above oracle: 210_000_000_000 * 1.03 = 216_300_000_000
        _setJob(4, 2, "216300000000");
        evaluator.evaluate(4);

        assertEq(ach.completeCalls(), 0);
        assertEq(ach.rejectCalls(), 1);
        assertEq(ach.lastRejectedJobId(), 4);
        assertEq(ach.lastRejectReason(), "price deviation too high");
        assertTrue(ach.lastSlash());
    }

    // -------------------------------------------------------------------------
    // Test 6: Evaluate below tolerance → reject called with slash
    // -------------------------------------------------------------------------

    function test_EvaluateBelowTolerance_Rejects() public {
        // 3% below oracle: 210_000_000_000 * 0.97 = 203_700_000_000
        _setJob(5, 2, "203700000000");
        evaluator.evaluate(5);

        assertEq(ach.completeCalls(), 0);
        assertEq(ach.rejectCalls(), 1);
        assertTrue(ach.lastSlash());
    }

    // -------------------------------------------------------------------------
    // Test 7: Job not in Submitted status → revert
    // -------------------------------------------------------------------------

    function test_EvaluateNonSubmittedJob_Reverts() public {
        // Status 1 = Funded (not submitted)
        _setJob(6, 1, "210000000000");
        vm.expectRevert(abi.encodeWithSelector(AutoEvaluator.JobNotSubmitted.selector, 6, 1));
        evaluator.evaluate(6);
    }

    // -------------------------------------------------------------------------
    // Test 8: Completed job → revert
    // -------------------------------------------------------------------------

    function test_EvaluateCompletedJob_Reverts() public {
        _setJob(7, 3, "210000000000"); // status=3 Completed
        vm.expectRevert(abi.encodeWithSelector(AutoEvaluator.JobNotSubmitted.selector, 7, 3));
        evaluator.evaluate(7);
    }

    // -------------------------------------------------------------------------
    // Test 9: Empty deliverable → reject
    // -------------------------------------------------------------------------

    function test_EvaluateEmptyDeliverable_Rejects() public {
        _setJob(8, 2, "");
        evaluator.evaluate(8);

        assertEq(ach.rejectCalls(), 1);
        assertEq(ach.lastRejectReason(), "empty deliverable");
    }

    // -------------------------------------------------------------------------
    // Test 10: Non-digit deliverable → reject
    // -------------------------------------------------------------------------

    function test_EvaluateNonDigitDeliverable_Rejects() public {
        _setJob(9, 2, "2100USD");
        evaluator.evaluate(9);

        assertEq(ach.rejectCalls(), 1);
        assertEq(ach.lastRejectReason(), "deliverable contains non-digit characters");
    }

    // -------------------------------------------------------------------------
    // Test 11: Stale oracle price → revert
    // -------------------------------------------------------------------------

    function test_StaleOraclePrice_Reverts() public {
        // Warp time forward so subtraction doesn't underflow
        vm.warp(block.timestamp + 10_000);

        uint256 staleTs = block.timestamp - 7200; // 2 hours ago
        feed.setUpdatedAt(staleTs);
        _setJob(10, 2, "210000000000");

        vm.expectRevert(
            abi.encodeWithSelector(PriceVerificationEvaluator.StalePrice.selector, staleTs, block.timestamp)
        );
        evaluator.evaluate(10);
    }

    // -------------------------------------------------------------------------
    // Test 12: Invalid (zero) oracle price → revert
    // -------------------------------------------------------------------------

    function test_InvalidOraclePrice_Reverts() public {
        feed.setPrice(0);
        _setJob(11, 2, "210000000000");

        vm.expectRevert(abi.encodeWithSelector(PriceVerificationEvaluator.InvalidPrice.selector, int256(0)));
        evaluator.evaluate(11);
    }

    // -------------------------------------------------------------------------
    // Test 13: setToleranceBps by owner
    // -------------------------------------------------------------------------

    function test_SetToleranceBps_Owner() public {
        vm.prank(deployer);
        evaluator.setToleranceBps(500);
        assertEq(evaluator.toleranceBps(), 500);
    }

    // -------------------------------------------------------------------------
    // Test 14: setToleranceBps by non-owner → revert
    // -------------------------------------------------------------------------

    function test_SetToleranceBps_NonOwner_Reverts() public {
        vm.prank(alice);
        vm.expectRevert(AutoEvaluator.NotOwner.selector);
        evaluator.setToleranceBps(500);
    }

    // -------------------------------------------------------------------------
    // Test 15: setToleranceBps > 10000 → revert
    // -------------------------------------------------------------------------

    function test_SetToleranceBps_TooHigh_Reverts() public {
        vm.prank(deployer);
        vm.expectRevert(abi.encodeWithSelector(PriceVerificationEvaluator.ToleranceTooHigh.selector, uint256(10001)));
        evaluator.setToleranceBps(10001);
    }

    // -------------------------------------------------------------------------
    // Test 16: transferOwnership
    // -------------------------------------------------------------------------

    function test_TransferOwnership() public {
        vm.prank(deployer);
        evaluator.transferOwnership(alice);
        assertEq(evaluator.owner(), alice);
    }

    // -------------------------------------------------------------------------
    // Test 17: transferOwnership to zero → revert
    // -------------------------------------------------------------------------

    function test_TransferOwnership_ZeroAddress_Reverts() public {
        vm.prank(deployer);
        vm.expectRevert(AutoEvaluator.ZeroAddress.selector);
        evaluator.transferOwnership(address(0));
    }

    // -------------------------------------------------------------------------
    // Test 18: Constructor with zero hub → revert
    // -------------------------------------------------------------------------

    function test_Constructor_ZeroHub_Reverts() public {
        vm.expectRevert(AutoEvaluator.ZeroAddress.selector);
        new PriceVerificationEvaluator(address(0), address(feed), 200);
    }

    // -------------------------------------------------------------------------
    // Test 19: Constructor with zero feed → revert
    // -------------------------------------------------------------------------

    function test_Constructor_ZeroFeed_Reverts() public {
        vm.expectRevert(AutoEvaluator.ZeroAddress.selector);
        new PriceVerificationEvaluator(address(ach), address(0), 200);
    }

    // -------------------------------------------------------------------------
    // Test 20: Constructor toleranceBps > 10000 → revert
    // -------------------------------------------------------------------------

    function test_Constructor_ToleranceTooHigh_Reverts() public {
        vm.expectRevert(abi.encodeWithSelector(PriceVerificationEvaluator.ToleranceTooHigh.selector, uint256(10001)));
        new PriceVerificationEvaluator(address(ach), address(feed), 10001);
    }

    // -------------------------------------------------------------------------
    // Test 21: setMaxStaleness
    // -------------------------------------------------------------------------

    function test_SetMaxStaleness() public {
        vm.prank(deployer);
        evaluator.setMaxStaleness(7200);
        assertEq(evaluator.maxStaleness(), 7200);
    }

    // -------------------------------------------------------------------------
    // Test 22: latestOraclePrice view
    // -------------------------------------------------------------------------

    function test_LatestOraclePrice() public view {
        (int256 price, uint8 dec, uint256 ts) = evaluator.latestOraclePrice();
        assertEq(price, ORACLE_PRICE);
        assertEq(dec, 8);
        assertGt(ts, 0);
    }

    // -------------------------------------------------------------------------
    // Test 23: Higher oracle price, very wide tolerance (50%) → complete
    // -------------------------------------------------------------------------

    function test_WideToleranceStillCompletes() public {
        vm.prank(deployer);
        evaluator.setToleranceBps(5000); // 50%

        // Price way off but within 50%
        _setJob(20, 2, "300000000000"); // $3000 vs $2100 (43% diff)
        evaluator.evaluate(20);
        assertEq(ach.completeCalls(), 1);
    }

    // -------------------------------------------------------------------------
    // Test 24: Zero tolerance (exact match required)
    // -------------------------------------------------------------------------

    function test_ZeroTolerance_ExactMatch_Completes() public {
        vm.prank(deployer);
        evaluator.setToleranceBps(0); // exact match

        _setJob(21, 2, "210000000000");
        evaluator.evaluate(21);
        assertEq(ach.completeCalls(), 1);
    }

    // -------------------------------------------------------------------------
    // Test 25: Zero tolerance, off by 1 → reject
    // -------------------------------------------------------------------------

    function test_ZeroTolerance_OffByOne_Rejects() public {
        vm.prank(deployer);
        evaluator.setToleranceBps(0);

        _setJob(22, 2, "210000000001"); // off by 1
        evaluator.evaluate(22);
        assertEq(ach.rejectCalls(), 1);
    }
}
