// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {IRelayableVouches} from "../src/IRelayableVouches.sol";
import {RelayableVouches} from "../src/RelayableVouches.sol";
import {ExampleAccount, SelfVouchingAccount} from "./mocks/ExampleAccount.sol";

contract SlotHarness is ExampleAccount {
    constructor() ExampleAccount(address(1)) {}

    function slot(bytes32 hash, uint8 v, bytes32 r, bytes32 s) external pure returns (bytes32) {
        return _vouchSlot(hash, v, r, s);
    }
}

contract RelayableVouchesTest is Test {
    ExampleAccount internal account;
    ExampleAccount internal otherAccount;

    uint256 internal authorizerKey = 0xA11CE;
    uint256 internal strangerKey = 0xB0B;
    address internal relayer = makeAddr("relayer");

    function setUp() public {
        account = new ExampleAccount(vm.addr(authorizerKey));
        otherAccount = new ExampleAccount(vm.addr(authorizerKey));
        vm.warp(1_800_000_000);
    }

    // -----------------------------------------------------------------------------------------
    // Helpers

    function _vouches() internal pure returns (IRelayableVouches.Vouch[] memory vouches) {
        vouches = new IRelayableVouches.Vouch[](2);
        vouches[0] = IRelayableVouches.Vouch(keccak256("permit digest"), 27, bytes32(uint256(1)), bytes32(uint256(2)));
        vouches[1] = IRelayableVouches.Vouch(keccak256("order digest"), 28, bytes32(uint256(3)), bytes32(uint256(4)));
    }

    function _authorize(ExampleAccount target, IRelayableVouches.Vouch[] memory vouches, uint256 deadline, uint256 key)
        internal
        view
        returns (bytes memory)
    {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, target.vouchAuthorizationHash(vouches, deadline));
        return abi.encodePacked(r, s, v);
    }

    function _isVouched(ExampleAccount target, IRelayableVouches.Vouch memory x) internal view returns (bool) {
        return target.isVouched(x.hash, x.v, x.r, x.s);
    }

    // -----------------------------------------------------------------------------------------
    // Constants

    function test_VouchPrefixMatchesEip8151() public pure {
        assertEq(
            keccak256("EIP-8151 vouch"), 0x0a49df071b52ad385cf3b868cfb9a22dcb15cf05316eb181a1c94a3b7ef68e19
        );
    }

    function test_SupportsInterface() public view {
        assertTrue(account.supportsInterface(type(IRelayableVouches).interfaceId));
        assertTrue(account.supportsInterface(0x01ffc9a7));
        assertFalse(account.supportsInterface(0xffffffff));
    }

    // Test vectors from the ERC's Test Cases section, computed independently with viem.
    function test_AuthorizationHashMatchesTestVector() public {
        address vectorAccount = 0x00000000000000000000000000000000000aCC01;
        vm.etch(vectorAccount, address(account).code);
        vm.chainId(1);
        assertEq(
            ExampleAccount(vectorAccount).vouchAuthorizationHash(_vouches(), 1_800_000_060),
            0xc8ca30b624fe162c5e65e481d6e9ecfdd8eb38d0a4d417b956ae7c6efcda0b77
        );
    }

    function test_VouchSlotMatchesTestVector() public {
        SlotHarness harness = new SlotHarness();
        IRelayableVouches.Vouch memory x = _vouches()[0];
        assertEq(x.hash, 0xf6646dbd0d38b77c8050fa08415bd69cfe361f4f92db23f4db4febbf3c5e0ab3);
        assertEq(
            harness.slot(x.hash, x.v, x.r, x.s), 0x4e51952d672fa0a6fec2f14abaf01e8fb0f10baa88fbe03e8d581bf714bf1d41
        );
    }

    function test_InterfaceIdIsXorOfSelectors() public pure {
        bytes4 expected = IRelayableVouches.vouch.selector ^ IRelayableVouches.isVouched.selector
            ^ IRelayableVouches.vouchAuthorizationHash.selector;
        assertEq(type(IRelayableVouches).interfaceId, expected);
    }

    // -----------------------------------------------------------------------------------------
    // Relayed vouches

    function test_RelayerSetsVouchesWithAuthorization() public {
        IRelayableVouches.Vouch[] memory vouches = _vouches();
        uint256 deadline = block.timestamp + 60;
        bytes memory authorization = _authorize(account, vouches, deadline, authorizerKey);

        vm.prank(relayer);
        account.vouch(vouches, deadline, authorization);

        assertTrue(_isVouched(account, vouches[0]));
        assertTrue(_isVouched(account, vouches[1]));
    }

    function test_VouchCoversOnlyTheExactInput() public {
        IRelayableVouches.Vouch[] memory vouches = _vouches();
        uint256 deadline = block.timestamp + 60;
        bytes memory authorization = _authorize(account, vouches, deadline, authorizerKey);

        vm.prank(relayer);
        account.vouch(vouches, deadline, authorization);

        IRelayableVouches.Vouch memory x = vouches[0];
        assertFalse(account.isVouched(x.hash, x.v == 27 ? 28 : 27, x.r, x.s));
        assertFalse(account.isVouched(x.hash, x.v, x.r, bytes32(uint256(x.s) + 1)));
        assertFalse(account.isVouched(keccak256("another digest"), x.v, x.r, x.s));
        assertFalse(_isVouched(otherAccount, x));
    }

    function test_DeadlineIsInclusive() public {
        IRelayableVouches.Vouch[] memory vouches = _vouches();
        uint256 deadline = block.timestamp;
        bytes memory authorization = _authorize(account, vouches, deadline, authorizerKey);

        vm.prank(relayer);
        account.vouch(vouches, deadline, authorization);
        assertTrue(_isVouched(account, vouches[0]));
    }

    function test_EmptyVouchListIsANoOp() public {
        IRelayableVouches.Vouch[] memory vouches = new IRelayableVouches.Vouch[](0);
        uint256 deadline = block.timestamp + 60;
        bytes memory authorization = _authorize(account, vouches, deadline, authorizerKey);

        vm.prank(relayer);
        account.vouch(vouches, deadline, authorization);
    }

    // -----------------------------------------------------------------------------------------
    // Rejections

    function test_RevertWhen_AuthorizationIsFromAnotherKey() public {
        IRelayableVouches.Vouch[] memory vouches = _vouches();
        uint256 deadline = block.timestamp + 60;
        bytes memory authorization = _authorize(account, vouches, deadline, strangerKey);

        vm.prank(relayer);
        vm.expectRevert(RelayableVouches.InvalidVouchAuthorization.selector);
        account.vouch(vouches, deadline, authorization);
    }

    function test_RevertWhen_AuthorizationIsMalformed() public {
        IRelayableVouches.Vouch[] memory vouches = _vouches();

        vm.prank(relayer);
        vm.expectRevert(RelayableVouches.InvalidVouchAuthorization.selector);
        account.vouch(vouches, block.timestamp + 60, hex"1234");
    }

    function test_RevertWhen_VouchListIsChanged() public {
        IRelayableVouches.Vouch[] memory vouches = _vouches();
        uint256 deadline = block.timestamp + 60;
        bytes memory authorization = _authorize(account, vouches, deadline, authorizerKey);

        vouches[1].hash = keccak256("substituted digest");
        vm.prank(relayer);
        vm.expectRevert(RelayableVouches.InvalidVouchAuthorization.selector);
        account.vouch(vouches, deadline, authorization);
    }

    function test_RevertWhen_DeadlineIsChanged() public {
        IRelayableVouches.Vouch[] memory vouches = _vouches();
        uint256 deadline = block.timestamp + 60;
        bytes memory authorization = _authorize(account, vouches, deadline, authorizerKey);

        vm.prank(relayer);
        vm.expectRevert(RelayableVouches.InvalidVouchAuthorization.selector);
        account.vouch(vouches, deadline + 1, authorization);
    }

    function test_RevertWhen_AuthorizationIsForAnotherAccount() public {
        IRelayableVouches.Vouch[] memory vouches = _vouches();
        uint256 deadline = block.timestamp + 60;
        bytes memory authorization = _authorize(account, vouches, deadline, authorizerKey);

        vm.prank(relayer);
        vm.expectRevert(RelayableVouches.InvalidVouchAuthorization.selector);
        otherAccount.vouch(vouches, deadline, authorization);
    }

    function test_RevertWhen_AuthorizationIsForAnotherChain() public {
        IRelayableVouches.Vouch[] memory vouches = _vouches();
        uint256 deadline = block.timestamp + 60;
        bytes memory authorization = _authorize(account, vouches, deadline, authorizerKey);

        vm.chainId(block.chainid + 1);
        vm.prank(relayer);
        vm.expectRevert(RelayableVouches.InvalidVouchAuthorization.selector);
        account.vouch(vouches, deadline, authorization);
    }

    function test_RevertWhen_Expired() public {
        IRelayableVouches.Vouch[] memory vouches = _vouches();
        uint256 deadline = block.timestamp + 60;
        bytes memory authorization = _authorize(account, vouches, deadline, authorizerKey);

        vm.warp(deadline + 1);
        vm.prank(relayer);
        vm.expectRevert(abi.encodeWithSelector(RelayableVouches.VouchAuthorizationExpired.selector, deadline));
        account.vouch(vouches, deadline, authorization);
    }

    function test_RevertWhen_VIsNot27Or28() public {
        IRelayableVouches.Vouch[] memory vouches = _vouches();
        vouches[0].v = 0;
        uint256 deadline = block.timestamp + 60;
        bytes memory authorization = _authorize(account, vouches, deadline, authorizerKey);

        vm.prank(relayer);
        vm.expectRevert(abi.encodeWithSelector(RelayableVouches.InvalidVouchV.selector, uint8(0)));
        account.vouch(vouches, deadline, authorization);
    }

    // -----------------------------------------------------------------------------------------
    // The account's own calls

    function test_SelfCallNeedsAuthorizationByDefault() public {
        IRelayableVouches.Vouch[] memory vouches = _vouches();

        vm.prank(address(account));
        vm.expectRevert(RelayableVouches.InvalidVouchAuthorization.selector);
        account.vouch(vouches, block.timestamp + 60, "");
    }

    function test_SelfCallWithAuthorizationByDefault() public {
        IRelayableVouches.Vouch[] memory vouches = _vouches();
        uint256 deadline = block.timestamp + 60;
        bytes memory authorization = _authorize(account, vouches, deadline, authorizerKey);

        vm.prank(address(account));
        account.vouch(vouches, deadline, authorization);
        assertTrue(_isVouched(account, vouches[0]));
    }

    function test_OptInSelfCallNeedsNoAuthorization() public {
        SelfVouchingAccount selfVouching = new SelfVouchingAccount(vm.addr(authorizerKey));
        IRelayableVouches.Vouch[] memory vouches = _vouches();

        vm.prank(address(selfVouching));
        selfVouching.vouch(vouches, 0, "");

        assertTrue(selfVouching.isVouched(vouches[0].hash, vouches[0].v, vouches[0].r, vouches[0].s));
        assertTrue(selfVouching.isVouched(vouches[1].hash, vouches[1].v, vouches[1].r, vouches[1].s));
    }

    function test_OptInStillChecksOtherCallers() public {
        SelfVouchingAccount selfVouching = new SelfVouchingAccount(vm.addr(authorizerKey));

        vm.prank(relayer);
        vm.expectRevert(RelayableVouches.InvalidVouchAuthorization.selector);
        selfVouching.vouch(_vouches(), block.timestamp + 60, "");
    }

    function test_OptInSelfCallStillChecksV() public {
        SelfVouchingAccount selfVouching = new SelfVouchingAccount(vm.addr(authorizerKey));
        IRelayableVouches.Vouch[] memory vouches = _vouches();
        vouches[1].v = 1;

        vm.prank(address(selfVouching));
        vm.expectRevert(abi.encodeWithSelector(RelayableVouches.InvalidVouchV.selector, uint8(1)));
        selfVouching.vouch(vouches, 0, "");
    }
}
