// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;

import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {RelayableVouches} from "../../src/RelayableVouches.sol";

/// @title ExampleAccount
/// @notice Test delegate for a migrated account. Authorization is an ECDSA signature from a
/// separate key fixed in code, standing in for a post-quantum signature.
/// @dev For tests only. A production account must authorize vouches with a post-quantum scheme,
/// never with a secp256k1 key.
contract ExampleAccount is RelayableVouches {
    address public immutable authorizer;

    constructor(address authorizer_) {
        authorizer = authorizer_;
    }

    function _isValidVouchAuthorization(bytes32 digest, bytes calldata authorization)
        internal
        view
        override
        returns (bool)
    {
        (address signer, ECDSA.RecoverError err,) = ECDSA.tryRecover(digest, authorization);
        return err == ECDSA.RecoverError.NoError && signer == authorizer;
    }
}

/// @title SelfVouchingAccount
/// @notice ExampleAccount that lets its own calls to `vouch` skip authorization. For tests only:
/// it grants no restricted execution rights, so no other party can make it call itself.
contract SelfVouchingAccount is ExampleAccount {
    constructor(address authorizer_) ExampleAccount(authorizer_) {}

    function _selfCallsSkipVouchAuthorization() internal pure override returns (bool) {
        return true;
    }
}
