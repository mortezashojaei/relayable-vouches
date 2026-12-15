---
title: Relayable Vouches for Restricted ecRecover
description: Lets any caller set EIP-8151 vouches on an account that has authorized them under its own scheme.
author: Morteza Shojaei (@mortezashojaei)
discussions-to: https://ethereum-magicians.org/t/TBD
status: Draft
type: Standards Track
category: ERC
created: 2026-12-15
requires: 165, 712, 1153, 8141, 8151
---

## Abstract

[EIP-8151](./eip-8151.md) makes `ecRecover` return empty output for an account whose code is neither empty nor an [EIP-7702](./eip-7702.md) delegation indicator, unless the account vouches for that exact input by writing a slot in its own transient storage. Only the account's code can write that slot. This ERC defines a standard function through which any caller, typically a relayer, can ask an account to set such vouches. The account sets them only after checking its own authorization over the exact inputs and a deadline. The vouches last until the end of the transaction, or of the current frame in an [EIP-8141](./eip-8141.md) frame transaction, so the relayer can then call contracts that verify signatures with `ecRecover` only, such as OpenZeppelin's [ERC-2612](./eip-2612.md) `permit` and [ERC-3009](./eip-3009.md) tokens without an [ERC-1271](./eip-1271.md) path.

## Motivation

An account that migrates to post-quantum authorization in place, for example through an ECDSA-disabled delegation under [EIP-7851](./eip-7851.md), keeps its address. Under EIP-8151, signatures from its old secp256k1 key no longer make `ecRecover` return that address. For contracts that verify signatures with `ecRecover` only, the account's only way back is a vouch.

Many of these contracts are reached through relayers: gasless approvals with `permit`, ERC-3009 transfers, and payment protocols that settle such authorizations on the payer's behalf. In these flows the relayer sends the transaction and the payer's code does not run, so the payer cannot set a vouch. A wallet can expose an entrypoint that sets vouches on request, but if every wallet defines its own, a relayer cannot support migrated accounts in general.

This ERC defines that entrypoint once: its signature, the message the account authorizes, and how long the resulting vouches last. A relayer that supports it can serve any compliant account without knowing the account's authorization scheme.

## Specification

The key words "MUST", "MUST NOT", "REQUIRED", "SHALL", "SHALL NOT", "SHOULD", "SHOULD NOT", "RECOMMENDED", "NOT RECOMMENDED", "MAY", and "OPTIONAL" in this document are to be interpreted as described in [RFC 2119](https://www.rfc-editor.org/rfc/rfc2119) and [RFC 8174](https://www.rfc-editor.org/rfc/rfc8174).

### Interface

A compliant account MUST implement the following interface and MUST return `true` from [ERC-165](./eip-165.md) `supportsInterface` for its interface identifier, `0x2ce46907`.

```solidity
interface IRelayableVouches {
    struct Vouch {
        bytes32 hash;
        uint8 v;
        bytes32 r;
        bytes32 s;
    }

    function vouch(Vouch[] calldata vouches, uint256 deadline, bytes calldata authorization) external;

    function isVouched(bytes32 hash, uint8 v, bytes32 r, bytes32 s) external view returns (bool);

    function vouchAuthorizationHash(Vouch[] calldata vouches, uint256 deadline) external view returns (bytes32);
}
```

### Authorization message

The account authorizes the [EIP-712](./eip-712.md) typed data below. `vouchAuthorizationHash` MUST return its digest.

- Domain: `name` is `"RelayableVouches"`, `version` is `"1"`, `chainId` is the current chain id, and `verifyingContract` is the account's address. No `salt`.
- Types:

```
VouchAuthorization(Vouch[] vouches,uint256 deadline)
Vouch(bytes32 hash,uint8 v,bytes32 r,bytes32 s)
```

The authorization scheme, and the encoding of `authorization`, are defined by the account.

### `vouch`

When `vouch` is called by any address other than the account itself, the account MUST revert if any of the following holds:

- `block.timestamp` is greater than `deadline`;
- `authorization` is not a valid authorization of `vouchAuthorizationHash(vouches, deadline)` under the account's scheme.

When `vouch` is called by the account itself, the account MAY skip both checks.

For every element of `vouches`, in either case, the account MUST revert if `v` is neither 27 nor 28. Otherwise it MUST write a non-zero value to the transient storage ([EIP-1153](./eip-1153.md)) slot that EIP-8151 defines for that input:

```
slot = keccak256(VOUCH_PREFIX || hash || uint256(v) || r || s)
VOUCH_PREFIX = keccak256("EIP-8151 vouch")
```

where `||` is byte concatenation and every operand is 32 bytes.

The account MUST NOT clear these slots before the end of the transaction or, in an EIP-8141 frame transaction, the end of the frame, except as the result of a revert. An empty `vouches` array is valid and sets nothing.

### `isVouched`

`isVouched` MUST return `true` if and only if the slot above holds a non-zero value for the given input at the time of the call.

### Authorization scheme

The account's authorization scheme MUST NOT accept signatures made with the secp256k1 key whose signatures are being vouched for.

## Rationale

### Vouches last for the transaction

An alternative design scopes each vouch to a single call made by the account, for example a `vouchAndCall(hash, v, r, s, target, value, data)` that sets the vouch, calls `target` and clears it. That design does not cover relayed flows:

- Many contracts that recover a signature also check the caller. ERC-3009 `receiveWithAuthorization` requires the caller to be the payee. A call made through the account has the account as caller, so the relayer or payee cannot complete it.
- Signatures are commonly consumed by a contract other than the one first called, for example a token's `permit` called from a router during a swap. The signer does not choose that context when signing.

ECDSA signatures can be used in any call and any transaction, and applications rely on that. A vouch that lasts for the transaction keeps that property within the transaction while still binding to one exact input. The lifetime is the one EIP-8151 already gives transient storage, so nothing beyond the write is required of the account.

### Any caller, the account's own authorization

The relayer, not the account, sends the transaction, so `vouch` must accept calls from any address. The account still decides: it sets vouches only for inputs it has authorized. Leaving the authorization scheme to the account lets accounts use any post-quantum scheme, a multisig of keys, or, in a frame transaction, a check of a proof frame claim, without changing this interface.

The account's own calls skip the authorization check because the account has already authorized the operation in which they are made.

### The message binds the exact inputs, the account, the chain and a deadline

EIP-8151 vouches for one exact `(hash, v, r, s)`. Binding the same tuple in the authorization means a vouch cannot be widened to a malleated signature or another signature over the same hash. The EIP-712 domain binds the account and the chain. The deadline limits how long an authorization can be used.

### No nonce

The authorization carries no nonce, and it can be submitted more than once before its deadline. Every submission vouches only for signatures the account has already approved. Repeated use of those signatures is governed by the contracts that consume them, exactly as for an ECDSA signature today. A nonce would serialize a relayer's submissions for an account and add state without preventing anything the consumers do not already prevent.

### Batching

`vouches` is an array, so one authorization can cover all the legacy signatures a transaction consumes, such as a `permit` and the order it funds.

### Not ERC-1271

Contracts that check signatures with ERC-1271 already work for a migrated account through its `isValidSignature`. This ERC is for contracts that check only with `ecRecover`, which cannot be changed.

## Backwards Compatibility

This ERC adds an interface to accounts and changes nothing for existing contracts. Contracts that verify signatures with `ecRecover` need no change: they recover the account's address while a vouch is set.

Vouches have effect only while the `ecRecover` precompile exists. If secp256k1 signatures are retired and the precompile is removed, as proposed in [EIP-8425](./eip-8425.md), `vouch` remains callable but no longer restores any recovery.

## Reference Implementation

```solidity
abstract contract RelayableVouches is IRelayableVouches {
    bytes32 internal constant VOUCH_PREFIX = keccak256("EIP-8151 vouch");

    bytes32 internal constant DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    bytes32 internal constant VOUCH_TYPEHASH = keccak256("Vouch(bytes32 hash,uint8 v,bytes32 r,bytes32 s)");
    bytes32 internal constant VOUCH_AUTHORIZATION_TYPEHASH = keccak256(
        "VouchAuthorization(Vouch[] vouches,uint256 deadline)Vouch(bytes32 hash,uint8 v,bytes32 r,bytes32 s)"
    );

    error VouchAuthorizationExpired(uint256 deadline);
    error InvalidVouchAuthorization();
    error InvalidVouchV(uint8 v);

    function vouch(Vouch[] calldata vouches, uint256 deadline, bytes calldata authorization) external {
        if (msg.sender != address(this)) {
            if (block.timestamp > deadline) revert VouchAuthorizationExpired(deadline);
            if (!_isValidVouchAuthorization(vouchAuthorizationHash(vouches, deadline), authorization)) {
                revert InvalidVouchAuthorization();
            }
        }
        for (uint256 i; i < vouches.length; ++i) {
            Vouch calldata x = vouches[i];
            if (x.v != 27 && x.v != 28) revert InvalidVouchV(x.v);
            bytes32 slot = keccak256(abi.encodePacked(VOUCH_PREFIX, x.hash, uint256(x.v), x.r, x.s));
            assembly ("memory-safe") {
                tstore(slot, 1)
            }
        }
    }

    function isVouched(bytes32 hash, uint8 v, bytes32 r, bytes32 s) external view returns (bool vouched) {
        bytes32 slot = keccak256(abi.encodePacked(VOUCH_PREFIX, hash, uint256(v), r, s));
        assembly ("memory-safe") {
            vouched := iszero(iszero(tload(slot)))
        }
    }

    function vouchAuthorizationHash(Vouch[] calldata vouches, uint256 deadline) public view returns (bytes32) {
        bytes32[] memory hashes = new bytes32[](vouches.length);
        for (uint256 i; i < vouches.length; ++i) {
            Vouch calldata x = vouches[i];
            hashes[i] = keccak256(abi.encode(VOUCH_TYPEHASH, x.hash, x.v, x.r, x.s));
        }
        bytes32 structHash =
            keccak256(abi.encode(VOUCH_AUTHORIZATION_TYPEHASH, keccak256(abi.encodePacked(hashes)), deadline));
        bytes32 domainSeparator = keccak256(
            abi.encode(DOMAIN_TYPEHASH, keccak256("RelayableVouches"), keccak256("1"), block.chainid, address(this))
        );
        return keccak256(abi.encodePacked(hex"1901", domainSeparator, structHash));
    }

    function supportsInterface(bytes4 interfaceId) public view virtual returns (bool) {
        return interfaceId == type(IRelayableVouches).interfaceId || interfaceId == 0x01ffc9a7;
    }

    /// @dev MUST use a scheme that does not rely on the account's secp256k1 key.
    function _isValidVouchAuthorization(bytes32 digest, bytes calldata authorization)
        internal
        view
        virtual
        returns (bool);
}
```

## Security Considerations

### The authorization is the security

Once secp256k1 can be broken, the vouched ECDSA signature proves nothing: anyone who derives the old key can produce signatures that recover the account's address. The account's authorization is then the only thing standing between an attacker and every `ecRecover`-only contract that holds the account's assets or rights. It must use a scheme that does not rely on secp256k1, and it must never accept a signature from the account's old key.

### A vouch can be consumed by anyone in the same transaction

While a vouch is set, any contract called later in the same transaction (or frame) that recovers that exact input gets the account's address. This is the same exposure an ECDSA signature has today: whoever holds it can submit it. Contracts that consume signatures must keep their own replay protection.

### Authorizations can be observed and reused

An authorization in a pending transaction is public, and anyone can submit it in their own transaction before its deadline. Because it only vouches for signatures the account has already approved, this gives an observer no more than the signatures themselves already would. Accounts should still choose short deadlines.

### Legacy keys

To produce a signature that a vouch can make effective, the account still needs its old secp256k1 key. The vouch, not that key, carries the authority, but wallets must keep the key out of any role that grants authority on its own, including the account's authorization scheme.

### Validation frames

EIP-8141 `VERIFY` frames run in a static context with empty transient storage, so a vouch cannot be set during validation, and a vouch from one frame does not reach the next. A relayer using a frame transaction must call `vouch` and the contracts that consume the signatures within the same frame.

## Copyright

Copyright and related rights waived via [CC0](../LICENSE.md).
